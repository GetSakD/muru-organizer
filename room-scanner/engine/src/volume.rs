use crate::geom::*;

/// One cleaned depth map: metres (0 = no data) and how much to trust each pixel.
pub struct DepthMap { pub cam: Camera, pub z: Vec<f32>, pub weight: Vec<f32> }

impl DepthMap {
    pub fn new(mm: &[u16], conf: &[u8], cam: Camera) -> DepthMap {
        let (w, h) = (cam.w, cam.h);
        let raw: Vec<f32> = mm.iter().map(|&m| m as f32 / 1000.0).collect();
        let (mut z, mut weight) = (vec![0.0; w * h], vec![0.0; w * h]);
        for y in 1..h - 1 {
            for x in 1..w - 1 {
                let i = y * w + x;
                let d = raw[i];
                if !(d > 0.15 && d < 5.0) || conf[i] == 0 { continue }
                // Points between a near and a far object belong to neither.
                let (l, r, u, b, tol) = (raw[i - 1], raw[i + 1], raw[i - w], raw[i + w], 0.04 * d + 0.01);
                if (l - d).abs() > tol || (r - d).abs() > tol || (u - d).abs() > tol || (b - d).abs() > tol { continue }
                let (xf, yf) = (x as f32, y as f32);
                let dx = cam.ray(xf + 1.0, yf) * r - cam.ray(xf - 1.0, yf) * l;
                let dy = cam.ray(xf, yf + 1.0) * b - cam.ray(xf, yf - 1.0) * u;
                let facing = dx.cross(dy).unit().dot(cam.ray(xf, yf).unit()).abs();
                if facing < 0.12 { continue }
                z[i] = d;
                weight[i] = facing * if conf[i] > 1 { 1.0 } else { 0.25 } / (d * d).max(1.0);
            }
        }
        DepthMap { cam, z, weight }
    }
}

type Key = [i32; 3];
const NONE: Key = [i32::MAX; 3];

/// Fuses depth maps into one surface: a sparse grid that stores the distance to the nearest surface.
/// Space is split into 8x8x8 blocks, and only blocks near a surface exist.
pub struct Volume {
    pub voxel: f32,
    trunc: f32,
    keys: Vec<Key>,
    blocks: Vec<Box<[f32; 1024]>>, // 512 distances (-1..1), then 512 weights
    table: Vec<i32>,
}

impl Volume {
    pub fn new(voxel: f32) -> Volume { Volume { voxel, trunc: voxel * 4.0, keys: vec![], blocks: vec![], table: vec![-1; 1 << 14] } }
    pub fn len(&self) -> usize { self.blocks.len() }

