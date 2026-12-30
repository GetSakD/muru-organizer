// Runs the engine (Rust, compiled to WebAssembly) step by step.
import wasm from "./engine-wasm.js";

export const QUALITY = {
  fast: { voxel: 0.025, triangles: 80000, page: 4096, pages: 2, finest: 0.003, passes: 1, rounds: 10, depths: 220, photos: 90 },
  high: { voxel: 0.016, triangles: 200000, page: 4096, pages: 4, finest: 0.0012, passes: 2, rounds: 25, depths: 450, photos: 170 },
  max: { voxel: 0.012, triangles: 400000, page: 4096, pages: 7, finest: 0.0007, passes: 2, rounds: 30, depths: 700, photos: 260 },
};

/**
 * scan.depths: {mm, conf, w, h, cam, pose, time}, scan.photos: {w, h, cam, pose, time, blur} at full size.
 * io.photo(i, small) gives {data, w, h} in RGBA. io.jpeg(data, w, h) gives a Uint8Array.
 */
export async function buildRoom(scan, q, io, progress = () => {}) {
  const bytes = Uint8Array.from(atob(wasm), c => c.charCodeAt(0));
  const { instance: { exports: e } } = await WebAssembly.instantiate(bytes, {});
  const put = a => { const p = e.alloc(a.byteLength); new Uint8Array(e.memory.buffer, p >>> 0, a.byteLength).set(new Uint8Array(a.buffer, a.byteOffset, a.byteLength)); return [p, a.byteLength]; };
  const drop = (...all) => all.forEach(([p, n]) => e.release(p, n));
  const info = f => put(new Float32Array([...f.cam, ...f.pose]));

  e.reset(q.voxel, 60000);
  for (const d of scan.depths) {
    const a = put(d.mm), b = put(d.conf), c = info(d);
    e.add_depth(a[0], b[0], d.w, d.h, c[0], d.time);
    drop(a, b, c);
  }
  scan.depths.length || fail("no-depth");
  const turned = e.check_axes();
  for (let pass = 0; pass < q.passes; pass++) {
    for (let i = 0; i < scan.depths.length; i++) {
      if (e.stitch(pass, i)) { pass = -1; break; }        // a very big place: start over with a coarser grid
      if (i % 5 === 0) await progress("stitch", (pass + i / scan.depths.length) / q.passes);
    }
  }
  await progress("shape", 0);
  const triangles = e.shape(q.triangles);
  if (!triangles) fail("no-surface");
  const size = [...new Float32Array(e.memory.buffer, e.room_size() >>> 0, 3)];

  for (let i = 0; i < scan.photos.length; i++) {
    const p = scan.photos[i], t = await io.photo(i, true), a = put(t.data), b = info(p);
    e.add_photo(a[0], t.w, t.h, p.w, p.h, b[0], p.time, p.blur);
    drop(a, b);
    if (i % 5 === 0) await progress("match", 0.4 * i / scan.photos.length);
  }
  let mismatch = [];
  for (let r = 0; r < q.rounds; r++) { mismatch.push(e.match_photos()); await progress("match", 0.4 + 0.6 * r / q.rounds); }

  await progress("texture", 0);
  const pages = e.texture(q.page, q.pages, q.finest);
  for (let i = 0; i < scan.photos.length; i++) {
    if (!e.needs(i)) continue;
    const t = await io.photo(i, false), a = put(t.data);
    e.paint(i, a[0], t.w, t.h);
    drop(a);
    await progress("texture", 0.2 + 0.7 * i / scan.photos.length);
  }
  e.finish();
  const parts = [];
  for (let i = 0; i < pages; i++) {
    const n = e.part_len(i, 0), get = (what, T, len) => new T(e.memory.buffer, e.part_data(i, what) >>> 0, len).slice();
    if (!n) continue;
    const px = new Uint8ClampedArray(e.memory.buffer, e.page_pixels(i) >>> 0, q.page * q.page * 4).slice();
    parts.push({ position: get(0, Float32Array, n * 3), normal: get(1, Float32Array, n * 3), uv: get(2, Float32Array, n * 2),
      index: get(3, Uint32Array, e.part_len(i, 3)), jpeg: await io.jpeg(px, q.page, q.page) });
  }
  await progress("texture", 1);
  return { parts, size, triangles, turned, mismatch };
}
const fail = code => { throw new Error({ "no-depth": "This recording has no LiDAR depth.", "no-surface": "I couldn't find any surfaces. Record again, 3 to 10 feet from the walls." }[code]); };

/** Packs a room into one .glb file. */
export function toGLB(room) {
  const bin = [], views = [], accessors = [], primitives = [], images = [], textures = [], materials = [];
  let length = 0;
  const view = (data, target) => {
    const b = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    views.push({ buffer: 0, byteOffset: length, byteLength: b.length, ...(target && { target }) });
    bin.push(b); length += b.length;
    if (length % 4) { bin.push(new Uint8Array(4 - length % 4)); length += 4 - length % 4; }
    return views.length - 1;
  };
  const accessor = (data, type, componentType, per, target, extra) =>
    accessors.push({ bufferView: view(data, target), componentType, count: data.length / per, type, ...extra }) - 1;
  for (const p of room.parts) {
    const min = [Infinity, Infinity, Infinity], max = [-Infinity, -Infinity, -Infinity];
    p.position.forEach((v, i) => { min[i % 3] = Math.min(min[i % 3], v); max[i % 3] = Math.max(max[i % 3], v); });
    const attributes = { POSITION: accessor(p.position, "VEC3", 5126, 3, 34962, { min, max }), NORMAL: accessor(p.normal, "VEC3", 5126, 3, 34962), TEXCOORD_0: accessor(p.uv, "VEC2", 5126, 2, 34962) };
    const indices = accessor(p.index, "SCALAR", 5125, 1, 34963);
    images.push({ bufferView: view(p.jpeg), mimeType: "image/jpeg" });
    textures.push({ source: images.length - 1, sampler: 0 });
    materials.push({ pbrMetallicRoughness: { baseColorTexture: { index: textures.length - 1 }, metallicFactor: 0, roughnessFactor: 1 }, extensions: { KHR_materials_unlit: {} } });
    primitives.push({ attributes, indices, material: materials.length - 1 });
  }
  let json = new TextEncoder().encode(JSON.stringify({
    asset: { version: "2.0", generator: "Room Scanner" }, extensionsUsed: ["KHR_materials_unlit"], scene: 0, scenes: [{ nodes: [0] }],
    nodes: [{ mesh: 0, name: "Room" }], meshes: [{ primitives }], samplers: [{ magFilter: 9729, minFilter: 9987, wrapS: 33071, wrapT: 33071 }],
    images, textures, materials, accessors, bufferViews: views, buffers: [{ byteLength: length }], extras: { size: room.size },
  }));
  if (json.length % 4) { const j = new Uint8Array(json.length + 4 - json.length % 4).fill(32); j.set(json); json = j; }
  const u32 = (...v) => new Uint8Array(new Uint32Array(v).buffer);
  return new Blob([u32(0x46546c67, 2, 28 + json.length + length, json.length, 0x4e4f534a), json, u32(length, 0x004e4942), ...bin], { type: "model/gltf-binary" });
}
