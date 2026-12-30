use crate::geom::*;
use std::ops::Add;

/// Removes loose pieces with less area than min_area (square metres).
pub fn remove_specks(m: Mesh, min_area: f32) -> Mesh {
    let mut parent: Vec<u32> = (0..m.pos.len() as u32).collect();
    fn root(p: &mut [u32], mut i: u32) -> u32 {
        while p[i as usize] != i { p[i as usize] = p[p[i as usize] as usize]; i = p[i as usize] }
        i
    }
    for t in &m.tri {
        let a = root(&mut parent, t[0]);
        for k in 1..3 { let b = root(&mut parent, t[k]); parent[b as usize] = a }
    }
    let mut area = vec![0f32; m.pos.len()];
    for f in 0..m.tri.len() { area[root(&mut parent, m.tri[f][0]) as usize] += m.raw_normal(f).len() / 2.0 }
    let tri = m.tri.iter().copied().filter(|t| area[root(&mut parent, t[0]) as usize] >= min_area).collect();
    Mesh { pos: m.pos, tri }.compacted()
}

/// Smooths without shrinking (Taubin).
pub fn smooth(m: &mut Mesh, rounds: usize) {
    let n = m.pos.len();
    for step in 0..rounds * 2 {
        let (mut sum, mut count) = (vec![V3::ZERO; n], vec![0f32; n]);
        for t in &m.tri {
            let s = m.pos[t[0] as usize] + m.pos[t[1] as usize] + m.pos[t[2] as usize];
            for &v in t { sum[v as usize] += s - m.pos[v as usize]; count[v as usize] += 2.0 }
        }
        let k = if step % 2 == 0 { 0.5 } else { -0.53 };
        for i in 0..n { if count[i] > 0.0 { let p = m.pos[i]; m.pos[i] += (sum[i] / count[i] - p) * k } }
    }
}

#[derive(Clone, Copy)]
pub struct Plane { pub n: V3, pub d: f32, pub area: f32 } // n . p = d

/// Finds the big flat surfaces (walls, floor, ceiling, table tops) and makes them truly flat.
pub fn flatten(m: &mut Mesh, min_area: f32, reach: f32) -> Vec<Plane> {
    let (normals, n) = (m.normals(), m.pos.len());
    let mut area = vec![0f32; n];
    for f in 0..m.tri.len() { let a = m.raw_normal(f).len() / 6.0; for v in m.tri[f] { area[v as usize] += a } }
    // Work on a sample, so that finding planes stays quick in a big house.
    let stride = (n / 24000).max(1);
    let mut left: Vec<usize> = (0..n).step_by(stride).collect();
    let (mut seed, mut planes) = (7u64, vec![]);
    let mut random = move || { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; seed };
    for _ in 0..40 {
        if left.len() < 200 { break }
        let mut best = Plane { n: V3::ZERO, d: 0.0, area: 0.0 };
        for _ in 0..120 {
            let i = left[(random() % left.len() as u64) as usize];
            let (nn, d) = (normals[i], normals[i].dot(m.pos[i]));
            let a: f32 = left.iter().filter(|&&i| (nn.dot(m.pos[i]) - d).abs() < 0.02 && nn.dot(normals[i]) > 0.9).map(|&i| area[i]).sum();
            if a > best.area { best = Plane { n: nn, d, area: a } }
        }
        best.area *= stride as f32;
        if best.area < min_area { break }
        for _ in 0..4 { best = fit(best, &left, m, &normals, &area).unwrap_or(best) }
        planes.push(best);
        left.retain(|&i| !((best.n.dot(m.pos[i]) - best.d).abs() < reach && best.n.dot(normals[i]) > 0.75));
    }
    // Move each point onto its nearest plane. The pull fades out with distance, so nothing tears.
    for i in 0..n {
        let (mut mv, mut near) = (V3::ZERO, reach);
        for q in &planes {
            let (off, facing) = (q.n.dot(m.pos[i]) - q.d, q.n.dot(normals[i]));
            if off.abs() < near && facing > 0.7 {
                near = off.abs();
                mv = q.n * (-off * ((reach - near) / (reach * 0.5)).clamp(0.0, 1.0) * ((facing - 0.7) / 0.15).min(1.0));
            }
        }
        m.pos[i] += mv;
    }
    planes
}

