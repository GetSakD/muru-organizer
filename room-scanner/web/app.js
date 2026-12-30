import { openRecording, pick, readZip } from "./scan.js";
import { QUALITY } from "./engine.js";
import { Viewer } from "./viewer.js";

const $ = id => document.getElementById(id);
const view = new Viewer($("view"), $("labels"));
let current = null, busy = false, recording = null;

// ---------- Showing a room ----------
async function show(blob, name, note = "") {
  const { size } = await view.open(blob);
  current = { blob, name };
  $("name").textContent = name; $("note").textContent = note;
  sizes(size);
  $("save").disabled = false;
}
function sizes(size = view.size) {
  if (!size) return;
  ["long", "wide", "high"].forEach((id, i) => $(id).textContent = view.text(size[i]));
}
function mode(m) {
  view.look(m);
  for (const b of document.querySelectorAll("[data-mode]")) b.setAttribute("aria-pressed", b.dataset.mode === m);
  hint();
}
const touch = matchMedia("(pointer: coarse)").matches;
function hint() {
  $("hint").textContent = view.measuring ? (view.points.length ? "Tap the second point." : "Tap two points to measure between them.")
    : view.mode === "inside" ? (touch ? "Drag to look around. Tap the floor to walk there." : "Drag to look around. Click the floor or use the arrow keys to walk.")
    : (touch ? "Drag to turn the room. Pinch to zoom." : "Drag to turn the room. Scroll to zoom.");
}
document.querySelectorAll("[data-mode]").forEach(b => b.onclick = () => mode(b.dataset.mode));
$("measure").onclick = () => {
  view.measure(!view.measuring);
  $("measure").setAttribute("aria-pressed", view.measuring);
  $("undo").hidden = !view.measuring;
  hint();
};
view.onmeasure = hint;
$("undo").onclick = () => view.undo();
$("units").onclick = () => { view.feet = !view.feet; $("units").textContent = view.feet ? "Show metres" : "Show feet"; sizes(); view.redraw(); remember("feet", view.feet); };

// ---------- Saving ----------
const claudeDownloads = window.claude?.use?.("downloads") ?? Promise.resolve(null);
$("save").onclick = async () => {
  if (!current) return;
  const filename = current.name.replace(/[^\w -]+/g, "").trim().replace(/ +/g, "-") + ".glb";
  try {
    const downloads = await Promise.race([claudeDownloads, new Promise(r => setTimeout(r, 1500, null))]);
    if (downloads) await downloads.save({ filename, data: current.blob });
    else {
      const a = Object.assign(document.createElement("a"), { href: URL.createObjectURL(current.blob), download: filename });
      a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 60000);
    }
  } catch (e) { $("hint").textContent = `Not saved: ${e?.message ?? "the browser stopped it"}`; }
};
// The last room stays in this browser, so a reload doesn't lose it.
const store = write => new Promise((ok, no) => {
  const open = indexedDB.open("room-scanner", 1);
  open.onupgradeneeded = () => open.result.createObjectStore("rooms");
  open.onerror = no;
  open.onsuccess = () => {
    const s = open.result.transaction("rooms", write ? "readwrite" : "readonly").objectStore("rooms"), r = write ? s.put(write, "last") : s.get("last");
    r.onsuccess = () => ok(r.result); r.onerror = no;
  };
});
function remember(k, v) { try { localStorage.setItem("room-" + k, JSON.stringify(v)); } catch {} }
function recall(k) { try { return JSON.parse(localStorage.getItem("room-" + k)); } catch { return null; } }

// ---------- Opening a recording ----------
const openPanel = on => { $("panel").hidden = !on; $("new").setAttribute("aria-expanded", on); };
$("new").onclick = () => { if (!busy) openPanel($("panel").hidden); };
$("close").onclick = () => openPanel(false);
$("folder").onchange = e => take([...e.target.files].map(f => ({ path: f.webkitRelativePath || f.name, blob: async () => f })), e.target);
$("file").onchange = e => one(e.target.files[0], e.target);
if (!("webkitdirectory" in $("folder"))) $("folder").closest("label").hidden = true;

