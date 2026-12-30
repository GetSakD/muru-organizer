"""Makes a pretend Stray Scanner recording of a room whose true shape and colours are known, with the usual flaws:
LiDAR noise, tracking drift, changing exposure and video compression. Also grades a finished .glb against the truth.

  python3 pretend.py make <folder> [drift] [arkit]     python3 pretend.py grade <room.glb>
"""
import io, json, os, struct, subprocess, sys
from multiprocessing import Pool
import numpy as np
from PIL import Image

ROOM = ((-2.3, 0, -1.8), (2.3, 2.5, 1.8))
THINGS = [((-2.3, 0, -1.8), (-0.9, 0.5, 0.2)), ((1.6, 0, -1.2), (2.3, 0.74, 0.2)), ((1.95, 0.74, -0.9), (2.02, 1.1, -0.3)),
          ((-2.3, 0, 1.2), (-1.5, 1.9, 1.8)), ((0.2, 0, 1.4), (1.2, 0.9, 1.8))]    # bed, desk, screen, wardrobe, drawers
BALL, R = np.array([0.7, 1.08, 1.6]), 0.18
W, H, FX = 1920, 1440, 1590.0

def hit(o, d):
    """First surface along each ray: distance, normal, kind."""
    with np.errstate(all="ignore"):
        inv = 1 / np.where(np.abs(d) < 1e-9, 1e-9, d)
        best, normal, kind = np.full(len(d), np.inf), np.zeros_like(d), np.zeros(len(d), int)
        for i, (lo, hi) in enumerate([ROOM] + THINGS):
            a, b = (np.array(lo) - o) * inv, (np.array(hi) - o) * inv
            near, far = np.minimum(a, b), np.maximum(a, b)
            tn, tf = near.max(1), far.min(1)
            t, ax = (tf, far.argmin(1)) if i == 0 else (tn, near.argmax(1))
            ok = (tn <= tf) & (t > 0.01) & (t < best)
            n = np.zeros_like(d); n[np.arange(len(d)), ax] = -np.sign(d[np.arange(len(d)), ax])
            best, normal, kind = np.where(ok, t, best), np.where(ok[:, None], n, normal), np.where(ok, i, kind)
        oc = o - BALL
        dd, b = (d * d).sum(1), (d * oc).sum(1)
        q = b * b - dd * ((oc * oc).sum(-1) - R * R)
        t = (-b - np.sqrt(np.maximum(q, 0))) / dd
        ok = (q > 0) & (t > 0.01) & (t < best)
        n = o + d * t[:, None] - BALL; n /= np.linalg.norm(n, axis=1, keepdims=True)
        return np.where(ok, t, best), np.where(ok[:, None], n, normal), np.where(ok, 9, kind)

def rnd(x, y, k):
    v = np.sin(np.floor(x) * 127.1 + np.floor(y) * 311.7 + k * 74.7) * 43758.5453
    return v - np.floor(v)
def noise(x, y, k):
    fx, fy = x - np.floor(x), y - np.floor(y)
    return (rnd(x, y, k) * (1 - fx) + rnd(x + 1, y, k) * fx) * (1 - fy) + (rnd(x, y + 1, k) * (1 - fx) + rnd(x + 1, y + 1, k) * fx) * fy

def color(p, n, kind):
    ax = np.abs(n).argmax(1)
    u = np.where(ax == 0, p[:, 2], p[:, 0]); v = np.where(ax == 1, p[:, 2], p[:, 1])
    c = np.zeros_like(p)
    def put(m, base, k=1.0): c[m] = np.array(base) * (np.broadcast_to(k, m.shape)[m][:, None])
    room = kind == 0
    plank = (v + 5) / 0.14
    put(room & (n[:, 1] > .5), (150, 105, 65), (0.7 + 0.3 * rnd(plank, 0 * plank, 1) + 0.3 * noise(u * 6, v * 90, 2)) * np.where(plank % 1 < .04, .5, 1))
    put(room & (n[:, 1] < -.5), (225, 225, 225))
    wall = room & (ax != 1)
    put(wall, (205, 200, 188), 0.96 + 0.07 * noise(u * 25, v * 25, 4))
    m = wall & (n[:, 2] > .5) & (u > 0) & (u < 1.2) & (v > 1.1) & (v < 1.9)
    i, j = u / .03, v / .03
    c[m] = np.stack([255 * rnd(i / 4, j / 4, 7), 200 * rnd(i, j / 2, 8), 230 * rnd(i / 2, j, 9)], 1)[m]
    put(wall & (n[:, 0] < -.5) & (u > .6) & (u < 1.4) & (v < 2.05), (120, 80, 55), 0.8 + 0.3 * noise(u * 60, v * 5, 5))
    m = wall & (n[:, 0] > .5) & (u > -1) & (u < 0) & (v > 1.2) & (v < 1.8)
    c[m] = np.where(((np.floor(u / .05) + np.floor(v / .05)) % 2 == 0)[:, None], (30, 60, 120), (235, 225, 90))[m]
    put(kind == 1, (70, 100, 150), 0.7 + 0.5 * noise(u * 14, v * 14, 11) + 0.4 * (np.floor(u * 10) % 3 == 0))
    put(kind == 2, (190, 150, 105), 0.8 + 0.3 * noise(u * 70, v * 6, 12))
    put(kind == 3, (60, 64, 74), 0.5 + noise(u * 30, v * 30, 13))
    put(kind == 4, (225, 222, 215), np.where(np.abs(u + 1.9) < .006, .4, 1))
    put(kind == 5, (95, 70, 55), np.where((v / .3) % 1 < .05, .4, .9 + .2 * noise(u * 50, v * 8, 14)))
    put(kind == 9, (210, 70, 50), 0.7 + 0.5 * noise(p[:, 0] * 30, p[:, 1] * 30, 15))
    l = np.array([0, 2.3, 0]) - p; ln = np.linalg.norm(l, axis=1)
    return c * ((0.62 + 0.38 * np.maximum(0, (l * n).sum(1) / ln)) * (1 - 0.05 * ln))[:, None]

