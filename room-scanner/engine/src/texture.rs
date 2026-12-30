use crate::geom::*;
use crate::photos::*;
use std::collections::HashMap;

// Wraps the photos onto the mesh. Each triangle takes its colour from the one photo that shows it best, so the texture
// is as sharp as the photos. Neighbouring triangles prefer the same photo, and colour steps between photos are evened out.

const KEEP: usize = 10; // photos to consider per triangle
const PAD: usize = 3;
const PALETTE: usize = 128; // rows for plain colours, on page 0

pub struct Options { pub page: usize, pub max_pages: usize, pub finest: f32 } // finest: metres per texture pixel

#[derive(Clone, Copy, Default)]
struct Rect { page: usize, x: usize, y: usize, w: usize, h: usize, lo: V2, scale: f32 }

#[derive(Default)]
pub struct Part { pub pos: Vec<V3>, pub normal: Vec<V3>, pub uv: Vec<V2>, pub index: Vec<u32> }

pub struct Texturer {
    page: usize,
    nb: Vec<i32>,
    label: Vec<i32>,
    chart: Vec<i32>,
    charts: Vec<Vec<u32>>,
    node: Vec<[u32; 3]>,
    gains: Vec<V3>,
    uv: Vec<V2>,
    rects: Vec<Rect>,
    pub pages: Vec<Vec<u8>>,
}

impl Texturer {
    pub fn new(mesh: &Mesh, views: &mut [View], o: &Options) -> Texturer {
        let (nf, nb) = (mesh.tri.len(), mesh.neighbours());
        for v in views.iter_mut() { v.draw_depth(mesh) }
        let views = &*views;
        let label = choose(mesh, &nb, views);

        // Group touching triangles that use the same photo.
        let (mut chart, mut charts) = (vec![-1i32; nf], Vec::<Vec<u32>>::new());
        for f in 0..nf {
            if label[f] < 0 || chart[f] >= 0 { continue }
            let id = charts.len() as i32;
            let (mut list, mut at) = (vec![f as u32], 0);
            chart[f] = id;
            while at < list.len() {
                let g = list[at] as usize; at += 1;
                for k in 0..3 {
                    let n = nb[g * 3 + k];
                    if n >= 0 && chart[n as usize] < 0 && label[n as usize] == label[f] { chart[n as usize] = id; list.push(n as u32) }
                }
            }
            charts.push(list);
        }

        // Points, once per group that uses them.
        let mut node = vec![[u32::MAX; 3]; nf];
        let (mut verts, mut of_vertex, mut next): (Vec<(u32, u32)>, _, Vec<i32>) = (vec![], vec![-1i32; mesh.pos.len()], vec![]);
        for f in 0..nf {
            if chart[f] < 0 { continue }
            for k in 0..3 {
                let v = mesh.tri[f][k] as usize;
                let mut n = of_vertex[v];
                while n >= 0 && verts[n as usize].1 != chart[f] as u32 { n = next[n as usize] }
                if n < 0 { n = verts.len() as i32; verts.push((v as u32, chart[f] as u32)); next.push(of_vertex[v]); of_vertex[v] = n }
                node[f][k] = n as u32;
            }
        }
        let view_of = |c: usize| &views[label[charts[c][0] as usize] as usize];
        let gains = level(mesh, &view_of, &node, &verts, &of_vertex, &next);

        // Place the groups on texture pages, at the finest scale that fits.
        let mut uv = vec![V2::default(); verts.len()];
        let mut rects = vec![Rect::default(); charts.len()];
        let (mut native, mut extent) = (vec![0f32; charts.len()], vec![V2::default(); charts.len()]);
        for (c, list) in charts.iter().enumerate() {
            let v = view_of(c);
            let (mut lo, mut hi, mut pixels, mut metres) = (v2(f32::INFINITY, f32::INFINITY), v2(-f32::INFINITY, -f32::INFINITY), 0f32, 0f32);
            for &f in list {
                let n = node[f as usize];
                for k in 0..3 {
                    let p = v.cam.project(v.pose.to_camera(mesh.pos[mesh.tri[f as usize][k] as usize]));
                    uv[n[k] as usize] = p;
                    lo = v2(lo.x.min(p.x), lo.y.min(p.y)); hi = v2(hi.x.max(p.x), hi.y.max(p.y));
                }
                let [a, b, d] = n.map(|i| uv[i as usize]);
                pixels += ((b.x - a.x) * (d.y - a.y) - (b.y - a.y) * (d.x - a.x)).abs();
                metres += mesh.raw_normal(f as usize).len();
            }
            rects[c].lo = lo; extent[c] = hi - lo;
            native[c] = (pixels.max(1e-6) / metres.max(1e-9)).sqrt(); // photo pixels per metre
        }
        let mut fit = |density: f32| pack(&mut rects, &native, &extent, density, o);
        let mut density = 1.0 / o.finest;
        let mut count = fit(density);
        if count > o.max_pages {
            let (mut lo, mut hi) = (density / 32.0, density);
            for _ in 0..7 { let m = (lo * hi).sqrt(); if fit(m) <= o.max_pages { lo = m } else { hi = m } }
            density = lo;
            count = fit(density);
        }
        Texturer { page: o.page, nb, label, chart, charts, node, gains, uv, rects, pages: vec![vec![0; o.page * o.page * 4]; count] }
    }

