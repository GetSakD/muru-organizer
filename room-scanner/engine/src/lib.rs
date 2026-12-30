//! Turns LiDAR depth maps and photos into one textured 3D room.
//!
//! The page calls these functions in order, one step at a time, so that it can show progress:
//! `reset`, `add_depth` for each depth map, `stitch` until every pass is done, `shape`, `add_photo` for each photo,
//! `match_photos` for each round, `texture`, `paint` for each photo it needs, then `finish`.
#![allow(static_mut_refs)]
mod cleanup;
mod geom;
mod photos;
mod texture;
mod volume;

use geom::*;
use photos::*;
use texture::*;
use volume::*;

struct Frame { mm: Vec<u16>, conf: Vec<u8>, cam: Camera, told: Pose, pose: Pose, time: f64 }

#[derive(Default)]
struct State {
    voxel: f32, max_blocks: usize,
    frames: Vec<Frame>, drift: Option<Pose>,
    fresh: Option<Volume>, last: Option<Volume>,
    fine: Mesh, mesh: Mesh, size: [f32; 3],
    views: Vec<View>, aligner: Option<Aligner>, tex: Option<Texturer>, parts: Vec<Part>,
}
static mut STATE: Option<State> = None;
// The page runs the engine in one worker thread, so there is only ever one caller.
fn state() -> &'static mut State { unsafe { STATE.get_or_insert_with(State::default) } }
unsafe fn slice<'a, T>(p: *const T, n: usize) -> &'a [T] { std::slice::from_raw_parts(p, n) }

#[no_mangle] pub extern "C" fn alloc(n: usize) -> *mut u64 { let mut v = Vec::<u64>::with_capacity(n / 8 + 1); let p = v.as_mut_ptr(); std::mem::forget(v); p }
/// # Safety
/// `p` must come from `alloc` with the same size.
#[no_mangle] pub unsafe extern "C" fn release(p: *mut u64, n: usize) { drop(Vec::from_raw_parts(p, 0, n / 8 + 1)) }

#[no_mangle] pub extern "C" fn reset(voxel: f32, max_blocks: usize) { unsafe { STATE = Some(State { voxel, max_blocks, ..State::default() }) } }

/// `info` is fx, fy, cx, cy, then position and rotation (x y z qx qy qz qw).
/// # Safety
/// The pointers must hold w * h values, and 11 numbers.
#[no_mangle] pub unsafe extern "C" fn add_depth(mm: *const u16, conf: *const u8, w: usize, h: usize, info: *const f32, time: f64) {
    let i = slice(info, 11);
    let told = Pose::from_quat(&i[4..]);
    state().frames.push(Frame {
        mm: slice(mm, w * h).to_vec(), conf: slice(conf, w * h).to_vec(), told, pose: told, time,
        cam: Camera { fx: i[0], fy: i[1], cx: i[2], cy: i[3], w, h },
    });
}

/// Apps save the camera's direction in two ways. The right one makes neighbouring depth maps agree.
/// Turns all the poses around if that fits better. Returns 1 if it did.
#[no_mangle] pub extern "C" fn check_axes() -> i32 {
    let s = state();
    let score = |flip: bool| {
        let pose = |f: &Frame| if flip { f.told.flipped() } else { f.told };
        let (mut total, n) = (0.0, s.frames.len());
        for part in 0..5 {
            let i = part * n / 5;
            let mut v = Volume::new(0.04);
            let group: Vec<usize> = (i..n.min(i + 6)).collect();
            if group.len() < 3 { continue }
            for &j in &group[1..] { let f = &s.frames[j]; v.integrate(&DepthMap::new(&f.mm, &f.conf, f.cam), &pose(f)) }
            let f = &s.frames[i];
            let (hit, off) = v.fit(&DepthMap::new(&f.mm, &f.conf, f.cam), &pose(f));
            total += hit * (1.0 - off / 0.16);
        }
        total
    };
    let flip = score(true) > score(false);
    if flip { for f in &mut state().frames { f.told = f.told.flipped(); f.pose = f.told } }
    flip as i32
}

/// Adds depth map `i` in pass 0 or 1. Each one is first nudged onto what is there already, which removes the drift of the
/// phone's tracking. Returns 0, or 1 when the place is too big for this grid and the page must start over at pass 0.
#[no_mangle] pub extern "C" fn stitch(pass: usize, i: usize) -> i32 {
    let s = state();
    if i == 0 {
        s.last = if pass > 0 { s.fresh.take() } else { None };
        s.fresh = Some(Volume::new(s.voxel));
        s.drift = None;
    }
    let vol = s.fresh.as_mut().unwrap();
    let f = &mut s.frames[i];
    let map = DepthMap::new(&f.mm, &f.conf, f.cam);
    if pass == 0 {
        let guess = s.drift.unwrap_or(Pose::IDENTITY).mul(&f.told);
        f.pose = if i > 3 { vol.align(&map, &guess).unwrap_or(guess) } else { guess };
        // Ease back to the phone's own tracking, which corrects itself when it recognises a place.
        let d = f.pose.mul(&f.told.inverse());
        s.drift = Some(Pose::motion(d.rotation_vector() * 0.98, d.t * 0.98));
    } else if let Some(p) = s.last.as_ref().and_then(|v| v.align(&map, &f.pose)) { f.pose = p }
    vol.integrate(&map, &f.pose);
    if vol.len() > s.max_blocks { s.voxel *= 1.3; s.fresh = None; return 1 }
    0
}