async function one(file, input) {
  if (!file) return;
  try {
    if (/\.glb$/i.test(file.name)) { await show(file, file.name.replace(/\.glb$/i, "")); openPanel(false); }
    else await take(await readZip(file));
  } catch (e) { fail(e); }
  if (input) input.value = "";
}
async function take(files, input) {
  try {
    if (!files.length) return;
    say("Checking the recording…");
    recording = await openRecording(files);
    const seconds = Math.round(recording.frames.at(-1).time - recording.frames[0].time);
    say(`Found a ${seconds}-second recording with ${recording.frames.length.toLocaleString()} LiDAR frames.`, "good");
    $("go").disabled = false;
    $("go").focus();
  } catch (e) { recording = null; $("go").disabled = true; fail(e); }
  if (input) input.value = "";
}
const say = (text, kind = "") => { $("status").textContent = text; $("status").className = kind; };
const fail = e => { console.error(e); say(e?.message ?? String(e), "bad"); };

addEventListener("dragover", e => { e.preventDefault(); if (!busy) { openPanel(true); document.body.classList.add("drop"); } });
addEventListener("dragleave", e => { if (!e.relatedTarget) document.body.classList.remove("drop"); });
addEventListener("drop", async e => {
  e.preventDefault(); document.body.classList.remove("drop");
  if (busy) return;
  const entries = [...e.dataTransfer.items].map(i => i.webkitGetAsEntry?.()).filter(Boolean), loose = [...e.dataTransfer.files];
  if (loose.length === 1 && /\.(zip|glb)$/i.test(loose[0].name)) return one(loose[0]);
  const files = [];
  const walk = async entry => {
    if (entry.isFile) return files.push({ path: entry.fullPath.slice(1), blob: () => new Promise((ok, no) => entry.file(ok, no)) });
    const reader = entry.createReader();
    for (;;) {
      const some = await new Promise((ok, no) => reader.readEntries(ok, no));
      if (!some.length) break;
      for (const s of some) await walk(s);
    }
  };
  try { for (const n of entries) await walk(n); await take(files); } catch (error) { fail(error); }
});

// ---------- Building ----------
/** Grabs the chosen moments from the video as pictures. */
async function grab(blob, rec, wanted, progress, stop) {
  const video = Object.assign(document.createElement("video"), { muted: true, playsInline: true, preload: "auto" });
  // Safari only loads frames of a video that is on the page.
  video.style.cssText = "position:fixed;width:2px;height:2px;opacity:.01;pointer-events:none;left:0;bottom:0";
  document.body.append(video);
  const wait = (name, ms = 20000) => new Promise((ok, no) => {
    const t = setTimeout(() => no(new Error("The video stopped responding. Reload the page and try again.")), ms);
    video.addEventListener(name, () => { clearTimeout(t); ok(); }, { once: true });
    video.addEventListener("error", () => { clearTimeout(t); no(new Error("This browser can't play the iPhone's video. Open this page in Safari or Chrome on your Mac.")); }, { once: true });
  });
  const url = URL.createObjectURL(blob.type ? blob : new Blob([blob], { type: "video/mp4" }));
  try {
    const ready = wait("loadeddata");
    video.src = url;
    video.load();
    await ready;
    const w = video.videoWidth, h = video.videoHeight, t0 = rec.frames[0].time, span = rec.frames.at(-1).time - t0;
    if (!w || h > w) throw new Error("The video in this recording is turned or empty, so its photos can't be used.");
    // The video keeps either the real times or a steady 60 frames a second. Its length tells which.
    const steady = Math.abs(video.duration - rec.rows / 60) < Math.abs(video.duration - span) && rec.rows > 0;
    const first = rec.frames[0].index, gap = video.duration / rec.rows;
    const place = f => Math.min(video.duration - 1e-3, steady ? (f.index + 0.5) * gap : f.time - t0 + first * gap + 0.5 * gap);
    const c = Object.assign(document.createElement("canvas"), { width: w, height: h }), g = c.getContext("2d"), out = [];
    for (let i = 0; i < wanted.length; i++) {
      if (stop()) throw new Error("Stopped.");
      const seeked = wait("seeked");
      video.currentTime = place(rec.frames[wanted[i].i]);
      await seeked;
      g.drawImage(video, 0, 0);
      const f = rec.frames[wanted[i].i];
      out.push({ blob: await new Promise(r => c.toBlob(r, "image/jpeg", 0.95)), cam: f.cam, pose: f.pose, time: f.time, blur: wanted[i].blur });
      progress(i / wanted.length);
    }
    return { w, h, photos: out };
  } finally { URL.revokeObjectURL(url); video.removeAttribute("src"); video.load(); video.remove(); }
}

