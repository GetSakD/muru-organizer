// Reads Stray Scanner recordings: a folder (or a zip of it) with rgb.mp4, depth/*.png, confidence/*.png,
// odometry.csv and camera_matrix.csv.

const inflate = async (blob, kind) =>
  new Uint8Array(await new Response(blob.stream().pipeThrough(new DecompressionStream(kind))).arrayBuffer());

/** Lists the files in a zip as {path, blob()} without unpacking them. Handles zips over 4 GB. */
export async function readZip(file) {
  const tail = new DataView(await file.slice(Math.max(0, file.size - 66000)).arrayBuffer());
  let end = tail.byteLength - 22;
  while (end >= 0 && tail.getUint32(end, true) !== 0x06054b50) end--;
  if (end < 0) throw new Error("This zip file is damaged or not complete.");
  let count = tail.getUint16(end + 10, true), size = tail.getUint32(end + 12, true), at = tail.getUint32(end + 16, true);
  if (at === 0xffffffff || count === 0xffff || size === 0xffffffff) {
    const where = Number(tail.getBigUint64(end - 20 + 8, true));
    const big = new DataView(await file.slice(where, where + 56).arrayBuffer());
    count = Number(big.getBigUint64(32, true)); size = Number(big.getBigUint64(40, true)); at = Number(big.getBigUint64(48, true));
  }
  const list = new DataView(await file.slice(at, at + size).arrayBuffer()), out = [], text = new TextDecoder();
  for (let p = 0, i = 0; i < count && p + 46 <= list.byteLength; i++) {
    const method = list.getUint16(p + 10, true), nameLength = list.getUint16(p + 28, true), extra = list.getUint16(p + 30, true);
    let packed = list.getUint32(p + 20, true), full = list.getUint32(p + 24, true), start = list.getUint32(p + 42, true);
    const path = text.decode(new Uint8Array(list.buffer, p + 46, nameLength));
    for (let e = p + 46 + nameLength; e + 4 <= p + 46 + nameLength + extra;) {
      const id = list.getUint16(e, true), n = list.getUint16(e + 2, true);
      if (id === 1) {
        let q = e + 4;
        const next = () => { q += 8; return Number(list.getBigUint64(q - 8, true)); };
        if (full === 0xffffffff) full = next();
        if (packed === 0xffffffff) packed = next();
        if (start === 0xffffffff) start = next();
      }
      e += 4 + n;
    }
    p += 46 + nameLength + extra + list.getUint16(p + 32, true);
    if (path.endsWith("/")) continue;
    out.push({ path, async blob() {
      const head = new DataView(await file.slice(start, start + 30).arrayBuffer());
      const from = start + 30 + head.getUint16(26, true) + head.getUint16(28, true), data = file.slice(from, from + packed);
      return method === 0 ? data : new Blob([await inflate(data, "deflate-raw")]);
    } });
  }
  return out;
}

/** Reads a grey PNG with 8 or 16 bits per pixel. (Canvas would cut 16-bit depth down to 8 bits.) */
export async function readGrayPNG(blob) {
  const b = new Uint8Array(await blob.arrayBuffer()), v = new DataView(b.buffer);
  if (b.length < 33 || v.getUint32(0) !== 0x89504e47) throw new Error("A depth picture in this recording could not be read.");
  const w = v.getUint32(16), h = v.getUint32(20), bits = b[24], type = b[25], parts = [];
  if (type !== 0 || (bits !== 8 && bits !== 16) || b[28] !== 0) throw new Error("The depth pictures in this recording are in a format I don't know.");
  for (let p = 8; p + 8 <= b.length;) {
    const n = v.getUint32(p);
    if (v.getUint32(p + 4) === 0x49444154) parts.push(b.subarray(p + 8, p + 8 + n));
    p += 12 + n;
  }
  const raw = await inflate(new Blob(parts), "deflate"), bpp = bits / 8, row = w * bpp;
  let above = new Uint8Array(row);
  const out = bits === 16 ? new Uint16Array(w * h) : new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    const filter = raw[y * (row + 1)], line = raw.subarray(y * (row + 1) + 1, (y + 1) * (row + 1));
    for (let x = 0; x < row; x++) {
      const a = x >= bpp ? line[x - bpp] : 0, u = above[x], c = x >= bpp ? above[x - bpp] : 0;
      if (filter === 1) line[x] += a;
      else if (filter === 2) line[x] += u;
      else if (filter === 3) line[x] += (a + u) >> 1;
      else if (filter === 4) {
        const p = a + u - c, pa = Math.abs(p - a), pb = Math.abs(p - u), pc = Math.abs(p - c);
        line[x] += pa <= pb && pa <= pc ? a : pb <= pc ? u : c;
      }
    }
    for (let x = 0; x < w; x++) out[y * w + x] = bits === 16 ? line[x * 2] << 8 | line[x * 2 + 1] : line[x];
    above = line;
  }
  return { w, h, data: out };
}