    pub fn uses(&self, view: usize) -> bool { self.charts.iter().any(|c| self.label[c[0] as usize] == view as i32) }

    /// Copies one full-size photo's pixels to the pages.
    pub fn paint(&mut self, view: usize, cam: &Camera, photo: &[u8], w: usize, h: usize) {
        let to_photo = w as f32 / cam.w as f32;
        let mut half: Option<Vec<u8>> = None;
        for c in 0..self.charts.len() {
            if self.label[self.charts[c][0] as usize] != view as i32 { continue }
            let r = self.rects[c];
            let small = r.scale / to_photo < 0.6;
            if small && half.is_none() { half = Some(halved(photo, w, h)) }
            let (px, pw, ph, ratio) = if small { (half.as_deref().unwrap(), w / 2, h / 2, to_photo / 2.0) } else { (photo, w, h, to_photo) };
            let page = &mut self.pages[r.page];
            for &f in &self.charts[c] {
                let n = self.node[f as usize];
                let from = n.map(|i| self.uv[i as usize]);
                let [a, b, d] = from.map(|p| (p - r.lo) * r.scale + v2(PAD as f32, PAD as f32));
                let g = n.map(|i| { let g = self.gains[i as usize]; v3(g.x.exp(), g.y.exp(), g.z.exp()) });
                let area = (b.x - a.x) * (d.y - a.y) - (b.y - a.y) * (d.x - a.x);
                if area.abs() < 1e-9 { continue }
                let slack = -0.5 / area.abs().sqrt().max(1.0);
                let (x0, x1) = ((a.x.min(b.x).min(d.x) - 1.0).max(0.0) as usize, ((a.x.max(b.x).max(d.x)) as usize + 1).min(r.w - 1));
                let (y0, y1) = ((a.y.min(b.y).min(d.y) - 1.0).max(0.0) as usize, ((a.y.max(b.y).max(d.y)) as usize + 1).min(r.h - 1));
                for y in y0..=y1 { for x in x0..=x1 {
                    let p = v2(x as f32, y as f32);
                    let u = ((b.x - p.x) * (d.y - p.y) - (b.y - p.y) * (d.x - p.x)) / area;
                    let v = ((d.x - p.x) * (a.y - p.y) - (d.y - p.y) * (a.x - p.x)) / area;
                    let s = 1.0 - u - v;
                    if u < slack || v < slack || s < slack { continue }
                    let q = from[0] * u + from[1] * v + from[2] * s;
                    let col = sample(px, pw, ph, (q.x + 0.5) * ratio - 0.5, (q.y + 0.5) * ratio - 0.5) * (g[0] * u + g[1] * v + g[2] * s);
                    let i = ((r.y + y) * self.page + r.x + x) * 4;
                    page[i] = (col.x + 0.5) as u8; page[i + 1] = (col.y + 0.5) as u8; page[i + 2] = (col.z + 0.5) as u8; page[i + 3] = 255;
                } }
            }
            // Spread the edge pixels outward to hide seams.
            for ring in 0..3u8 {
                let mark = 250 - ring;
                for y in 0..r.h { for x in 0..r.w {
                    let i = ((r.y + y) * self.page + r.x + x) * 4;
                    if page[i + 3] != 0 { continue }
                    let (mut sum, mut n) = ([0u32; 3], 0);
                    let mut add = |j: usize| if page[j + 3] > mark { for k in 0..3 { sum[k] += page[j + k] as u32 } n += 1 };
                    if x > 0 { add(i - 4) }
                    if x + 1 < r.w { add(i + 4) }
                    if y > 0 { add(i - self.page * 4) }
                    if y + 1 < r.h { add(i + self.page * 4) }
                    if n > 0 { for k in 0..3 { page[i + k] = (sum[k] / n) as u8 } page[i + 3] = mark }
                } }
            }
        }
    }