def rot(w):
    a = np.linalg.norm(w)
    if a < 1e-12: return np.eye(3)
    x, y, z = w / a; K = np.array([[0, -z, y], [z, 0, -x], [-y, x, 0]])
    return np.eye(3) + np.sin(a) * K + (1 - np.cos(a)) * K @ K
def quat(m):
    w = np.sqrt(max(0, 1 + np.trace(m))) / 2
    if w > 0.1: return [(m[2, 1] - m[1, 2]) / 4 / w, (m[0, 2] - m[2, 0]) / 4 / w, (m[1, 0] - m[0, 1]) / 4 / w, w]
    i = int(np.argmax(np.diag(m))); j, k = (i + 1) % 3, (i + 2) % 3
    s = np.sqrt(max(1e-12, 1 + m[i, i] - m[j, j] - m[k, k])) * 2; q = [0, 0, 0, (m[k, j] - m[j, k]) / s]
    q[i], q[j], q[k] = s / 4, (m[j, i] + m[i, j]) / s, (m[k, i] + m[i, k]) / s
    return q

def path(t):
    turn = t * 2 * np.pi * 3; lap = min(2, int(t * 3))
    blend = lambda a: np.interp(t * 3, [0, .9, 1.1, 1.9, 2.1, 3], [a[0], a[0], a[1], a[1], a[2], a[2]])
    pitch = blend([-.15, -.65, .45]) + .12 * np.sin(turn * 5)
    pos = np.array([.75 * np.cos(turn) + .1, 1.45 + .15 * np.sin(turn * 2), .55 * np.sin(turn)])
    yaw = turn + np.pi + .3 * np.sin(turn * 3)
    z = np.array([np.cos(yaw) * np.cos(pitch), np.sin(pitch), np.sin(yaw) * np.cos(pitch)])
    x = np.cross(z, [0, 1, 0]); x /= np.linalg.norm(x)
    return np.stack([x, np.cross(z, x), z], 1), pos, turn

def rays(w, h, f, r):
    x, y = np.meshgrid(np.arange(w), np.arange(h))
    return np.stack([(x.ravel() - (w - 1) / 2) / f, (y.ravel() - (h - 1) / 2) / f, np.ones(w * h)], 1) @ r.T

def frame(job):
    folder, i, n = job
    g = np.random.default_rng(i); r, o, turn = path(i / n)
    t, nn, _ = hit(o, rays(256, 192, FX * 256 / W, r)); d = rays(256, 192, FX * 256 / W, r)
    facing = np.abs((nn * d).sum(1)) / np.linalg.norm(d, axis=1)
    blob = np.array(Image.fromarray(g.normal(size=(24, 32)).astype("f4")).resize((256, 192), Image.BILINEAR)).ravel()   # LiDAR noise comes in blobs
    z = t + (blob * .006 + g.normal(size=len(t)) * .003) * np.maximum(1, t * .6)
    Image.fromarray((z * 1000).clip(0, 65535).astype("u2").reshape(192, 256)).save(f"{folder}/depth/{i:06}.png")
    Image.fromarray(np.where(facing < .25, 0, np.where(facing < .5, 1, 2)).astype("u1").reshape(192, 256)).save(f"{folder}/confidence/{i:06}.png")
    d = rays(W, H, FX, r).astype("f4"); t, nn, k = hit(o, d)
    gain = 1 + .22 * np.sin(turn * 1.7)                                                          # the camera's changing exposure
    c = color(o + d * t[:, None], nn, k) * gain + g.normal(size=(W * H, 1)) * 3
    return c.clip(0, 255).astype("u1").reshape(H, W, 3).tobytes()