/** Finds the recording among the files. `files` is a list of {path, blob()}. */
export async function openRecording(files) {
  files = files.filter(f => !/(^|\/)(\.|__MACOSX)/.test(f.path));
  const csv = files.find(f => /(^|\/)odometry\.csv$/.test(f.path));
  if (!csv) throw new Error("I can't find a Stray Scanner recording here. Choose the whole folder that has rgb.mp4 and odometry.csv in it.");
  const base = csv.path.slice(0, -"odometry.csv".length), get = new Map(files.map(f => [f.path, f]));
  const video = get.get(base + "rgb.mp4");
  if (!video) throw new Error("The video (rgb.mp4) is missing from this recording.");

  const [head, ...rows] = (await (await csv.blob()).text()).trim().split(/\r?\n/).map(l => l.split(",").map(s => s.trim()));
  const col = Object.fromEntries(head.map((n, i) => [n, i]));
  let k = null;
  const matrix = get.get(base + "camera_matrix.csv");
  if (matrix) {
    const m = (await (await matrix.blob()).text()).trim().split(/\s*[,\n]\s*/).map(Number);
    if (m.length >= 9) k = m[2] > 1 ? [m[0], m[4], m[2], m[5]] : [m[0], m[4], m[6], m[7]];
  }
  const frames = [];
  rows.forEach((r, i) => {
    const n = name => Number(r[col[name]]);
    const pose = ["x", "y", "z", "qx", "qy", "qz", "qw"].map(n);
    const own = col.fx === undefined ? k : ["fx", "fy", "cx", "cy"].map(n);
    const cam = own && own.every(v => v > 0) ? own : k;
    const id = (r[col.frame] ?? String(i)).padStart(6, "0");
    const depth = get.get(`${base}depth/${id}.png`), conf = get.get(`${base}confidence/${id}.png`);
    if (cam && pose.every(Number.isFinite) && depth) frames.push({ index: Number(id), time: n("timestamp"), pose, cam, depth, conf });
  });
  if (frames.length < 20) throw new Error("This recording is too short, or its LiDAR depth is missing. Record a room for about a minute.");
  return { name: base.replace(/\/$/, "").split("/").pop() || "Room", frames, rows: rows.length, video };
}

const turn = (a, b) => 2 * Math.acos(Math.min(1, Math.abs(a[3] * b[3] + a[4] * b[4] + a[5] * b[5] + a[6] * b[6])));
const move = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);

/** Chooses which moments to use: depth maps spread evenly over the camera's path, and the sharpest video frame of each stretch. */
export function pick(frames, maxDepths, maxPhotos) {
  const n = frames.length, path = [0], blur = [];
  for (let i = 0; i < n; i++) {
    const a = frames[Math.max(0, i - 2)], b = frames[Math.min(n - 1, i + 2)], dt = Math.max(1e-3, b.time - a.time);
    // Rough motion blur in pixels at 1/100 s.
    blur.push((turn(a.pose, b.pose) + move(a.pose, b.pose) / 2) / dt * 0.01 * frames[i].cam[0]);
    if (i) path.push(path[i - 1] + turn(frames[i - 1].pose, frames[i].pose) + move(frames[i - 1].pose, frames[i].pose));
  }
  const total = path[n - 1], spread = (count, least, best) => {
    const step = Math.max(total / count, least), out = [];
    for (let i = 0; i < n;) {
      const from = path[i];
      let j = i, top = i;
      while (j < n && (j === i || path[j] < from + step)) { if (best && blur[j] < blur[top]) top = j; j++; }
      out.push(top);
      i = j;
    }
    return out;
  };
  return { depths: spread(maxDepths, 0.02, false), photos: spread(maxPhotos, 0.1, true).map(i => ({ i, blur: blur[i] })) };
}