    /// Gives places that no photo shows a plain colour from their surroundings, and builds the final parts.
    pub fn finish(&mut self, mesh: &Mesh) -> Vec<Part> {
        let nf = mesh.tri.len();
        let plain = self.plain_colors(nf);
        let size = self.page as f32;
        let normals = mesh.normals();
        let mut parts: Vec<Part> = self.pages.iter().map(|_| Part::default()).collect();
        let (mut at, mut swatch) = (vec![u32::MAX; self.uv.len()], HashMap::<[u8; 3], usize>::new());
        for f in 0..nf {
            let t = mesh.tri[f];
            if self.chart[f] >= 0 {
                let r = self.rects[self.chart[f] as usize];
                let part = &mut parts[r.page];
                for k in 0..3 {
                    let n = self.node[f][k] as usize;
                    if at[n] == u32::MAX {
                        at[n] = part.pos.len() as u32;
                        let p = (self.uv[n] - r.lo) * r.scale + v2((r.x + PAD) as f32 + 0.5, (r.y + PAD) as f32 + 0.5);
                        part.pos.push(mesh.pos[t[k] as usize]); part.normal.push(normals[t[k] as usize]); part.uv.push(p * (1.0 / size));
                    }
                    part.index.push(at[n]);
                }
            } else {
                let q = plain[f].arr().map(|c| c as u8 / 6);
                let row = self.page / 4;
                let i = swatch.len().min(row * (PALETTE / 4) - 1);
                let i = *swatch.entry(q).or_insert(i);
                for y in 0..4 { for x in 0..4 {
                    let p = ((i / row * 4 + y) * self.page + i % row * 4 + x) * 4;
                    for k in 0..3 { self.pages[0][p + k] = (q[k] as u32 * 6 + 3).min(255) as u8 }
                    self.pages[0][p + 3] = 255;
                } }
                let part = &mut parts[0];
                for k in 0..3 {
                    part.index.push(part.pos.len() as u32);
                    part.pos.push(mesh.pos[t[k] as usize]); part.normal.push(normals[t[k] as usize]);
                    part.uv.push(v2((i % row * 4 + 2) as f32 / size, (i / row * 4 + 2) as f32 / size));
                }
            }
        }
        for p in &mut self.pages { fill_gaps(p, self.page, self.page) }
        parts
    }

    fn plain_colors(&self, nf: usize) -> Vec<V3> {
        let mut color = vec![V3::splat(128.0); nf];
        let mut known: Vec<bool> = self.label.iter().map(|&l| l >= 0).collect();
        let mut edge = vec![];
        for f in 0..nf {
            if known[f] { continue }
            for k in 0..3 {
                let g = self.nb[f * 3 + k];
                if g < 0 || self.label[g as usize] < 0 { continue }
                let (g, r) = (g as usize, self.rects[self.chart[g as usize] as usize]);
                let [a, b, c] = self.node[g].map(|i| self.uv[i as usize]);
                let p = ((a + b + c) * (1.0 / 3.0) - r.lo) * r.scale + v2((r.x + PAD) as f32, (r.y + PAD) as f32);
                color[g] = sample(&self.pages[r.page], self.page, self.page, p.x, p.y);
                edge.push(f);
            }
        }
        while !edge.is_empty() {
            edge.sort_unstable(); edge.dedup();
            let (mut found, mut next) = (vec![], vec![]);
            for &f in &edge {
                if known[f] { continue }
                let (mut s, mut n) = (V3::ZERO, 0.0);
                for k in 0..3 {
                    let g = self.nb[f * 3 + k];
                    if g < 0 { continue }
                    if known[g as usize] { s += color[g as usize]; n += 1.0 } else { next.push(g as usize) }
                }
                if n > 0.0 { found.push((f, s / n)) }
            }
            if found.is_empty() { break }
            for (f, c) in found { color[f] = c; known[f] = true }
            edge = next;
        }
        color
    }
}