/// Makes the mesh. Returns the number of triangles, or 0 if there is no surface.
#[no_mangle] pub extern "C" fn shape(target: usize) -> usize {
    let s = state();
    s.last = None;
    let Some(vol) = s.fresh.take() else { return 0 };
    let mut m = cleanup::remove_specks(vol.extract(0.12), 0.03);
    drop(vol);
    if m.tri.len() < 100 { return 0 }
    cleanup::smooth(&mut m, 4);
    let planes = cleanup::flatten(&mut m, 0.35, (s.voxel * 1.5).max(0.025));
    s.mesh = cleanup::simplify(&m, target, s.voxel * 0.35, 0.14);
    // Flattening can fold a tiny triangle over. It would show as a speck from behind.
    let (n, mesh) = (s.mesh.normals(), &mut s.mesh);
    let folded: Vec<bool> = (0..mesh.tri.len()).map(|f| { let t = mesh.tri[f]; mesh.raw_normal(f).unit().dot((n[t[0] as usize] + n[t[1] as usize] + n[t[2] as usize]).unit()) < -0.2 }).collect();
    let mut f = 0;
    mesh.tri.retain(|_| { f += 1; !folded[f - 1] });
    s.fine = m;
    // Length, width and height, measured along the biggest wall.
    let wall = planes.iter().filter(|p| p.n.y.abs() < 0.2).max_by(|a, b| a.area.total_cmp(&b.area)).map_or(v3(1.0, 0.0, 0.0), |p| p.n);
    let a = v3(wall.x, 0.0, wall.z).unit();
    let span = |axis: V3| {
        // Skip the outer half percent: a scan through a door or window is not the room.
        let mut v: Vec<f32> = s.fine.pos.iter().map(|p| p.dot(axis)).collect();
        v.sort_by(f32::total_cmp);
        v[(v.len() - 1) * 995 / 1000] - v[(v.len() - 1) * 5 / 1000]
    };
    let (x, y) = (span(a), span(v3(-a.z, 0.0, a.x)));
    s.size = [x.max(y), x.min(y), span(v3(0.0, 1.0, 0.0))];
    s.mesh.tri.len()
}
#[no_mangle] pub extern "C" fn room_size() -> *const f32 { state().size.as_ptr() }

/// Adds a small copy (RGBA) of a photo. `info` is as for `add_depth`, at the full size `fw` x `fh`.
/// # Safety
/// The pointers must hold w * h * 4 bytes, and 11 numbers.
#[no_mangle] pub unsafe extern "C" fn add_photo(px: *const u8, w: usize, h: usize, fw: usize, fh: usize, info: *const f32, time: f64, blur: f32) {
    let (s, i) = (state(), slice(info, 11));
    let cam = Camera { fx: i[0], fy: i[1], cx: i[2], cy: i[3], w: fw, h: fh };
    // Photos move with the depth maps that were taken around them.
    let near = s.frames.iter().min_by(|a, b| (a.time - time).abs().total_cmp(&(b.time - time).abs())).unwrap();
    let mut told = Pose::from_quat(&i[4..]);
    // The same turn as check_axes gave the depth map at this moment.
    if told.z.dot(near.told.z) < 0.0 { told = told.flipped() }
    let pose = near.pose.mul(&near.told.inverse()).mul(&told).cleaned();
    s.views.push(View { cam, small: cam.scaled(w, h), blur, thumb: slice(px, w * h * 4).to_vec(), pose, depth: vec![] });
}

/// One round of lining the photos up. Returns how much they disagree, for checking.
#[no_mangle] pub extern "C" fn match_photos() -> f32 {
    let s = state();
    if s.aligner.is_none() { s.aligner = Some(Aligner::new(&s.views, &s.fine)) }
    s.aligner.as_mut().unwrap().step(&mut s.views, &s.fine)
}

/// Chooses which photo goes where. Returns the number of texture pages.
#[no_mangle] pub extern "C" fn texture(page: usize, max_pages: usize, finest: f32) -> usize {
    let s = state();
    s.aligner = None;
    s.fine = Mesh::default();
    let t = Texturer::new(&s.mesh, &mut s.views, &Options { page, max_pages, finest });
    for v in &mut s.views { v.depth = vec![]; v.thumb = vec![] }
    let n = t.pages.len();
    s.tex = Some(t);
    n
}
#[no_mangle] pub extern "C" fn needs(view: usize) -> i32 { state().tex.as_ref().map_or(0, |t| t.uses(view) as i32) }
/// # Safety
/// `px` must hold w * h * 4 bytes.
#[no_mangle] pub unsafe extern "C" fn paint(view: usize, px: *const u8, w: usize, h: usize) {
    let s = state();
    let cam = s.views[view].cam;
    s.tex.as_mut().unwrap().paint(view, &cam, slice(px, w * h * 4), w, h);
}
#[no_mangle] pub extern "C" fn finish() { let s = state(); s.parts = s.tex.as_mut().unwrap().finish(&s.mesh) }

#[no_mangle] pub extern "C" fn page_pixels(i: usize) -> *const u8 { state().tex.as_ref().unwrap().pages[i].as_ptr() }
/// What: 0 positions, 1 normals, 2 texture places, 3 triangles.
#[no_mangle] pub extern "C" fn part_data(i: usize, what: u32) -> *const u8 {
    let p = &state().parts[i];
    match what { 0 => p.pos.as_ptr() as _, 1 => p.normal.as_ptr() as _, 2 => p.uv.as_ptr() as _, _ => p.index.as_ptr() as _ }
}
#[no_mangle] pub extern "C" fn part_len(i: usize, what: u32) -> usize { let p = &state().parts[i]; if what == 3 { p.index.len() } else { p.pos.len() } }
