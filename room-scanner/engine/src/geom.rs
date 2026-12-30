use std::ops::*;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
#[repr(C)]
pub struct V3 { pub x: f32, pub y: f32, pub z: f32 }
#[derive(Clone, Copy, Debug, Default, PartialEq)]
#[repr(C)]
pub struct V2 { pub x: f32, pub y: f32 }

#[inline(always)] pub const fn v3(x: f32, y: f32, z: f32) -> V3 { V3 { x, y, z } }
#[inline(always)] pub const fn v2(x: f32, y: f32) -> V2 { V2 { x, y } }
impl Add for V3 { type Output = V3; #[inline(always)] fn add(self, o: V3) -> V3 { v3(self.x + o.x, self.y + o.y, self.z + o.z) } }
impl Sub for V3 { type Output = V3; #[inline(always)] fn sub(self, o: V3) -> V3 { v3(self.x - o.x, self.y - o.y, self.z - o.z) } }
impl Mul for V3 { type Output = V3; #[inline(always)] fn mul(self, o: V3) -> V3 { v3(self.x * o.x, self.y * o.y, self.z * o.z) } }
impl Mul<f32> for V3 { type Output = V3; #[inline(always)] fn mul(self, s: f32) -> V3 { v3(self.x * s, self.y * s, self.z * s) } }
impl Div<f32> for V3 { type Output = V3; #[inline(always)] fn div(self, s: f32) -> V3 { self * (1.0 / s) } }
impl Neg for V3 { type Output = V3; #[inline(always)] fn neg(self) -> V3 { v3(-self.x, -self.y, -self.z) } }
impl AddAssign for V3 { #[inline(always)] fn add_assign(&mut self, o: V3) { *self = *self + o } }
impl SubAssign for V3 { #[inline(always)] fn sub_assign(&mut self, o: V3) { *self = *self - o } }
impl Add for V2 { type Output = V2; #[inline(always)] fn add(self, o: V2) -> V2 { v2(self.x + o.x, self.y + o.y) } }
impl Sub for V2 { type Output = V2; #[inline(always)] fn sub(self, o: V2) -> V2 { v2(self.x - o.x, self.y - o.y) } }
impl Mul<f32> for V2 { type Output = V2; #[inline(always)] fn mul(self, s: f32) -> V2 { v2(self.x * s, self.y * s) } }

impl V3 {
    pub const ZERO: V3 = v3(0.0, 0.0, 0.0);
    #[inline(always)] pub fn splat(s: f32) -> V3 { v3(s, s, s) }
    #[inline(always)] pub fn dot(self, o: V3) -> f32 { self.x * o.x + self.y * o.y + self.z * o.z }
    #[inline(always)] pub fn cross(self, o: V3) -> V3 {
        v3(self.y * o.z - self.z * o.y, self.z * o.x - self.x * o.z, self.x * o.y - self.y * o.x)
    }
    #[inline(always)] pub fn len(self) -> f32 { self.dot(self).sqrt() }
    #[inline(always)] pub fn unit(self) -> V3 { let l = self.len(); if l > 1e-12 { self / l } else { V3::ZERO } }
    #[inline(always)] pub fn min(self, o: V3) -> V3 { v3(self.x.min(o.x), self.y.min(o.y), self.z.min(o.z)) }
    #[inline(always)] pub fn max(self, o: V3) -> V3 { v3(self.x.max(o.x), self.y.max(o.y), self.z.max(o.z)) }
    #[inline(always)] pub fn arr(self) -> [f32; 3] { [self.x, self.y, self.z] }
    #[inline(always)] pub fn from(a: [f32; 3]) -> V3 { v3(a[0], a[1], a[2]) }
    pub fn top(self) -> f32 { self.x.max(self.y).max(self.z) }
    pub fn low(self) -> f32 { self.x.min(self.y).min(self.z) }
}

/// A rigid camera-to-world pose. The camera looks along +z, with x to the right and y down. World y is up.
#[derive(Clone, Copy, Debug)]
pub struct Pose { pub x: V3, pub y: V3, pub z: V3, pub t: V3 }

impl Pose {
    pub const IDENTITY: Pose = Pose { x: v3(1.0, 0.0, 0.0), y: v3(0.0, 1.0, 0.0), z: v3(0.0, 0.0, 1.0), t: V3::ZERO };
    /// Position, then a unit quaternion (x, y, z, w).
    pub fn from_quat(p: &[f32]) -> Pose {
        let n = (p[3] * p[3] + p[4] * p[4] + p[5] * p[5] + p[6] * p[6]).sqrt().max(1e-9);
        let (x, y, z, w) = (p[3] / n, p[4] / n, p[5] / n, p[6] / n);
        Pose {
            x: v3(1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y + z * w), 2.0 * (x * z - y * w)),
            y: v3(2.0 * (x * y - z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z + x * w)),
            z: v3(2.0 * (x * z + y * w), 2.0 * (y * z - x * w), 1.0 - 2.0 * (x * x + y * y)),
            t: v3(p[0], p[1], p[2]),
        }
    }
    /// The same camera with y and z turned around (between ARKit's and this engine's axes).
    pub fn flipped(self) -> Pose { Pose { y: -self.y, z: -self.z, ..self } }
    #[inline(always)] pub fn rotate(&self, p: V3) -> V3 { self.x * p.x + self.y * p.y + self.z * p.z }
    #[inline(always)] pub fn apply(&self, p: V3) -> V3 { self.rotate(p) + self.t }
    #[inline(always)] pub fn to_camera(&self, p: V3) -> V3 { let q = p - self.t; v3(self.x.dot(q), self.y.dot(q), self.z.dot(q)) }
    pub fn mul(&self, b: &Pose) -> Pose { Pose { x: self.rotate(b.x), y: self.rotate(b.y), z: self.rotate(b.z), t: self.apply(b.t) } }
    pub fn inverse(&self) -> Pose {
        let (x, y, z) = (v3(self.x.x, self.y.x, self.z.x), v3(self.x.y, self.y.y, self.z.y), v3(self.x.z, self.y.z, self.z.z));
        Pose { x, y, z, t: -(x * self.t.x + y * self.t.y + z * self.t.z) }
    }
    /// A small motion: rotation vector (radians) then translation.
    pub fn motion(w: V3, t: V3) -> Pose {
        let a = w.len();
        if a < 1e-9 { return Pose { t, ..Pose::IDENTITY } }
        let (k, c, s) = (w / a, a.cos(), a.sin());
        let r = |v: V3| v * c + k.cross(v) * s + k * (k.dot(v) * (1.0 - c));
        Pose { x: r(Pose::IDENTITY.x), y: r(Pose::IDENTITY.y), z: r(Pose::IDENTITY.z), t }
    }
    pub fn rotation_vector(&self) -> V3 {
        let c = ((self.x.x + self.y.y + self.z.z - 1.0) / 2.0).clamp(-1.0, 1.0);
        let a = c.acos();
        let v = v3(self.y.z - self.z.y, self.z.x - self.x.z, self.x.y - self.y.x);
        if a < 1e-3 { v * 0.5 } else { v * (a / (2.0 * a.sin())) }
    }
    /// Makes the axes exactly perpendicular again after many multiplications.
    pub fn cleaned(&self) -> Pose {
        let x = self.x.unit();
        let z = x.cross(self.y).unit();
        Pose { x, y: z.cross(x), z, t: self.t }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Camera { pub fx: f32, pub fy: f32, pub cx: f32, pub cy: f32, pub w: usize, pub h: usize }
impl Camera {
    /// The same camera at another image size. Pixel centres are at whole numbers.
    pub fn scaled(&self, w: usize, h: usize) -> Camera {
        let (sx, sy) = (w as f32 / self.w as f32, h as f32 / self.h as f32);
        Camera { fx: self.fx * sx, fy: self.fy * sy, cx: (self.cx + 0.5) * sx - 0.5, cy: (self.cy + 0.5) * sy - 0.5, w, h }
    }
    #[inline(always)] pub fn project(&self, c: V3) -> V2 { let i = 1.0 / c.z; v2(self.fx * c.x * i + self.cx, self.fy * c.y * i + self.cy) }
    #[inline(always)] pub fn ray(&self, u: f32, v: f32) -> V3 { v3((u - self.cx) / self.fx, (v - self.cy) / self.fy, 1.0) }
}

#[derive(Clone, Default)]
pub struct Mesh { pub pos: Vec<V3>, pub tri: Vec<[u32; 3]> }
impl Mesh {
    #[inline(always)] pub fn corners(&self, f: usize) -> [V3; 3] { let t = self.tri[f]; [self.pos[t[0] as usize], self.pos[t[1] as usize], self.pos[t[2] as usize]] }
    /// Length is twice the triangle's area.
    #[inline(always)] pub fn raw_normal(&self, f: usize) -> V3 { let [a, b, c] = self.corners(f); (b - a).cross(c - a) }
    pub fn normals(&self) -> Vec<V3> {
        let mut n = vec![V3::ZERO; self.pos.len()];
        for f in 0..self.tri.len() { let r = self.raw_normal(f); for v in self.tri[f] { n[v as usize] += r } }
        n.into_iter().map(V3::unit).collect()
    }
    /// Drops points that no triangle uses.
    pub fn compacted(self) -> Mesh {
        let mut map = vec![u32::MAX; self.pos.len()];
        let mut out = Mesh::default();
        for mut t in self.tri {
            for v in &mut t {
                let m = &mut map[*v as usize];
                if *m == u32::MAX { *m = out.pos.len() as u32; out.pos.push(self.pos[*v as usize]) }
                *v = *m;
            }
            out.tri.push(t);
        }
        out
    }
    /// For each triangle side (corner k to k+1), the triangle on the other side, or -1.
    pub fn neighbours(&self) -> Vec<i32> {
        let mut sides: Vec<(u64, u32)> = Vec::with_capacity(self.tri.len() * 3);
        for (f, t) in self.tri.iter().enumerate() {
            for k in 0..3 {
                let (a, b) = (t[k] as u64, t[(k + 1) % 3] as u64);
                sides.push((a.min(b) << 32 | a.max(b), (f * 3 + k) as u32));
            }
        }
        sides.sort_unstable();
        let mut out = vec![-1; sides.len()];
        let mut i = 0;
        while i + 1 < sides.len() {
            if sides[i].0 == sides[i + 1].0 {
                out[sides[i].1 as usize] = (sides[i + 1].1 / 3) as i32;
                out[sides[i + 1].1 as usize] = (sides[i].1 / 3) as i32;
                i += 2;
            } else { i += 1 }
        }
        out
    }
}

/// Solves a small system in place. `a` is row-major.
pub fn solve(a: &mut [f64], b: &mut [f64]) -> bool {
    let n = b.len();
    for i in 0..n {
        let mut p = i;
        for r in i + 1..n { if a[r * n + i].abs() > a[p * n + i].abs() { p = r } }
        if a[p * n + i].abs() < 1e-12 { return false }
        if p != i { for c in 0..n { a.swap(i * n + c, p * n + c) } b.swap(i, p) }
        for r in 0..n {
            if r == i { continue }
            let f = a[r * n + i] / a[i * n + i];
            if f == 0.0 { continue }
            for c in i..n { a[r * n + c] -= f * a[i * n + c] }
            b[r] -= f * b[i];
        }
    }
    for i in 0..n { b[i] /= a[i * n + i] }
    b.iter().all(|x| x.is_finite())
}