/// Places every group's box on the pages. Returns the number of pages.
fn pack(rects: &mut [Rect], native: &[f32], extent: &[V2], density: f32, o: &Options) -> usize {
    for (c, r) in rects.iter_mut().enumerate() {
        let room = (o.page - 2 * PAD - 2) as f32;
        r.scale = (density / native[c]).min(1.0).min(room / extent[c].x.max(1.0)).min((room - PALETTE as f32) / extent[c].y.max(1.0));
        r.w = (extent[c].x * r.scale) as usize + 2 + 2 * PAD; r.h = (extent[c].y * r.scale) as usize + 2 + 2 * PAD;
    }
    let mut order: Vec<usize> = (0..rects.len()).collect();
    order.sort_by_key(|&c| std::cmp::Reverse((rects[c].h, rects[c].w)));
    // Skyline packing: put each box where it sits lowest.
    let mut pages: Vec<Vec<(usize, usize, usize)>> = vec![vec![(0, PALETTE, o.page)]];
    for c in order {
        let (w, h) = (rects[c].w, rects[c].h);
        let mut p = 0;
        loop {
            if p == pages.len() { if p >= o.max_pages { return p + 1 } pages.push(vec![(0, 0, o.page)]) }
            let line = &pages[p];
            let mut best = (usize::MAX, 0);
            for i in 0..line.len() {
                if line[i].0 + w > o.page { break }
                let (mut y, mut j, mut left) = (0, i, w as isize);
                while left > 0 { y = y.max(line[j].1); left -= line[j].2 as isize; j += 1 }
                if y + h <= o.page && y < best.0 { best = (y, i) }
            }
            if best.0 == usize::MAX { p += 1; continue }
            let x = line[best.1].0;
            let mut out = line[..best.1].to_vec();
            out.push((x, best.0 + h, w));
            for s in &line[best.1..] { if s.0 + s.2 > x + w { let from = s.0.max(x + w); out.push((from, s.1, s.0 + s.2 - from)) } }
            pages[p] = out;
            (rects[c].page, rects[c].x, rects[c].y) = (p, x, best.0);
            break;
        }
    }
    pages.len()
}