fn fit(p: Plane, ids: &[usize], m: &Mesh, normals: &[V3], area: &[f32]) -> Option<Plane> {
    // Tilt the plane a little (two directions and an offset) to best match its points.
    let u = p.n.cross(if p.n.y.abs() < 0.9 { v3(0.0, 1.0, 0.0) } else { v3(1.0, 0.0, 0.0) }).unit();
    let (v, o) = (p.n.cross(u), p.n * p.d);
    let (mut a, mut b) = ([0f64; 9], [0f64; 3]);
    for &i in ids {
        let q = m.pos[i] - o;
        let off = p.n.dot(q);
        if off.abs() > 0.02 || p.n.dot(normals[i]) < 0.9 { continue }
        let (j, w) = ([u.dot(q) as f64, v.dot(q) as f64, 1.0], area[i] as f64);
        for r in 0..3 { for c in 0..3 { a[r * 3 + c] += w * j[r] * j[c] } b[r] += w * j[r] * off as f64 }
    }
    if !solve(&mut a, &mut b) { return None }
    let nn = p.n - u * b[0] as f32 - v * b[1] as f32;
    // The offset is measured at o, the plane's nearest point to the origin.
    let l = nn.len();
    Some(Plane { n: nn / l, d: (nn.dot(o) + b[2] as f32) / l, area: p.area })
}

type D3 = [f64; 3];
fn sub(a: D3, b: D3) -> D3 { [a[0] - b[0], a[1] - b[1], a[2] - b[2]] }
fn dot(a: D3, b: D3) -> f64 { a[0] * b[0] + a[1] * b[1] + a[2] * b[2] }
fn cross(a: D3, b: D3) -> D3 { [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]] }
fn unit(a: D3) -> D3 { let l = dot(a, a).sqrt(); if l > 1e-15 { [a[0] / l, a[1] / l, a[2] / l] } else { [0.0; 3] } }

/// Error of a set of planes at a point (a symmetric 4x4 matrix).
#[derive(Clone, Copy, Default)]
struct Quadric([f64; 10]);
impl Add for Quadric { type Output = Quadric; fn add(mut self, o: Quadric) -> Quadric { for i in 0..10 { self.0[i] += o.0[i] } self } }
impl Quadric {
    fn new(n: D3, d: f64) -> Quadric {
        Quadric([n[0] * n[0], n[0] * n[1], n[0] * n[2], n[0] * d, n[1] * n[1], n[1] * n[2], n[1] * d, n[2] * n[2], n[2] * d, d * d])
    }
    fn error(&self, p: D3) -> f64 {
        let (q, [x, y, z]) = (&self.0, p);
        (q[0] * x * x + 2.0 * (q[1] * x * y + q[2] * x * z + q[3] * x) + q[4] * y * y + 2.0 * (q[5] * y * z + q[6] * y) + q[7] * z * z + 2.0 * q[8] * z + q[9]).max(0.0)
    }
    /// The point with the least error, if there is a clear one.
    fn best(&self) -> Option<D3> {
        let q = &self.0;
        let (c00, c01, c02) = (q[4] * q[7] - q[5] * q[5], q[2] * q[5] - q[1] * q[7], q[1] * q[5] - q[2] * q[4]);
        let det = q[0] * c00 + q[1] * c01 + q[2] * c02;
        if det.abs() < 1e-4 { return None }
        let (c11, c12, c22) = (q[0] * q[7] - q[2] * q[2], q[1] * q[2] - q[0] * q[5], q[0] * q[4] - q[1] * q[1]);
        let r = [q[3], q[6], q[8]];
        Some([-dot([c00, c01, c02], r) / det, -dot([c01, c11, c12], r) / det, -dot([c02, c12, c22], r) / det])
    }
}

