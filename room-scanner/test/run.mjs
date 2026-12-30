// Runs a recording through the same code as the page, without a browser: node run.mjs <folder> <out.glb> [fast|high|max|sample]
import { openAsBlob, readdirSync, writeFileSync, mkdtempSync, readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { openRecording, pick, readGrayPNG } from "../web/scan.js";
import { buildRoom, QUALITY, toGLB } from "../web/engine.js";

const [folder, out, quality = "high"] = process.argv.slice(2), q = quality === "sample" ? { ...QUALITY.high, triangles: 45000, page: 2048, pages: 1, finest: 0.004 } : QUALITY[quality], tmp = mkdtempSync(join(tmpdir(), "room-"));
const files = readdirSync(folder, { recursive: true, withFileTypes: true }).filter(f => f.isFile())
  .map(f => join(f.parentPath, f.name)).map(p => ({ path: relative(join(folder, ".."), p), blob: () => openAsBlob(p) }));
const rec = await openRecording(files), use = pick(rec.frames, q.depths, q.photos), W = 1920, H = 1440;
const depths = await Promise.all(use.depths.map(async i => {
  const f = rec.frames[i], d = await readGrayPNG(await f.depth.blob()), c = await readGrayPNG(await f.conf.blob()), s = d.w / W;
  return { mm: d.data, conf: c.data, w: d.w, h: d.h, time: f.time, pose: f.pose, cam: [f.cam[0] * s, f.cam[1] * s, (f.cam[2] + .5) * s - .5, (f.cam[3] + .5) * s - .5] };
}));
const photos = use.photos.map(({ i, blur }) => ({ w: W, h: H, cam: rec.frames[i].cam, pose: rec.frames[i].pose, time: rec.frames[i].time, blur }));
const grab = (size, name) => execFileSync("ffmpeg", ["-loglevel", "error", "-i", join(folder, "rgb.mp4"), "-vf",
  `select='${use.photos.map(p => `eq(n,${rec.frames[p.i].index})`).join("+")}',scale=${size}:flags=area`, "-fps_mode", "passthrough", "-pix_fmt", "rgba", "-f", "image2", "-c:v", "rawvideo", join(tmp, name + "%d.raw")]);
grab("640:480", "s"); grab(`${W}:${H}`, "f");
const start = Date.now(); let stage = "", since = start;
const room = await buildRoom({ depths, photos }, q, {
  photo: (i, small) => ({ data: new Uint8Array(readFileSync(join(tmp, (small ? "s" : "f") + (i + 1) + ".raw"))), w: small ? 640 : W, h: small ? 480 : H }),
  jpeg: (px, w, h) => new Uint8Array(execFileSync("ffmpeg", ["-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", `${w}x${h}`, "-i", "-", "-q:v", "3", "-pix_fmt", "yuvj420p", "-f", "mjpeg", "-"], { input: px, maxBuffer: 1e9 })),
}, s => { if (s !== stage) { if (stage) console.log(`  ${((Date.now() - since) / 1000).toFixed(1)} s ${stage}`); stage = s; since = Date.now(); } });
console.log(`  ${((Date.now() - since) / 1000).toFixed(1)} s ${stage}\n  total ${((Date.now() - start) / 1000).toFixed(1)} s, ${depths.length} depth maps, ${photos.length} photos, axes turned: ${room.turned}, mismatch ${room.mismatch[0].toFixed(4)} to ${room.mismatch.at(-1).toFixed(4)}`);
writeFileSync(out, new Uint8Array(await toGLB(room).arrayBuffer()));
