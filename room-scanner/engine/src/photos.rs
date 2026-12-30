use crate::geom::*;

/// One photo while the engine works: where it was taken, a small copy, and how far each pixel's surface is.
pub struct View {
    pub cam: Camera,   // full size
    pub small: Camera, // the small copy
    pub blur: f32,
    pub thumb: Vec<u8>, // RGBA
    pub pose: Pose,
    pub depth: Vec<f32>,
}

/// Colour (0..255) between pixels. Points outside use the nearest edge pixel.
#[inline(always)] pub fn sample(px: &[u8], w: usize, h: usize, u: f32, v: f32) -> V3 {
    let (x, y) = (u.clamp(0.0, w as f32 - 1.001), v.clamp(0.0, h as f32 - 1.001));
    let (x0, y0) = (x as usize, y as usize);
    let (fx, fy) = (x - x0 as f32, y - y0 as f32);
    let i = (y0 * w + x0) * 4;
    let c = |k: usize| v3(px[k] as f32, px[k + 1] as f32, px[k + 2] as f32);
    (c(i) * (1.0 - fx) + c(i + 4) * fx) * (1.0 - fy) + (c(i + w * 4) * (1.0 - fx) + c(i + w * 4 + 4) * fx) * fy
}

impl View {
    #[inline(always)] pub fn color(&self, u: f32, v: f32) -> V3 { sample(&self.thumb, self.small.w, self.small.h, u, v) }

    /// Draws the mesh from this camera and keeps the distance of the nearest surface at each pixel.
    pub fn draw_depth(&mut self, m: &Mesh) {
        let (k, w, h) = (self.small, self.small.w, self.small.h);
        let inv = self.pose.inverse();
        self.depth.clear();
        self.depth.resize(w * h, f32::INFINITY);
        let cam: Vec<V3> = m.pos.iter().map(|&p| inv.apply(p)).collect();
        for t in &m.tri {
            let [a, b, c] = t.map(|i| cam[i as usize]);
            if a.z.min(b.z).min(c.z) < 0.05 { continue }
            let (pa, pb, pc) = (k.project(a), k.project(b), k.project(c));
            let (x0, x1) = (pa.x.min(pb.x).min(pc.x).ceil().max(0.0), pa.x.max(pb.x).max(pc.x).min(w as f32 - 1.0));
            let (y0, y1) = (pa.y.min(pb.y).min(pc.y).ceil().max(0.0), pa.y.max(pb.y).max(pc.y).min(h as f32 - 1.0));
            if !(x0 <= x1 && y0 <= y1) { continue }
            let area = (pb.x - pa.x) * (pc.y - pa.y) - (pb.y - pa.y) * (pc.x - pa.x);
            if area.abs() < 1e-6 { continue }
            let (inv_area, ia, ib, ic) = (1.0 / area, 1.0 / a.z, 1.0 / b.z, 1.0 / c.z);
            for y in y0 as usize..=y1 as usize {
                for x in x0 as usize..=x1 as usize {
                    let p = v2(x as f32, y as f32);
                    let u = ((pb.x - p.x) * (pc.y - p.y) - (pb.y - p.y) * (pc.x - p.x)) * inv_area;
                    let v = ((pc.x - p.x) * (pa.y - p.y) - (pc.y - p.y) * (pa.x - p.x)) * inv_area;
                    let s = 1.0 - u - v;
                    if u < 0.0 || v < 0.0 || s < 0.0 { continue }
                    let z = 1.0 / (u * ia + v * ib + s * ic);
                    let d = &mut self.depth[y * w + x];
                    if z < *d { *d = z }
                }
            }
        }
    }

    /// Where a point lands in the small copy, if nothing is in front of it. `clear` also asks for no edge close by.
    #[inline(always)] pub fn see(&self, p: V3, clear: bool) -> Option<V2> {
        let c = self.pose.to_camera(p);
        if c.z < 0.1 { return None }
        let (uv, w, h) = (self.small.project(c), self.small.w, self.small.h);
        if !(uv.x >= 2.0 && uv.y >= 2.0 && uv.x <= (w - 3) as f32 && uv.y <= (h - 3) as f32) { return None }
        let (x, y, limit) = ((uv.x + 0.5) as usize, (uv.y + 0.5) as usize, c.z * 0.985 - 0.02);
        if clear {
            for yy in [y - 2, y, y + 2] { for xx in [x - 2, x, x + 2] { if self.depth[yy * w + xx] < limit { return None } } }
        } else if self.depth[y * w + x] < limit { return None }
        Some(uv)
    }
}

/// Lines the photos up with each other to a fraction of a pixel, by making them agree on the brightness of the surface.
pub struct Aligner { ids: Vec<(V3, V3)>, grays: Vec<Vec<f32>>, first: Vec<Pose>, tone: Vec<(f32, f32)>, pub round: usize }