def make(folder, drift=1.0, arkit=False, n=240, fps=4):
    os.makedirs(folder + "/depth", exist_ok=True); os.makedirs(folder + "/confidence", exist_ok=True)
    g = np.random.default_rng(1); rows = ["timestamp, frame, x, y, z, qx, qy, qz, qw"]
    for i in range(n):
        r, o, turn = path(i / n); s = drift * np.sqrt(i / n)
        dr = rot(np.array([.006 * np.sin(turn * .7), .012 * np.sin(turn * .31), .006 * np.sin(turn * .9)]) * s + g.normal(size=3) * .0008 * drift)
        dt = np.array([.03 * np.sin(turn * .37), .015 * np.sin(turn * .5), .03 * np.sin(turn * .23)]) * s + g.normal(size=3) * .002 * drift
        m = dr @ r @ (np.diag([1, -1, -1]) if arkit else np.eye(3))
        rows.append(", ".join([f"{1000 + i / fps:.6f}", f"{i:06}"] + [f"{v:.7f}" for v in [*(dr @ o + dt), *quat(m)]]))
    open(folder + "/odometry.csv", "w").write("\n".join(rows) + "\n")
    open(folder + "/camera_matrix.csv", "w").write(f"{FX}, 0.0, {(W - 1) / 2}\n0.0, {FX}, {(H - 1) / 2}\n0.0, 0.0, 1.0")
    ff = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(fps), "-i", "-",
                           "-c:v", "libvpx", "-b:v", "30M", "-crf", "6", "-g", "15", "-deadline", "realtime", "-cpu-used", "8", "-pix_fmt", "yuv420p", "-f", "webm", folder + "/rgb.mp4"], stdin=subprocess.PIPE)
    with Pool() as p:
        for px in p.imap(frame, [(folder, i, n) for i in range(n)], chunksize=2): ff.stdin.write(px)
    ff.stdin.close(); ff.wait()

def grade(path):
    b = open(path, "rb").read(); n = struct.unpack_from("<I", b, 12)[0]; j = json.loads(b[20:20 + n]); data = b[28 + n:]
    def view(i): v = j["bufferViews"][i]; return data[v["byteOffset"]:v["byteOffset"] + v["byteLength"]]
    def acc(i, t, w): return np.frombuffer(view(j["accessors"][i]["bufferView"]), t).reshape(-1, w)
    g = np.random.default_rng(3); off, got, want, area, count = [], [], [], 0, 0
    for p in j["meshes"][0]["primitives"]:
        pos, uv = acc(p["attributes"]["POSITION"], "f4", 3).astype("f8"), acc(p["attributes"]["TEXCOORD_0"], "f4", 2)
        tri = acc(p["indices"], "u4", 3); count += len(tri)
        img = np.asarray(Image.open(io.BytesIO(view(j["images"][p["material"]]["bufferView"]))).convert("RGB")).astype("f8")
        a, b1, c = pos[tri[:, 0]], pos[tri[:, 1]], pos[tri[:, 2]]; cr = np.cross(b1 - a, c - a); ar = np.linalg.norm(cr, axis=1) / 2; area += ar.sum()
        f = g.choice(len(tri), int(ar.sum() * 4000), p=ar / ar.sum()); u, v = g.random((2, len(f))); s = u + v > 1; u, v = np.where(s, 1 - u, u), np.where(s, 1 - v, v)
        q = a[f] + (b1 - a)[f] * u[:, None] + (c - a)[f] * v[:, None]; nn = cr[f] / (2 * ar[f][:, None])
        t = uv[tri[f, 0]] * (1 - u - v)[:, None] + uv[tri[f, 1]] * u[:, None] + uv[tri[f, 2]] * v[:, None]
        x, y = (t * img.shape[0]).astype(int).clip(0, img.shape[0] - 1).T
        def box(lo, hi):
            lo, hi = np.array(lo), np.array(hi); k = np.abs(q - (lo + hi) / 2) - (hi - lo) / 2
            return np.abs(np.linalg.norm(np.maximum(k, 0), axis=1) + np.minimum(k.max(1), 0))
        off.append(np.minimum.reduce([box(*z) for z in [ROOM] + THINGS] + [np.abs(np.linalg.norm(q - BALL, axis=1) - R)]))
        o = q + nn * .06; t, hn, k = hit(o, -nn); ok = t < .12
        got.append(img[y, x][ok]); want.append(color(o - nn * t[:, None], hn, k)[ok])
    off, got, want = np.concatenate(off), np.concatenate(got), np.concatenate(want)
    gain = (got * want).sum(0) / (got * got).sum(0); err = ((got * gain - want) ** 2).mean()
    size = j["extras"]["size"]
    r = dict(mean_mm=round(off.mean() * 1000, 1), p95_mm=round(np.quantile(off, .95) * 1000, 1), color_db=round(10 * np.log10(255 ** 2 / err), 1), area_m2=round(area, 1),
             size=[round(s, 2) for s in size], true_size=[4.6, 3.6, 2.5], triangles=count, megabytes=round(len(b) / 1e6, 1))
    print(json.dumps(r)); return r

if __name__ == "__main__":
    if sys.argv[1] == "make": make(sys.argv[2], float(sys.argv[3]) if len(sys.argv) > 3 else 1.0, "arkit" in sys.argv)
    else: grade(sys.argv[2])