/// Picks one photo per triangle: sharp, but with few switches between neighbours (loopy belief propagation).
fn choose(mesh: &Mesh, nb: &[i32], views: &[View]) -> Vec<i32> {
    let nf = mesh.tri.len();
    let (mut view, mut score, mut color) = (vec![-1i32; nf * KEEP], vec![0f32; nf * KEEP], vec![V3::ZERO; nf * KEEP]);
    for (vi, v) in views.iter().enumerate() {
        for f in 0..nf {
            let [a, b, c] = mesh.corners(f);
            let (mid, n) = ((a + b + c) / 3.0, (b - a).cross(c - a));
            let ray = v.pose.t - mid;
            let (dist, area) = (ray.len(), n.len());
            let facing = ray.dot(n) / (dist * area).max(1e-12);
            if !(facing >= 0.2 && dist < 6.0) { continue }
            // Pixels per metre, seen square on. The middle of a photo is sharper than its corners.
            let mut s = facing / dist / (1.0 + 0.25 * v.blur);
            let slot = f * KEEP;
            if s <= score[slot + KEEP - 1] { continue }
            let (Some(m), Some(pa), Some(pb), Some(pc)) = (v.see(mid, false), v.see(a, false), v.see(b, false), v.see(c, false)) else { continue };
            let (ax, ay) = ((m.x - v.small.cx) / v.small.w as f32, (m.y - v.small.cy) / v.small.h as f32);
            s *= 1.0 - 0.5 * (ax * ax + ay * ay);
            if [mid, a, b, c].iter().any(|&p| v.see(p, true).is_none()) { s *= 0.3 }
            let mut at = slot + KEEP - 1;
            if s <= score[at] { continue }
            while at > slot && score[at - 1] < s { score[at] = score[at - 1]; view[at] = view[at - 1]; color[at] = color[at - 1]; at -= 1 }
            score[at] = s; view[at] = vi as i32;
            color[at] = (v.color(m.x, m.y) + v.color(pa.x, pa.y) + v.color(pb.x, pb.y) + v.color(pc.x, pc.y)) / 4.0;
        }
    }
    let mut count = vec![0usize; nf];
    let mut cost = vec![0f32; nf * KEEP];
    for f in 0..nf {
        let s = f * KEEP;
        let k = (0..KEEP).take_while(|&i| view[s + i] >= 0).count();
        count[f] = k;
        // A photo that disagrees with the rest likely shows a person or something else in the way.
        if k >= 4 {
            let median = |ch: usize| { let mut v: Vec<f32> = (0..k).map(|i| color[s + i].arr()[ch]).collect(); v.sort_by(f32::total_cmp); v[k / 2] };
            let mid = v3(median(0), median(1), median(2));
            for i in 0..k { let off = (color[s + i] - mid).len(); if off > 60.0 { score[s + i] *= 0.15 } else if off > 35.0 { score[s + i] *= 0.6 } }
        }
        let top = score[s..s + k].iter().fold(1e-12f32, |a, &b| a.max(b));
        for i in 0..k { cost[s + i] = 1.0 - score[s + i] / top }
    }
    // Message into triangle f from its neighbour on side k.
    let switch = 0.6f32;
    let mut now = vec![0f32; nf * 3 * KEEP];
    let mut next = now.clone();
    for _ in 0..30 {
        for f in 0..nf {
            if count[f] == 0 { continue }
            for k in 0..3 {
                let g = nb[f * 3 + k];
                if g < 0 || count[g as usize] == 0 { continue }
                let g = g as usize;
                let back = (0..3).position(|s| nb[g * 3 + s] == f as i32).unwrap_or(0);
                let (mut h, mut low) = ([f32::INFINITY; KEEP], f32::INFINITY);
                for i in 0..count[g] {
                    let mut s = cost[g * KEEP + i];
                    for side in 0..3 { if side != back { s += now[(g * 3 + side) * KEEP + i] } }
                    h[i] = s; low = low.min(s);
                }
                for i in 0..count[f] {
                    let mut m = low + switch;
                    for j in 0..count[g] { if view[g * KEEP + j] == view[f * KEEP + i] { m = m.min(h[j]) } }
                    let at = (f * 3 + k) * KEEP + i;
                    next[at] = 0.5 * now[at] + 0.5 * (m - low);
                }
            }
        }
        std::mem::swap(&mut now, &mut next);
    }
    (0..nf).map(|f| {
        let (mut best, mut low) = (-1, f32::INFINITY);
        for i in 0..count[f] {
            let s = cost[f * KEEP + i] + (0..3).map(|k| now[(f * 3 + k) * KEEP + i]).sum::<f32>();
            if s < low { low = s; best = view[f * KEEP + i] }
        }
        best
    }).collect()
}

