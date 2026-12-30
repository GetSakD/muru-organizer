// Reads the depth maps and photos, runs the engine and sends the finished room back. Works in a worker or on the page.
import { readGrayPNG } from "./scan.js";
import { buildRoom, QUALITY, toGLB } from "./engine.js";

const canvas = (w, h) => typeof OffscreenCanvas === "undefined" ? Object.assign(document.createElement("canvas"), { width: w, height: h }) : new OffscreenCanvas(w, h);
const toBlob = c => c.convertToBlob ? c.convertToBlob({ type: "image/jpeg", quality: 0.92 }) : new Promise(r => c.toBlob(r, "image/jpeg", 0.92));

async function pixels(blob, longest) {
  const bitmap = await createImageBitmap(blob), s = Math.min(1, longest / Math.max(bitmap.width, bitmap.height));
  const w = Math.round(bitmap.width * s), h = Math.round(bitmap.height * s), g = canvas(w, h).getContext("2d", { willReadFrequently: true });
  g.imageSmoothingQuality = "high";
  g.drawImage(bitmap, 0, 0, w, h);
  bitmap.close();
  return { data: g.getImageData(0, 0, w, h).data, w, h };
}

/** job: {quality, width, height, frames: [{depth, conf, cam, pose, time}], photos: [{blob, cam, pose, time, blur}]} */
export async function run(job, report) {
  let last = 0;
  const progress = async (stage, share) => {
    report({ stage, share });
    // Let the page breathe when there is no worker.
    if (performance.now() - last > 60) { await new Promise(r => setTimeout(r)); last = performance.now(); }
  };
  const depths = [];
  for (let i = 0; i < job.frames.length; i++) {
    const f = job.frames[i], d = await readGrayPNG(f.depth), c = f.conf && await readGrayPNG(f.conf), sx = d.w / job.width, sy = d.h / job.height;
    depths.push({ mm: d.data, conf: c ? c.data : new Uint8Array(d.w * d.h).fill(2), w: d.w, h: d.h, time: f.time, pose: f.pose,
      cam: [f.cam[0] * sx, f.cam[1] * sy, (f.cam[2] + 0.5) * sx - 0.5, (f.cam[3] + 0.5) * sy - 0.5] });
    if (i % 10 === 0) await progress("depth", i / job.frames.length);
  }
  const photos = job.photos.map(p => ({ ...p, w: job.width, h: job.height }));
  const room = await buildRoom({ depths, photos }, QUALITY[job.quality], {
    photo: (i, small) => pixels(job.photos[i].blob, small ? 640 : 1e9),
    jpeg: async (px, w, h) => {
      const c = canvas(w, h);
      c.getContext("2d").putImageData(new ImageData(px, w, h), 0, 0);
      return new Uint8Array(await (await toBlob(c)).arrayBuffer());
    },
  }, progress);
  return toGLB(room);
}
