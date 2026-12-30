// Shows a room: from outside, or walking inside. Measures between two points.
import * as THREE from "three";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";

const v3 = (...a) => new THREE.Vector3(...a);

export class Viewer {
  constructor(canvas, labels) {
    this.canvas = canvas; this.labels = labels;
    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: true, alpha: true });
    this.scene = new THREE.Scene();
    this.camera = new THREE.PerspectiveCamera(60, 1, 0.03, 200);
    this.orbit = new OrbitControls(this.camera, canvas);
    Object.assign(this.orbit, { enableDamping: true, dampingFactor: 0.08, autoRotateSpeed: 0.7 });
    this.marks = new THREE.Group(); this.scene.add(this.marks);
    this.room = null; this.mode = "outside"; this.measuring = false; this.points = []; this.lines = []; this.keys = new Set(); this.goal = null;
    this.yaw = this.pitch = 0; this.feet = true;
    new ResizeObserver(() => this.resize()).observe(canvas.parentElement);
    this.resize();
    this.#listen();
    let before = 0;
    this.renderer.setAnimationLoop(now => { if (!this.paused) this.#tick(Math.min(0.1, (now - before) / 1000)); before = now; });
  }

  resize() {
    const { clientWidth: w, clientHeight: h } = this.canvas.parentElement;
    if (!w || !h) return;
    this.renderer.setPixelRatio(Math.min(2, devicePixelRatio));
    this.renderer.setSize(w, h, false);
    this.camera.aspect = w / h;
    this.camera.updateProjectionMatrix();
  }

  /** Opens a .glb that this app made. */
  async open(blob) {
    const bytes = await blob.arrayBuffer(), head = new DataView(bytes);
    if (bytes.byteLength < 28 || head.getUint32(0, true) !== 0x46546c67) throw new Error("This isn't a .glb file.");
    const n = head.getUint32(12, true), json = JSON.parse(new TextDecoder().decode(new Uint8Array(bytes, 20, n))), start = 28 + n;
    if (json.asset?.generator !== "Room Scanner") throw new Error("I can only open .glb files that this app made.");
    const part = i => { const v = json.bufferViews[i]; return [start + v.byteOffset, v.byteLength]; };
    const floats = i => { const [at, len] = part(json.accessors[i].bufferView); return new Float32Array(bytes, at, len / 4); };
    const room = new THREE.Group();
    for (const p of json.meshes[0].primitives) {
      const g = new THREE.BufferGeometry();
      g.setAttribute("position", new THREE.BufferAttribute(floats(p.attributes.POSITION), 3));
      g.setAttribute("uv", new THREE.BufferAttribute(floats(p.attributes.TEXCOORD_0), 2));
      const [at, len] = part(json.accessors[p.indices].bufferView);
      g.setIndex(new THREE.BufferAttribute(new Uint32Array(bytes, at, len / 4), 1));
      const texture = new THREE.Texture(await createImageBitmap(new Blob([new Uint8Array(bytes, ...part(json.images[p.material].bufferView))], { type: "image/jpeg" })));
      Object.assign(texture, { flipY: false, colorSpace: THREE.SRGBColorSpace, anisotropy: this.renderer.capabilities.getMaxAnisotropy(), needsUpdate: true });
      room.add(new THREE.Mesh(g, new THREE.MeshBasicMaterial({ map: texture })));
    }
    if (this.room) {
      this.scene.remove(this.room);
      this.room.traverse(o => { o.geometry?.dispose(); o.material?.map?.image.close?.(); o.material?.map?.dispose(); o.material?.dispose(); });
    }
    this.room = room; this.scene.add(room);
    this.box = new THREE.Box3().setFromObject(room);
    this.size = json.extras?.size ?? this.box.getSize(v3()).toArray();
    this.clear();
    this.look(this.mode);
    return { size: this.size, triangles: json.meshes[0].primitives.reduce((s, p) => s + json.accessors[p.indices].count / 3, 0) };
  }

  look(mode) {
    this.mode = mode; this.goal = null;
    this.orbit.enabled = mode === "outside";
    if (!this.room) return;
    const c = this.box.getCenter(v3()), s = this.box.getSize(v3());
    if (mode === "outside") {
      const tall = this.camera.aspect < 1 ? 1.6 : 1;
      this.camera.fov = 45;
      this.camera.position.copy(c).add(v3(0.55, 0.85, 0.75).normalize().multiplyScalar(s.length() * 1.05 * tall));
      this.orbit.target.copy(c); this.orbit.target.y -= s.y * 0.12;       // leaves room for the text below
      this.orbit.minDistance = 0.3; this.orbit.maxDistance = s.length() * 5;
      this.orbit.update();
    } else {
      this.camera.fov = this.camera.aspect < 1 ? 85 : 70;
      this.camera.position.set(c.x, this.floor(c) + 1.6, c.z);
      this.yaw = s.x > s.z ? -Math.PI / 2 : 0; this.pitch = -0.12;
    }
    this.camera.updateProjectionMatrix();
  }
  /** Height of the floor under a point. */
  floor(p) {
    const hit = this.#cast(new THREE.Raycaster(v3(p.x, this.box.max.y - 0.3, p.z), v3(0, -1, 0)));
    return hit && hit.point.y < this.box.min.y + 0.4 ? hit.point.y : this.box.min.y + 0.03;
  }

  measure(on) { this.measuring = on; this.points = []; this.#draw(); }
  undo() { this.points.length ? this.points.pop() : this.lines.pop(); this.#draw(); }
  clear() { this.points = []; this.lines = []; this.#draw(); }
  text(metres) {
    if (!this.feet) return `${metres.toFixed(2)} m`;
    const inches = Math.round(metres / 0.0254);
    return `${Math.floor(inches / 12)}′ ${inches % 12}″`;
  }

  #cast(ray) { return this.room ? ray.intersectObject(this.room, true)[0] : null; }
  #at(e) {
    const r = this.canvas.getBoundingClientRect(), ray = new THREE.Raycaster();
    ray.setFromCamera(new THREE.Vector2((e.clientX - r.left) / r.width * 2 - 1, 1 - (e.clientY - r.top) / r.height * 2), this.camera);
    return this.#cast(ray);
  }
  #tap(e) {
    const hit = this.#at(e);
    if (!hit) return;
    if (this.measuring) {
      this.points.push(hit.point.clone());
      if (this.points.length === 2) { this.lines.push(this.points); this.points = []; }
      this.#draw();
    } else if (this.mode === "inside") {
      const from = this.camera.position, to = v3(hit.point.x - from.x, 0, hit.point.z - from.z), far = to.length();
      // Stop a little before walls and furniture.
      const up = hit.face.normal.y > 0.7 && hit.point.y < this.box.min.y + 0.4;
      this.goal = from.clone().add(to.normalize().multiplyScalar(Math.max(0, up ? far : far - 0.6)));
    }
  }
  #draw() {
    this.marks.children.forEach(o => { o.geometry.dispose(); o.material.dispose(); });
    this.marks.clear();
    this.labels.replaceChildren();
    const paint = { color: 0xffd33d, depthTest: false, transparent: true };
    const dot = p => { const m = new THREE.Mesh(new THREE.SphereGeometry(1, 16, 12), new THREE.MeshBasicMaterial(paint)); m.position.copy(p); m.renderOrder = 2; m.userData.dot = true; this.marks.add(m); };
    this.points.forEach(dot);
    this.tags = this.lines.map(([a, b]) => {
      dot(a); dot(b);
      const line = new THREE.Line(new THREE.BufferGeometry().setFromPoints([a, b]), new THREE.LineBasicMaterial(paint));
      line.renderOrder = 1; this.marks.add(line);
      const tag = document.createElement("span");
      tag.textContent = this.text(a.distanceTo(b));
      this.labels.append(tag);
      return { tag, at: a.clone().add(b).multiplyScalar(0.5) };
    });
    this.onmeasure?.();
  }
  redraw() { this.#draw(); }

  #listen() {
    const c = this.canvas;
    let down = null;
    c.addEventListener("pointerdown", e => { this.orbit.autoRotate = false; if (e.isPrimary) down = { x: e.clientX, y: e.clientY, px: e.clientX, py: e.clientY, moved: false }; c.setPointerCapture?.(e.pointerId); });
    c.addEventListener("pointermove", e => {
      if (!down || !e.isPrimary) return;
      if (Math.hypot(e.clientX - down.x, e.clientY - down.y) > 6) down.moved = true;
      if (this.mode === "inside" && down.moved) {
        const k = this.camera.fov / 180 * Math.PI / c.clientHeight;
        this.yaw += (e.clientX - down.px) * k; this.pitch = Math.max(-1.45, Math.min(1.45, this.pitch + (e.clientY - down.py) * k));
      }
      down.px = e.clientX; down.py = e.clientY;
    });
    c.addEventListener("pointerup", e => { if (down && !down.moved && e.isPrimary) this.#tap(e); if (e.isPrimary) down = null; });
    c.addEventListener("pointercancel", () => down = null);
    c.addEventListener("wheel", e => { if (this.mode === "inside") { e.preventDefault(); this.camera.fov = Math.max(25, Math.min(90, this.camera.fov + e.deltaY * 0.03)); this.camera.updateProjectionMatrix(); } }, { passive: false });
    const move = /^(Arrow(Up|Down|Left|Right)|Key[WASD])$/;
    addEventListener("keydown", e => {
      if (e.target.closest?.("input,select,textarea,button") && !/^Key/.test(e.code) || e.metaKey || e.ctrlKey) return;
      if (this.mode === "inside" && move.test(e.code)) { this.keys.add(e.code); this.goal = null; e.preventDefault(); }
    });
    addEventListener("keyup", e => this.keys.delete(e.code));
    addEventListener("blur", () => this.keys.clear());
  }
  #tick(dt) {
    if (this.mode === "outside") this.orbit.update();
    else {
      this.camera.rotation.set(this.pitch, this.yaw, 0, "YXZ");
      const k = this.keys, on = (...n) => n.some(x => k.has(x)) ? 1 : 0;
      const f = on("KeyW", "ArrowUp") - on("KeyS", "ArrowDown"), r = on("KeyD", "ArrowRight") - on("KeyA", "ArrowLeft"), p = this.camera.position;
      if (f || r) { p.x += (-Math.sin(this.yaw) * f + Math.cos(this.yaw) * r) * dt * 1.8; p.z += (-Math.cos(this.yaw) * f - Math.sin(this.yaw) * r) * dt * 1.8; }
      if (this.goal) { p.lerp(this.goal, 1 - Math.exp(-dt * 5)); if (p.distanceTo(this.goal) < 0.01) this.goal = null; }
    }
    this.camera.updateMatrixWorld();
    for (const m of this.marks.children) if (m.userData.dot) m.scale.setScalar(m.position.distanceTo(this.camera.position) * 0.006 * this.camera.fov / 45);
    this.renderer.render(this.scene, this.camera);
    const { clientWidth: w, clientHeight: h } = this.canvas;
    for (const { tag, at } of this.tags ?? []) {
      const p = at.clone().project(this.camera);
      tag.hidden = p.z > 1;
      tag.style.transform = `translate(${(p.x + 1) / 2 * w}px, ${(1 - p.y) / 2 * h}px) translate(-50%, -50%)`;
    }
  }
}