/// Merges triangles where the surface is flat. Stops at the target count, or when shapes would move more than max_error
/// metres. No side gets longer than max_edge, because each triangle must fit well inside one photo.
pub fn simplify(mesh: &Mesh, target: usize, max_error: f32, max_edge: f32) -> Mesh {
    let mut pos: Vec<D3> = mesh.pos.iter().map(|p| [p.x as f64, p.y as f64, p.z as f64]).collect();
    let mut tri = mesh.tri.clone();
    let nv = pos.len();
    let (mut q, mut border) = (vec![Quadric::default(); nv], vec![false; nv]);
    let normal = |pos: &[D3], t: [u32; 3]| { let a = pos[t[0] as usize]; unit(cross(sub(pos[t[1] as usize], a), sub(pos[t[2] as usize], a))) };
    let index = |tri: &[[u32; 3]]| {
        let mut start = vec![0u32; nv + 1];
        for t in tri { for &v in t { start[v as usize + 1] += 1 } }
        for i in 0..nv { start[i + 1] += start[i] }
        let (mut refs, mut at) = (vec![0u32; tri.len() * 3], start.clone());
        for (f, t) in tri.iter().enumerate() { for &v in t { refs[at[v as usize] as usize] = f as u32; at[v as usize] += 1 } }
        (start, refs)
    };
    for &t in &tri {
        let n = normal(&pos, t);
        let k = Quadric::new(n, -dot(n, pos[t[0] as usize]));
        for v in t { q[v as usize] = q[v as usize] + k }
    }
    // Hold the open borders in place with an extra plane along each one.
    let nb = mesh.neighbours();
    for f in 0..tri.len() { for k in 0..3 { if nb[f * 3 + k] < 0 {
        let (a, b) = (tri[f][k] as usize, tri[f][(k + 1) % 3] as usize);
        let n = unit(cross(sub(pos[b], pos[a]), normal(&pos, tri[f])));
        let e = Quadric::new([n[0] * 3.0, n[1] * 3.0, n[2] * 3.0], -dot(n, pos[a]) * 3.0);
        for v in [a, b] { border[v] = true; q[v] = q[v] + e }
    } } }
    let (top, limit) = ((max_error * max_error) as f64, (max_edge * max_edge) as f64);
    let mut alive = tri.len();
    let (mut start, mut refs) = index(&tri);
    for round in 0..32 {
        if alive <= target { break }
        // Start with the flattest places and get bolder.
        let threshold = top * 1e-4f64.powf(1.0 - round.min(24) as f64 / 24.0);
        let (mut dead, mut touched, before) = (vec![false; tri.len()], vec![false; nv], alive);
        'tri: for f in 0..tri.len() {
            let t = tri[f];
            if dead[f] || t.iter().any(|&v| touched[v as usize]) { continue }
            let mut pick: Option<(f64, D3, usize, usize)> = None;
            for k in 0..3 {
                let (a, b) = (t[k] as usize, t[(k + 1) % 3] as usize);
                let (pa, pb, s) = (pos[a], pos[b], q[a] + q[b]);
                let d = sub(pa, pb);
                let len = dot(d, d);
                let mid = [(pa[0] + pb[0]) / 2.0, (pa[1] + pb[1]) / 2.0, (pa[2] + pb[2]) / 2.0];
                let p = if border[a] != border[b] { if border[a] { pa } else { pb } } else {
                    match s.best() {
                        Some(p) if dot(sub(p, mid), sub(p, mid)) < len => p,
                        _ => [pa, pb, mid].into_iter().min_by(|x, y| s.error(*x).total_cmp(&s.error(*y))).unwrap(),
                    }
                };
                let cost = s.error(p) + len * top * 1e-3;
                if cost < threshold && pick.map_or(true, |o| cost < o.0) { pick = Some((cost, p, a, b)) }
            }
            let Some((_, p, a, b)) = pick else { continue };
            let mut shared = 0;
            for (v, other) in [(a, b), (b, a)] {
                for r in start[v]..start[v + 1] {
                    let g = refs[r as usize] as usize;
                    if dead[g] { continue }
                    let s = tri[g];
                    let k = s.iter().position(|&c| c as usize == v).unwrap();
                    let (i, j) = (s[(k + 1) % 3] as usize, s[(k + 2) % 3] as usize);
                    if touched[i] || touched[j] { continue 'tri }
                    if i == other || j == other { shared += 1; continue }
                    let (x, y) = (sub(pos[i], p), sub(pos[j], p));
                    // No flips, slivers or long sides.
                    if dot(normal(&pos, s), unit(cross(x, y))) < 0.6 || dot(x, x) > limit || dot(y, y) > limit || dot(unit(x), unit(y)).abs() > 0.996 { continue 'tri }
                }
            }
            // An edge has two triangles (each seen from both ends). More means that surfaces would be pinched together.
            if shared > 4 { continue }
            let mut ring: Vec<u32> = vec![];
            for r in start[a]..start[a + 1] { let g = refs[r as usize] as usize; if !dead[g] { ring.extend(tri[g]) } }
            let mut common: Vec<u32> = vec![];
            for r in start[b]..start[b + 1] { let g = refs[r as usize] as usize; if !dead[g] { for c in tri[g] { if ring.contains(&c) && !common.contains(&c) { common.push(c) } } } }
            if common.len() > 2 + shared / 2 { continue }
            pos[a] = p; q[a] = q[a] + q[b]; border[a] |= border[b];
            for r in start[a]..start[a + 1] { let g = refs[r as usize] as usize; if !dead[g] && tri[g].contains(&(b as u32)) { dead[g] = true; alive -= 1 } }
            for r in start[b]..start[b + 1] { let g = refs[r as usize] as usize; if !dead[g] { for c in &mut tri[g] { if *c == b as u32 { *c = a as u32 } } } }
            touched[a] = true; touched[b] = true;
            if alive <= target { break }
        }
        let mut i = 0;
        tri.retain(|_| { i += 1; !dead[i - 1] });
        (start, refs) = index(&tri);
        if round >= 24 && ((before - alive) as f64) < before as f64 * 0.01 { break }
    }
    Mesh { pos: pos.iter().map(|p| v3(p[0] as f32, p[1] as f32, p[2] as f32)).collect(), tri }.compacted()
}