impl Aligner {
    pub fn new(views: &[View], mesh: &Mesh) -> Aligner {
        let normals = mesh.normals();
        let step = (mesh.pos.len() / 40000).max(1);
        let grays = views.iter().map(|v| {
            let (w, h) = (v.small.w, v.small.h);
            let g: Vec<f32> = v.thumb.chunks_exact(4).map(|p| (0.3 * p[0] as f32 + 0.59 * p[1] as f32 + 0.11 * p[2] as f32) / 255.0).collect();
            // A light blur gives the matching a wider reach.
            let mut b = g.clone();
            for y in 1..h - 1 { for i in y * w + 1..y * w + w - 1 {
                b[i] = (4.0 * g[i] + 2.0 * (g[i - 1] + g[i + 1] + g[i - w] + g[i + w]) + g[i - w - 1] + g[i - w + 1] + g[i + w - 1] + g[i + w + 1]) / 16.0;
            } }
            b
        }).collect();
        Aligner {
            ids: (0..mesh.pos.len()).step_by(step).map(|i| (mesh.pos[i], normals[i])).collect(),
            grays, first: views.iter().map(|v| v.pose).collect(), tone: vec![(1.0, 0.0); views.len()], round: 0,
        }
    }

    /// Brightness and its slope.
    #[inline(always)] fn gray(g: &[f32], w: usize, uv: V2) -> (f32, f32, f32) {
        let (x, y) = (uv.x as usize, uv.y as usize);
        let (fx, fy, i) = (uv.x - x as f32, uv.y - y as f32, y * w + x);
        let (a, b, c, d) = (g[i], g[i + 1], g[i + w], g[i + w + 1]);
        let (top, bottom) = (a + (b - a) * fx, c + (d - c) * fx);
        (top + (bottom - top) * fy, (b - a) * (1.0 - fy) + (d - c) * fy, bottom - top)
    }

    /// One round over all photos. Returns the average mismatch in brightness.
    pub fn step(&mut self, views: &mut [View], mesh: &Mesh) -> f32 {
        // Refresh what each photo can see now and then.
        if self.round % 5 == 0 { for v in views.iter_mut() { v.draw_depth(mesh) } }
        self.round += 1;
        let (mut sum, mut count) = (vec![0f32; self.ids.len()], vec![0f32; self.ids.len()]);
        let seen: Vec<Vec<(u32, V2)>> = views.iter().enumerate().map(|(i, v)| {
            let mut out = vec![];
            for (n, &(p, nn)) in self.ids.iter().enumerate() {
                let ray = v.pose.t - p;
                if ray.dot(nn) < 0.3 * ray.len() { continue }
                if let Some(uv) = v.see(p, true) {
                    out.push((n as u32, uv));
                    sum[n] += Self::gray(&self.grays[i], v.small.w, uv).0 * self.tone[i].0 + self.tone[i].1;
                    count[n] += 1.0;
                }
            }
            out
        }).collect();
        let (mut miss, mut pairs) = (0f32, 0f32);
        let mut tones = self.tone.clone();
        for (i, v) in views.iter_mut().enumerate() {
            let (gain, offset) = self.tone[i];
            let (mut a, mut b, mut used) = ([0f64; 64], [0f64; 8], 0f64);
            for &(n, uv) in &seen[i] {
                let n = n as usize;
                if count[n] < 2.0 { continue }
                let (g, gx, gy) = Self::gray(&self.grays[i], v.small.w, uv);
                let own = g * gain + offset;
                // Compare with the other photos only.
                let r = own - (sum[n] - own) / (count[n] - 1.0);
                miss += r.abs().min(0.2); pairs += 1.0;
                let wt = (1.0 / (1.0 + (r / 0.06) * (r / 0.06))) as f64;
                let c = v.pose.to_camera(self.ids[n].0);
                let iz = 1.0 / c.z;
                let (dx, dy) = (gx * v.small.fx * iz * gain, gy * v.small.fy * iz * gain);
                let d = v3(dx, dy, -(dx * c.x + dy * c.y) * iz); // brightness change per metre in camera space
                let m = c.cross(d);
                let j = [m.x, m.y, m.z, d.x, d.y, d.z, g, 1.0].map(|x| x as f64);
                for p in 0..8 { let wj = wt * j[p]; for q in p..8 { a[p * 8 + q] += wj * j[q] } b[p] -= wj * r as f64 }
                used += 1.0;
            }
            if used < 300.0 { continue }
            for p in 0..8 { for q in 0..p { a[p * 8 + q] = a[q * 8 + p] } }
            for k in 0..6 { a[k * 9] += used * 0.002 }
            // Hold exposure near neutral, or all photos could fade to grey together.
            a[54] += used * 0.02; b[6] += used * 0.02 * (1.0 - gain) as f64;
            a[63] += used * 0.02; b[7] -= used * 0.02 * offset as f64;
            if !solve(&mut a, &mut b) { continue }
            let b = b.map(|x| x as f32);
            tones[i] = ((gain + b[6]).clamp(0.4, 2.5), offset + b[7]);
            // The step moves points in camera space, so the camera itself moves the other way.
            let next = v.pose.mul(&Pose::motion(v3(b[0], b[1], b[2]), v3(b[3], b[4], b[5])).inverse()).cleaned();
            let total = self.first[i].inverse().mul(&next);
            if total.t.len() < 0.06 && total.rotation_vector().len() < 0.04 { v.pose = next }
        }
        self.tone = tones;
        miss / pairs.max(1.0)
    }
}