/// Finds a smooth brightness change per group, so that groups match where they touch. Returns a log gain per point.
fn level<'a>(mesh: &Mesh, view_of: &dyn Fn(usize) -> &'a View, node: &[[u32; 3]], verts: &[(u32, u32)], of_vertex: &[i32], next: &[i32]) -> Vec<V3> {
    let n = verts.len();
    let color: Vec<(V3, bool)> = verts.iter().map(|&(p, c)| {
        let v = view_of(c as usize);
        let p = v.small.project(v.pose.to_camera(mesh.pos[p as usize]));
        // A small average, since photos never line up perfectly.
        let c = (v.color(p.x, p.y) + v.color(p.x - 1.5, p.y) + v.color(p.x + 1.5, p.y) + v.color(p.x, p.y - 1.5) + v.color(p.x, p.y + 1.5)) / 5.0;
        let l = |x: f32| (x / 255.0 + 0.02).ln();
        (v3(l(c.x), l(c.y), l(c.z)), c.top() < 250.0 && c.low() > 6.0)
    }).collect();
    let mut pairs: Vec<(u32, u32, f32, V3)> = vec![]; // a, b, weight, wanted gain[a] - gain[b]
    for &first in of_vertex {
        let mut a = first;
        while a >= 0 {
            let mut b = next[a as usize];
            while b >= 0 {
                let ((ca, oa), (cb, ob)) = (color[a as usize], color[b as usize]);
                let d = cb - ca;
                // A big difference is a misplaced edge, not exposure.
                let far = d.x.abs().max(d.y.abs()).max(d.z.abs()) / 0.5;
                pairs.push((a as u32, b as u32, if oa && ob { 1.0 } else { 0.05 } / (1.0 + far * far), d));
                b = next[b as usize];
            }
            a = next[a as usize];
        }
    }
    for t in node { if t[0] != u32::MAX { for k in 0..3 { let (a, b) = (t[k], t[(k + 1) % 3]); if a < b { pairs.push((a, b, 2.0, V3::ZERO)) } } } }
    // Conjugate gradients.
    let hold = 0.002f32;
    let (mut diag, mut r) = (vec![hold; n], vec![V3::ZERO; n]);
    for &(a, b, w, d) in &pairs { let (a, b) = (a as usize, b as usize); diag[a] += w; diag[b] += w; r[a] += d * w; r[b] -= d * w }
    let mut x = vec![V3::ZERO; n];
    let mut p: Vec<V3> = (0..n).map(|i| r[i] / diag[i]).collect();
    let mut rz = (0..n).fold(V3::ZERO, |s, i| s + r[i] * p[i]);
    let ratio = |a: V3, b: V3| v3(a.x / b.x.max(1e-20), a.y / b.y.max(1e-20), a.z / b.z.max(1e-20));
    for _ in 0..200 {
        if rz.top() < 1e-6 { break }
        let mut ap: Vec<V3> = p.iter().map(|&q| q * hold).collect();
        for &(a, b, w, _) in &pairs { let (a, b) = (a as usize, b as usize); let d = (p[a] - p[b]) * w; ap[a] += d; ap[b] -= d }
        let alpha = ratio(rz, (0..n).fold(V3::ZERO, |s, i| s + p[i] * ap[i]));
        let mut now = V3::ZERO;
        for i in 0..n { x[i] += alpha * p[i]; r[i] -= alpha * ap[i]; now += r[i] * r[i] / diag[i] }
        let beta = ratio(now, rz);
        for i in 0..n { p[i] = r[i] / diag[i] + beta * p[i] }
        rz = now;
    }
    x.into_iter().map(|g| g.max(V3::splat(-0.7)).min(V3::splat(0.7))).collect()
}

pub fn halved(px: &[u8], w: usize, h: usize) -> Vec<u8> {
    let (hw, hh) = (w / 2, h / 2);
    let mut out = vec![255; hw * hh * 4];
    for y in 0..hh { for x in 0..hw { for k in 0..3 {
        let i = (y * 2 * w + x * 2) * 4 + k;
        out[(y * hw + x) * 4 + k] = ((px[i] as u32 + px[i + 4] as u32 + px[i + w * 4] as u32 + px[i + w * 4 + 4] as u32 + 2) / 4) as u8;
    } } }
    out
}

/// Fills pixels that have no colour (alpha 0) from their surroundings, so that small copies of a texture get no dark seams.
fn fill_gaps(px: &mut [u8], w: usize, h: usize) {
    let (hw, hh) = (w / 2, h / 2);
    if hw == 0 || hh == 0 { return }
    let mut small = vec![0u8; hw * hh * 4];
    for y in 0..hh { for x in 0..hw {
        let (mut s, mut n) = ([0u32; 3], 0);
        let i = (y * 2 * w + x * 2) * 4;
        for j in [i, i + 4, i + w * 4, i + w * 4 + 4] { if px[j + 3] > 0 { for k in 0..3 { s[k] += px[j + k] as u32 } n += 1 } }
        if n > 0 { let o = (y * hw + x) * 4; for k in 0..3 { small[o + k] = (s[k] / n) as u8 } small[o + 3] = 255 }
    } }
    fill_gaps(&mut small, hw, hh);
    for y in 0..h { for x in 0..w {
        let i = (y * w + x) * 4;
        if px[i + 3] == 0 { let o = ((y / 2).min(hh - 1) * hw + (x / 2).min(hw - 1)) * 4; px[i..i + 3].copy_from_slice(&small[o..o + 3]) }
        px[i + 3] = 255;
    } }
}