const STAGES = { video: ["Taking photos from the video", 0, 0.25], depth: ["Reading the LiDAR", 0.25, 0.3], stitch: ["Stitching the LiDAR together", 0.3, 0.5],
  shape: ["Shaping the room", 0.5, 0.55], match: ["Lining up the photos", 0.55, 0.8], texture: ["Wrapping the photos on", 0.8, 1] };
function report(stage, share) {
  const [text, from, to] = STAGES[stage], all = Math.round((from + (to - from) * share) * 100);
  $("stage").textContent = text; $("bar").style.width = all + "%"; $("percent").textContent = all + "%";
  $("meter").setAttribute("aria-valuenow", all);
}
let worker = null, stopped = false;
function work(job) {
  return new Promise((ok, no) => {
    let started = false;
    const here = async () => { worker?.terminate(); worker = null; const { run } = await import("./build.js"); run(job, m => report(m.stage, m.share)).then(ok, no); };
    try { worker = new Worker("./worker.js", { type: "module" }); } catch { return void here(); }
    const late = setTimeout(() => { if (!started) here(); }, 8000);
    worker.onerror = e => { clearTimeout(late); if (started) no(new Error(/memory/i.test(e.message) ? "This device ran out of memory. Try the Fast setting." : e.message || "The builder stopped. Try the Fast setting.")); else here(); };
    worker.onmessage = ({ data: m }) => {
      if (m.ready) { if (started) return; started = true; clearTimeout(late); worker.postMessage(job); }
      else if (m.stage) report(m.stage, m.share);
      else { worker.terminate(); worker = null; m.error ? no(new Error(m.error)) : ok(m.done); }
    };
    work.cancel = () => { worker?.terminate(); worker = null; no(new Error("Stopped.")); };
  });
}
$("go").onclick = async () => {
  if (busy || !recording) return;
  busy = view.paused = true; stopped = false; work.cancel = null;
  const quality = $("quality").value, q = QUALITY[quality], rec = recording, began = performance.now();
  $("choose").hidden = true; $("working").hidden = false;
  report("video", 0);
  let awake = null;
  try { awake = await navigator.wakeLock?.request("screen"); } catch {}
  try {
    const use = pick(rec.frames, q.depths, q.photos);
    const { w, h, photos } = await grab(await rec.video.blob(), rec, use.photos, s => report("video", s), () => stopped);
    const frames = [];
    for (const i of use.depths) { const f = rec.frames[i]; frames.push({ depth: await f.depth.blob(), conf: f.conf && await f.conf.blob(), cam: f.cam, pose: f.pose, time: f.time }); }
    if (stopped) throw new Error("Stopped.");
    const blob = await work({ quality, width: w, height: h, frames, photos }), name = $("title").value.trim() || "My room";
    await show(blob, name, `Built from ${photos.length} photos in ${Math.round((performance.now() - began) / 1000)} seconds.`);
    try { await store({ blob, name }); } catch {}
    recording = null; $("go").disabled = true; say("");
    openPanel(false); mode("outside");
  } catch (e) { fail(e); }
  finally { awake?.release?.(); busy = view.paused = false; $("choose").hidden = false; $("working").hidden = true; }
};
$("stop").onclick = () => { stopped = true; work.cancel?.(); };

// ---------- Start ----------
if (recall("feet") === false) $("units").click();
hint();
if (!matchMedia("(prefers-reduced-motion: reduce)").matches) view.orbit.autoRotate = true;
let last = null;
try { last = await store(); } catch {}
if (last) await show(last.blob, last.name).catch(fail);
else {
  openPanel(innerWidth > 720);
  const { default: sample } = await import("./sample-room.js");
  if (!current) await show(new Blob([Uint8Array.from(atob(sample), c => c.charCodeAt(0))]), "Sample room", "A computer-made room, to try the controls.");
}