    #[inline(always)] fn slot(&self, k: Key) -> usize {
        let h = (k[0] as u32).wrapping_mul(73856093) ^ (k[1] as u32).wrapping_mul(19349663) ^ (k[2] as u32).wrapping_mul(83492791);
        let h = (h ^ (h >> 15)).wrapping_mul(0x9E3779B1);
        (h ^ (h >> 13)) as usize & (self.table.len() - 1)
    }
    #[inline(always)] fn find(&self, k: Key) -> i32 {
        let mut s = self.slot(k);
        loop {
            let i = self.table[s];
            if i < 0 || self.keys[i as usize] == k { return i }
            s = (s + 1) & (self.table.len() - 1);
        }
    }
    fn place(&mut self, k: Key, i: usize) {
        let mut s = self.slot(k);
        while self.table[s] >= 0 { s = (s + 1) & (self.table.len() - 1) }
        self.table[s] = i as i32;
    }
    fn insert(&mut self, k: Key) {
        if self.find(k) >= 0 { return }
        if self.keys.len() * 2 > self.table.len() {
            self.table = vec![-1; self.table.len() * 2];
            for i in 0..self.keys.len() { self.place(self.keys[i], i) }
        }
        self.place(k, self.keys.len());
        self.keys.push(k);
        self.blocks.push(Box::new([0.0; 1024]));
    }

    pub fn integrate(&mut self, d: &DepthMap, pose: &Pose) {
        let k = d.cam;
        let (w, h, voxel, trunc) = (k.w, k.h, self.voxel, self.trunc);
        let size = voxel * 8.0;
        let mut last = NONE;
        for y in (1..h).step_by(2) {
            for x in (1..w).step_by(2) {
                let z = d.z[y * w + x];
                if z == 0.0 { continue }
                let dir = pose.rotate(k.ray(x as f32, y as f32));
                let mut s = z - trunc;
                while s <= z + trunc {
                    let p = (pose.t + dir * s) / size;
                    let key = [p.x.floor() as i32, p.y.floor() as i32, p.z.floor() as i32];
                    if key != last { self.insert(key); last = key }
                    s += voxel * 4.0;
                }
            }
        }
        // Update every block the camera can see, so that things that moved away are erased.
        let radius = size * 0.8661;
        let world = pose.inverse();
        let (dx, dy, dz) = (world.x * voxel, world.y * voxel, world.z * voxel);
        let (wl, hl) = ((w - 1) as f32, (h - 1) as f32);
        for bi in 0..self.blocks.len() {
            let key = self.keys[bi];
            let o = v3(key[0] as f32, key[1] as f32, key[2] as f32) * size;
            let c = world.apply(o + V3::splat(size / 2.0));
            if c.z < -radius || c.z > 5.0 + radius { continue }
            if c.z > radius * 2.0 {
                let uv = k.project(c);
                let m = radius * k.fx.max(k.fy) / (c.z - radius) * 1.8;
                if uv.x < -m || uv.y < -m || uv.x > w as f32 + m || uv.y > h as f32 + m { continue }
            }
            let b = &mut self.blocks[bi];
            let base = world.apply(o + V3::splat(voxel / 2.0));
            for iz in 0..8 {
                for iy in 0..8 {
                    let mut p = base + dz * iz as f32 + dy * iy as f32;
                    for i in iz * 64 + iy * 8..iz * 64 + iy * 8 + 8 {
                        let q = p;
                        p += dx;
                        if q.z < 0.1 { continue }
                        let iw = 1.0 / q.z;
                        let (u, v) = (k.fx * q.x * iw + k.cx, k.fy * q.y * iw + k.cy);
                        if !(u >= 0.0 && v >= 0.0 && u < wl && v < hl) { continue }
                        let near = (v + 0.5) as usize * w + (u + 0.5) as usize;
                        let mut z = d.z[near];
                        if z == 0.0 { continue }
                        let (x0, y0) = (u as usize, v as usize);
                        let j = y0 * w + x0;
                        let (a, bb, cc, dd) = (d.z[j], d.z[j + 1], d.z[j + w], d.z[j + w + 1]);
                        if a.min(bb).min(cc).min(dd) > 0.0 {
                            let (fx, fy) = (u - x0 as f32, v - y0 as f32);
                            z = (a * (1.0 - fx) + bb * fx) * (1.0 - fy) + (cc * (1.0 - fx) + dd * fx) * fy;
                        }
                        let sdf = (z - q.z) / trunc;
                        if sdf < -1.0 { continue }
                        let (nw, ow) = (d.weight[near], b[512 + i]);
                        let sum = ow + nw;
                        b[i] = (b[i] * ow + sdf.min(1.0) * nw) / sum;
                        b[512 + i] = sum.min(60.0);
                    }
                }
            }
        }
    }

    /// Distance to the surface in metres, and its direction, at a point.
    #[inline(always)] fn lookup(&self, p: V3) -> Option<(f32, V3)> {
        let g = p / self.voxel - V3::splat(0.5);
        let c = [g.x.floor() as i32, g.y.floor() as i32, g.z.floor() as i32];
        let f = v3(g.x - c[0] as f32, g.y - c[1] as f32, g.z - c[2] as f32);
        let mut v = [0f32; 8];
        let (mut last, mut bi) = (NONE, -1);
        for n in 0..8 {
            let q = [c[0] + (n & 1) as i32, c[1] + (n >> 1 & 1) as i32, c[2] + (n >> 2) as i32];
            let key = [q[0] >> 3, q[1] >> 3, q[2] >> 3];
            if key != last { bi = self.find(key); last = key }
            if bi < 0 { return None }
            let i = ((q[2] & 7) * 64 + (q[1] & 7) * 8 + (q[0] & 7)) as usize;
            let b = &self.blocks[bi as usize];
            if b[512 + i] <= 0.0 || b[i].abs() > 0.98 { return None }
            v[n] = b[i];
        }
        let (x00, x10) = (v[0] + (v[1] - v[0]) * f.x, v[2] + (v[3] - v[2]) * f.x);
        let (x01, x11) = (v[4] + (v[5] - v[4]) * f.x, v[6] + (v[7] - v[6]) * f.x);
        let (y0, y1) = (x00 + (x10 - x00) * f.y, x01 + (x11 - x01) * f.y);
        let gx = ((v[1] - v[0]) * (1.0 - f.y) + (v[3] - v[2]) * f.y) * (1.0 - f.z) + ((v[5] - v[4]) * (1.0 - f.y) + (v[7] - v[6]) * f.y) * f.z;
        let gy = (x10 - x00) * (1.0 - f.z) + (x11 - x01) * f.z;
        Some(((y0 + (y1 - y0) * f.z) * self.trunc, v3(gx, gy, y1 - y0) * (self.trunc / self.voxel)))
    }

    /// How far a depth map is from the surface so far: (share of points that meet it, average distance).
    pub fn fit(&self, d: &DepthMap, pose: &Pose) -> (f32, f32) {
        let (mut n, mut hit, mut sum) = (0, 0, 0.0);
        for y in (4..d.cam.h - 4).step_by(5) { for x in (4..d.cam.w - 4).step_by(5) {
            let z = d.z[y * d.cam.w + x];
            if z == 0.0 { continue }
            n += 1;
            if let Some((e, _)) = self.lookup(pose.apply(d.cam.ray(x as f32, y as f32) * z)) { hit += 1; sum += e.abs() }
        } }
        (hit as f32 / n.max(1) as f32, sum / hit.max(1) as f32)
    }

    /// Nudges a camera pose so that its depth map lies on the surface so far.
    /// Returns None when there is too little overlap to tell, or when it would not help.
    pub fn align(&self, d: &DepthMap, start: &Pose) -> Option<Pose> {
        let (k, w) = (d.cam, d.cam.w);
        let mut pts: Vec<(V3, f32)> = vec![];
        for y in (4..k.h - 4).step_by(5) { for x in (4..w - 4).step_by(5) {
            let z = d.z[y * w + x];
            if z > 0.0 { pts.push((k.ray(x as f32, y as f32) * z, d.weight[y * w + x])) }
        } }
        if pts.len() < 200 { return None }
        let (mut pose, mut before, mut after) = (*start, -1f32, 0f32);
        for round in 0..8 {
            let (mut a, mut b) = ([0f64; 36], [0f64; 6]);
            let (mut used, mut error, mut total) = (0, 0f32, 0f32);
            for &(c, trust) in &pts {
                let r = pose.rotate(c);
                let Some((dist, g)) = self.lookup(r + pose.t) else { continue };
                let wt = (trust * if dist.abs() < 0.01 { 1.0 } else { 0.01 / dist.abs() }) as f64;
                used += 1; error += dist.abs().min(0.03) * trust; total += trust;
                let m = r.cross(g);
                let j = [m.x as f64, m.y as f64, m.z as f64, g.x as f64, g.y as f64, g.z as f64];
                for r in 0..6 { for c in r..6 { a[r * 6 + c] += wt * j[r] * j[c] } b[r] -= wt * j[r] * dist as f64 }
            }
            if used * 2 < pts.len() { return None }
            after = error / total;
            if before < 0.0 { before = after }
            if round == 7 { break }
            // Directions the depth can't tell, such as sliding along a bare wall, stay as the phone tracked them.
            for r in 0..6 { for c in 0..r { a[r * 6 + c] = a[c * 6 + r] } a[r * 7] += 0.02 * total as f64 }
            if !solve(&mut a, &mut b) { return None }
            let s = Pose::motion(v3(b[0] as f32, b[1] as f32, b[2] as f32), V3::ZERO);
            pose = Pose { x: s.rotate(pose.x), y: s.rotate(pose.y), z: s.rotate(pose.z), t: pose.t + v3(b[3] as f32, b[4] as f32, b[5] as f32) }.cleaned();
            if b.iter().all(|v| v.abs() < 1e-5) { break }
        }
        let (moved, turned) = ((pose.t - start.t).len(), pose.mul(&start.inverse()).rotation_vector().len());
        (moved < 0.08 && turned < 0.06 && after <= before).then_some(pose)
    }

    /// Turns the grid into triangles, one point per cell that the surface crosses.
    pub fn extract(&self, min_weight: f32) -> Mesh {
        const STEP: [usize; 3] = [1, 9, 81];
        let n = self.blocks.len();
        // Each block with one extra layer of values from its neighbours.
        let fill = |bi: usize, v: &mut [f32; 729]| {
            let key = self.keys[bi];
            for o in 0..8usize {
                let (ox, oy, oz) = (o & 1, o >> 1 & 1, o >> 2);
                let j = if o == 0 { bi as i32 } else { self.find([key[0] + ox as i32, key[1] + oy as i32, key[2] + oz as i32]) };
                for z in 0..if oz == 0 { 8 } else { 1 } { for y in 0..if oy == 0 { 8 } else { 1 } { for x in 0..if ox == 0 { 8 } else { 1 } {
                    let from = z * 64 + y * 8 + x;
                    v[(z + oz * 8) * 81 + (y + oy * 8) * 9 + x + ox * 8] =
                        if j >= 0 && self.blocks[j as usize][512 + from] >= min_weight { self.blocks[j as usize][from] } else { f32::NAN };
                } } }
            }
        };
        // A real surface changes sign gently. A jump from "free" to "far behind" is only a shadow edge.
        let crosses = |a: f32, b: f32| (a < 0.0) != (b < 0.0) && (a - b).abs() < 1.2;
        let mut mesh = Mesh::default();
        let mut ids = vec![-1i32; n * 512];
        let mut v = [0f32; 729];
        for bi in 0..n {
            fill(bi, &mut v);
            let key = self.keys[bi];
            for z in 0..8 { for y in 0..8 { for x in 0..8 {
                let i = z * 81 + y * 9 + x;
                if (0..8).any(|c| v[i + (c & 1) + (c >> 1 & 1) * 9 + (c >> 2) * 81].is_nan()) { continue }
                let (mut sum, mut count) = (V3::ZERO, 0f32);
                for axis in 0..3 {
                    let (b, c) = ((axis + 1) % 3, (axis + 2) % 3);
                    for s in 0..4usize {
                        let at = i + (s & 1) * STEP[b] + (s >> 1) * STEP[c];
                        let (p, q) = (v[at], v[at + STEP[axis]]);
                        if crosses(p, q) {
                            let mut o = [0f32; 3];
                            o[b] = (s & 1) as f32; o[c] = (s >> 1) as f32; o[axis] = p / (p - q);
                            sum += V3::from(o); count += 1.0;
                        }
                    }
                }
                if count == 0.0 { continue }
                ids[bi * 512 + z * 64 + y * 8 + x] = mesh.pos.len() as i32;
                let at = v3((key[0] * 8 + x as i32) as f32, (key[1] * 8 + y as i32) as f32, (key[2] * 8 + z as i32) as f32);
                mesh.pos.push((at + sum / count + V3::splat(0.5)) * self.voxel);
            } } }
        }
        let id = |bi: usize, c: [i32; 3]| -> i32 {
            let mut b = bi as i32;
            if c.iter().any(|&q| q < 0) {
                let k = self.keys[bi];
                b = self.find([k[0] + (c[0] >> 3), k[1] + (c[1] >> 3), k[2] + (c[2] >> 3)]);
                if b < 0 { return -1 }
            }
            ids[b as usize * 512 + ((c[2] & 7) * 64 + (c[1] & 7) * 8 + (c[0] & 7)) as usize]
        };
        for bi in 0..n {
            fill(bi, &mut v);
            for z in 0..8 { for y in 0..8 { for x in 0..8 {
                let i = z * 81 + y * 9 + x;
                let p = v[i];
                if p.is_nan() { continue }
                for axis in 0..3 {
                    let q = v[i + STEP[axis]];
                    if q.is_nan() || !crosses(p, q) { continue }
                    // The four cells around this grid edge.
                    let cell = |u: i32, w: i32| {
                        let mut c = [x as i32, y as i32, z as i32];
                        c[(axis + 1) % 3] -= u; c[(axis + 2) % 3] -= w;
                        id(bi, c)
                    };
                    let (a, b, c, d) = (cell(1, 1), cell(0, 1), cell(0, 0), cell(1, 0));
                    if a.min(b).min(c).min(d) < 0 { continue }
                    let (a, b, c, d) = (a as u32, b as u32, c as u32, d as u32);
                    // Triangles face the open side.
                    if p < 0.0 { mesh.tri.push([a, b, c]); mesh.tri.push([a, c, d]) } else { mesh.tri.push([a, c, b]); mesh.tri.push([a, d, c]) }
                }
            } } }
        }
        mesh
    }
}
