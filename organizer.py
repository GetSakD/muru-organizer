#!/usr/bin/env python3
"""Muru Organizer: sorts and renames loose files on this Mac using a local Ollama model.

Commands:
  organizer.py run [--dry-run] [--limit N]   organize loose files now
  organizer.py chat                          type your own rules in plain words
  organizer.py tell "RULE"                   add one rule without opening the chat
  organizer.py rules [--forget N]            list your rules, or drop one
  organizer.py undo [--batch ID | --all]     put files back (default: last batch)
  organizer.py history                       list past batches
  organizer.py status                        show config, Ollama models, pending files
  organizer.py update                        check GitHub for a newer version now
  organizer.py version                       print the version

Safety rules (always on):
  * never deletes or overwrites anything; name clashes get " (2)", " (3)" ...
  * only touches loose files at the top level of the configured folders, never
    the inside of existing folders, apps, code projects or libraries
  * skips hidden files, files still downloading, and files changed in the last
    few minutes
  * every move is written to a journal so it can be undone
"""
import argparse
import base64
import concurrent.futures
import datetime as dt
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
import zipfile

VERSION = "1.1.0"  # raise this on every release: installed copies update when it goes up
UPDATE_URL = "https://raw.githubusercontent.com/GetSakD/muru-organizer/main/organizer.py"

HOME = os.path.expanduser("~")
APP_DIR = os.path.join(HOME, "Library", "Application Support", "Muru Organizer")
CONFIG_PATH = os.path.join(APP_DIR, "config.json")
JOURNAL_PATH = os.path.join(APP_DIR, "journal.jsonl")
LOG_PATH = os.path.join(APP_DIR, "organizer.log")
LOCK_PATH = os.path.join(APP_DIR, ".lock")
STATE_PATH = os.path.join(APP_DIR, "state.json")
RULES_PATH = os.path.join(APP_DIR, "rules.json")
KEEP_PATH = os.path.join(APP_DIR, "keep.json")
OCR_PATH = os.path.join(APP_DIR, "muru-ocr")

DEFAULT_CONFIG = {
    "destination": "~/Organized",
    "watch_folders": [
        "~/Downloads",
        "~/Desktop",
        "~/Documents",
        "~/Pictures",
        "~/Movies",
        "~",
    ],
    "ollama_url": "http://127.0.0.1:11434",
    "text_model": "auto",
    "vision_model": "auto",
    "min_age_seconds": 20,
    "max_files_per_run": 150,
    "parallel": 3,
    "auto_update": True,
    "update_every_days": 7,
    # optional: your classes, so school files land in one folder per course
    # e.g. {"CSS 142": "Java Programming", "MATH 126": "Calculus III"}
    "my_courses": {},
    # the one level of folders inside each type folder (classes are added to these)
    "branches": ["School", "Work", "Money", "Personal", "Projects"],
}

SKIP_EXT = {
    ".crdownload", ".part", ".download", ".partial", ".tmp", ".opdownload",
    ".icloud", ".lnk", ".ds_store", ".localized", ".swp", ".lock",
}
# project files: moving these would break whatever they belong to
SKIP_NAMES = {"package.json", "package-lock.json", "yarn.lock", "makefile", "dockerfile",
              "docker-compose.yml", "requirements.txt", "pubspec.yaml", "podfile", "gemfile",
              "cargo.toml", "go.mod", "pyproject.toml", "cmakelists.txt"}
# bundles / packages that look like files to users but are folders on disk
PACKAGE_EXT = {".app", ".photoslibrary", ".musiclibrary", ".band", ".logicx",
               ".fcpbundle", ".rtfd", ".imovielibrary",
               ".xcodeproj", ".xcworkspace", ".bundle", ".framework", ".plugin"}

TEXT_EXT = {".txt", ".md", ".csv", ".tsv", ".json", ".xml", ".html", ".htm", ".log",
            ".py", ".java", ".js", ".ts", ".c", ".cpp", ".h", ".swift", ".dart",
            ".kt", ".rb", ".go", ".rs", ".sh", ".sql", ".yml", ".yaml", ".tex", ".ini"}
TEXTUTIL_EXT = {".doc", ".docx", ".rtf", ".odt", ".webarchive"}
IMAGE_EXT = {".png", ".jpg", ".jpeg", ".heic", ".heif", ".gif", ".webp", ".tiff", ".tif", ".bmp"}
VIDEO_EXT = {".mov", ".mp4", ".m4v", ".avi", ".mkv", ".webm"}
AUDIO_EXT = {".mp3", ".m4a", ".wav", ".aac", ".flac", ".aiff", ".ogg"}
CODE_EXT = {".py", ".java", ".js", ".ts", ".c", ".cpp", ".h", ".swift", ".dart",
            ".kt", ".rb", ".go", ".rs", ".sh", ".sql", ".ipynb"}
INSTALLER_EXT = {".dmg", ".pkg", ".mpkg", ".exe", ".msi", ".apk", ".ipa"}
ARCHIVE_EXT = {".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".bz2", ".xz"}
BLENDER_EXT = {".blend", ".blend1", ".fbx", ".obj", ".stl", ".glb", ".gltf", ".usdz", ".3mf", ".dwg", ".f3d"}
DOCUMENT_EXT = {".doc", ".docx", ".rtf", ".odt", ".pages", ".txt", ".md", ".tex", ".epub",
                ".xls", ".xlsx", ".csv", ".tsv", ".numbers", ".ppt", ".pptx", ".key"}
# the file type already says where these go, and there is no text inside to read
NO_AI_EXT = AUDIO_EXT | INSTALLER_EXT | ARCHIVE_EXT | BLENDER_EXT
DESIGN_EXT = {".psd", ".ai", ".svg", ".fig", ".sketch", ".xd", ".indd", ".eps", ".afdesign"}

# The top folders. The file type alone picks one; anything else goes to OTHER_TYPE.
TYPES = [
    ("Photos", IMAGE_EXT),
    ("Videos", VIDEO_EXT),
    ("Music", AUDIO_EXT),
    ("PDFs", {".pdf"}),
    ("Documents", DOCUMENT_EXT),
    ("Design", DESIGN_EXT | BLENDER_EXT),
    ("Code", CODE_EXT | {".html", ".css", ".json", ".xml", ".yml", ".yaml"}),
    ("Apps", INSTALLER_EXT),
    ("Zips", ARCHIVE_EXT),
]
OTHER_TYPE = "Files"


# ----------------------------------------------------------------- helpers
def log(msg):
    os.makedirs(APP_DIR, exist_ok=True)
    line = f"{dt.datetime.now():%Y-%m-%d %H:%M:%S}  {msg}"
    print(line)
    with open(LOG_PATH, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def load_config():
    os.makedirs(APP_DIR, exist_ok=True)
    cfg = dict(DEFAULT_CONFIG)
    if os.path.exists(CONFIG_PATH):
        with open(CONFIG_PATH, encoding="utf-8") as f:
            saved = json.load(f)
        if saved.get("min_age_seconds") == 180:  # the old default, before 1.1
            saved.pop("min_age_seconds")
        cfg.update(saved)
    else:
        with open(CONFIG_PATH, "w", encoding="utf-8") as f:
            json.dump(DEFAULT_CONFIG, f, indent=2)
    cfg["destination"] = os.path.expanduser(cfg["destination"])
    cfg["watch_folders"] = [os.path.expanduser(p) for p in cfg["watch_folders"]]
    return cfg


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def write_json(path, data):
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(path + ".new", path)


def ext_of(path):
    return os.path.splitext(path)[1].lower()


def is_hidden(name):
    return name.startswith(".") or name.startswith("~$") or name.lower() in {"icon\r", "desktop.ini"}


def mdls(path, attr):
    """Read one Spotlight attribute (macOS only). Returns a string or list or None."""
    try:
        out = subprocess.run(["mdls", "-raw", "-name", attr, path],
                             capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        return None
    if not out or out == "(null)":
        return None
    if out.startswith("("):
        items = [s.strip().strip('",') for s in out.strip("()").splitlines()]
        return [i for i in items if i]
    return out.strip('"')


def file_date(path):
    st = os.stat(path)
    ts = getattr(st, "st_birthtime", None) or st.st_mtime
    return dt.date.fromtimestamp(ts)


# ----------------------------------------------------------------- scanning
def candidates(cfg, too_new=None):
    """Yield loose top-level files that are safe to organize.

    Files that changed seconds ago are skipped, and added to too_new if given.
    """
    keep = read_json(KEEP_PATH)
    dest = os.path.realpath(cfg["destination"])
    now = time.time()
    seen = set()
    for folder in cfg["watch_folders"]:
        if not os.path.isdir(folder):
            continue
        try:
            entries = list(os.scandir(folder))
        except PermissionError:
            log(f"no permission to read {folder} (give Muru Organizer Full Disk Access)")
            continue
        for e in entries:
            if is_hidden(e.name):
                continue
            p = e.path
            rp = os.path.realpath(p)
            if rp in seen or rp.startswith(dest + os.sep) or rp == dest:
                continue
            seen.add(rp)
            if e.is_symlink() or not e.is_file(follow_symlinks=False):
                continue  # folders, packages, aliases-as-links: left alone
            ext = ext_of(e.name)
            if ext in SKIP_EXT or ext in PACKAGE_EXT or e.name.lower() in SKIP_NAMES:
                continue
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            if st.st_size == 0:
                continue
            if keep.get(p) == st.st_size:
                continue  # the user undid this one, so leave it where it is
            if now - max(st.st_mtime, st.st_ctime) < cfg["min_age_seconds"]:
                if too_new is not None:
                    too_new.append(p)
                continue  # still being written / downloaded
            # skip Finder alias files
            if ext == "" and mdls(p, "kMDItemKind") in ("Alias",):
                continue
            yield p


# ----------------------------------------------------------------- reading content
def read_text(path, limit=1800):
    ext = ext_of(path)
    try:
        if ext in TEXT_EXT:
            with open(path, "rb") as f:
                return f.read(limit * 2).decode("utf-8", "ignore")[:limit]
        if ext in TEXTUTIL_EXT:
            out = subprocess.run(["textutil", "-convert", "txt", "-stdout", path],
                                 capture_output=True, text=True, timeout=30).stdout
            return out[:limit]
        if ext == ".pdf":
            return read_pdf(path, limit)
        if ext == ".pptx":
            return read_ooxml(path, r"ppt/slides/slide\d+\.xml", limit)
        if ext == ".xlsx":
            return read_ooxml(path, r"xl/sharedStrings\.xml", limit)
        if ext == ".ipynb":
            with open(path, encoding="utf-8", errors="ignore") as f:
                nb = json.load(f)
            return "\n".join("".join(c.get("source", [])) for c in nb.get("cells", []))[:limit]
    except Exception as ex:
        log(f"could not read {os.path.basename(path)}: {ex}")
    return ""


def read_pdf(path, limit):
    try:
        from pypdf import PdfReader  # installed into the app's venv
        r = PdfReader(path)
        text = ""
        for page in r.pages[:2]:
            text += (page.extract_text() or "") + "\n"
            if len(text) > limit:
                break
        if text.strip():
            return text[:limit]
    except Exception:
        pass
    title = mdls(path, "kMDItemTitle") or ""
    return f"PDF title: {title}" if title else ""


def read_ooxml(path, pattern, limit):
    rx = re.compile(pattern)
    parts = []
    with zipfile.ZipFile(path) as z:
        for name in sorted(z.namelist()):
            if rx.fullmatch(name):
                xml = z.read(name).decode("utf-8", "ignore")
                found = re.findall(r"<a:t>([^<]*)</a:t>|<t[^>]*>([^<]*)</t>", xml)
                parts.append(" ".join(a or b for a, b in found))
            if sum(map(len, parts)) > limit:
                break
    return "\n".join(parts)[:limit]


def ocr_text(path, limit=1800):
    """Read the words in an image with Apple's built-in text recognition."""
    if not os.path.exists(OCR_PATH):
        return ""
    try:
        out = subprocess.run([OCR_PATH, path], capture_output=True, text=True, timeout=30).stdout
        return out.strip()[:limit]
    except Exception:
        return ""


def image_b64(path):
    """Shrink an image (or a video's first frame) to a small JPEG for the vision model."""
    tmpdir = tempfile.mkdtemp(prefix="muruorg")
    out = os.path.join(tmpdir, "thumb.jpg")
    try:
        if ext_of(path) in VIDEO_EXT:
            subprocess.run(["qlmanage", "-t", "-s", "768", "-o", tmpdir, path],
                           capture_output=True, timeout=30)
            pngs = [f for f in os.listdir(tmpdir) if f.endswith(".png")]
            if not pngs:
                return None
            src = os.path.join(tmpdir, pngs[0])
        else:
            src = path
        subprocess.run(["sips", "-s", "format", "jpeg", "-Z", "768", src, "--out", out],
                       capture_output=True, timeout=30)
        if not os.path.exists(out):
            return None
        with open(out, "rb") as f:
            return base64.b64encode(f.read()).decode()
    except Exception:
        return None
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


# ----------------------------------------------------------------- ollama
def ollama_models(cfg):
    """Installed models as {name: size in bytes}. Empty if Ollama isn't running."""
    try:
        with urllib.request.urlopen(cfg["ollama_url"] + "/api/tags", timeout=5) as r:
            return {m["name"]: m.get("size", 0) for m in json.load(r).get("models", [])}
    except Exception:
        return {}


def wake_ollama(cfg):
    """Open Ollama in the background if it isn't running. Returns its models."""
    models = ollama_models(cfg)
    if models:
        return models
    subprocess.run(["open", "-g", "-a", "Ollama"], capture_output=True)
    for _ in range(15):
        time.sleep(2)
        models = ollama_models(cfg)
        if models:
            break
    return models


VISION_HINTS = ("llava", "vision", "-vl", "vl:", "gemma3", "moondream", "minicpm-v", "bakllava", "qwen2.5vl", "llama4", "mistral-small3")
TEXT_PREF = ("qwen2.5:", "gemma3:", "llama3.2:", "qwen3:", "llama3.1:", "mistral", "phi4", "phi3", "llama3")
SMALL_MODEL = (1.2e9, 4e9)  # about 2B to 4B parameters: quick, and enough for naming files


def pick_models(cfg, models):
    text = cfg["text_model"]
    vision = cfg["vision_model"]
    usable = [m for m in models if "embed" not in m.lower()]
    if vision == "auto":
        eyes = [m for m in usable if any(h in m.lower() for h in VISION_HINTS)]
        vision = min(eyes, key=lambda m: models[m]) if eyes else None
    if text == "auto":
        known = [m for pref in TEXT_PREF for m in usable if m.lower().startswith(pref)]
        small = [m for m in known if SMALL_MODEL[0] <= models[m] <= SMALL_MODEL[1]]
        if small:
            text = small[0]
        elif known:
            text = min(known, key=lambda m: (models[m] < SMALL_MODEL[0], models[m]))
        else:
            text = vision or (usable[0] if usable else None)
    return text, vision


def ask_ollama(cfg, model, prompt, schema, image=None):
    body = {"model": model, "prompt": prompt, "stream": False, "format": schema,
            "keep_alive": "10m", "think": False,
            "options": {"temperature": 0.1, "num_predict": 120, "num_ctx": 4096}}
    if image:
        body["images"] = [image]
    req = urllib.request.Request(cfg["ollama_url"] + "/api/generate",
                                 data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            resp = json.load(r).get("response", "")
    except urllib.error.HTTPError as e:
        if "think" in body and e.code == 400:  # older Ollama without "think"
            body.pop("think")
            req.data = json.dumps(body).encode()
            with urllib.request.urlopen(req, timeout=180) as r:
                resp = json.load(r).get("response", "")
        else:
            raise
    m = re.search(r"\{.*\}", resp, re.S)
    return json.loads(m.group(0)) if m else {}


# ----------------------------------------------------------------- deciding
def type_folder(path):
    ext = ext_of(path)
    name = os.path.basename(path).lower()
    if ext in IMAGE_EXT | VIDEO_EXT and name.startswith(("screenshot", "screen shot", "screen recording", "cleanshot")):
        return "Screenshots"
    return next((folder for folder, exts in TYPES if ext in exts), OTHER_TYPE)


def load_rules():
    return read_json(RULES_PATH).get("rules", [])


def save_rules(rules):
    os.makedirs(APP_DIR, exist_ok=True)
    write_json(RULES_PATH, {"rules": rules})


def named_in(folder, rules):
    """True if the user's own rules mention this folder, so the AI can't invent one."""
    words = lambda text: " " + " ".join(re.findall(r"\w+", text.lower())) + " "
    return bool(folder) and any(words(folder) in words(rule) for rule in rules)


def clean_title(title, max_len=90):
    title = re.sub(r"[\\/:*?\"<>|\x00-\x1f]", " ", str(title or ""))
    title = re.sub(r"\s+", " ", title).strip(" .-_")
    # drop dates the model may have put in; we add our own at the end
    title = re.sub(r"\b(19|20)\d\d[-_. ]\d\d?[-_. ]\d\d?\b", "", title)
    title = re.sub(r"\s+", " ", title).strip(" .-_")
    if len(title) > max_len:
        title = title[:max_len].rsplit(" ", 1)[0]
    return title


def clean_folder(name):
    name = clean_title(name, 60)
    return name or None


def decide(cfg, path, text_model, vision_model):
    """Return (type folder, branch or None, title, date), or None to leave the file alone."""
    name = os.path.basename(path)
    ext = ext_of(path)
    folder = type_folder(path)
    date = file_date(path)
    plain_title = clean_title(os.path.splitext(name)[0]) or "Untitled"
    rules = load_rules()
    if ext in NO_AI_EXT and not rules:
        return folder, None, plain_title, date
    where_from = mdls(path, "kMDItemWhereFroms") or []
    if isinstance(where_from, str):
        where_from = [where_from]
    content_date = mdls(path, "kMDItemContentCreationDate")
    if content_date and re.match(r"\d{4}-\d\d-\d\d", content_date) and ext in IMAGE_EXT | VIDEO_EXT:
        try:
            date = dt.date.fromisoformat(content_date[:10])
        except ValueError:
            pass

    model = text_model
    image = None
    content = ""
    if ext in IMAGE_EXT or ext in VIDEO_EXT:
        if ext in IMAGE_EXT:
            content = ocr_text(path)
        if len(content) < 40:  # hardly any words in it, so it has to be looked at
            image = image_b64(path) if vision_model else None
            # with rules of your own, the name alone can be enough to follow one
            model = vision_model if image else (text_model if rules else None)
    else:
        content = read_text(path)

    if not model:
        # photos and videos nobody can look into are grouped by year
        year = str(date.year) if ext in IMAGE_EXT | VIDEO_EXT else None
        return folder, year, plain_title, date

    if content:
        about = ("Words in the image:\n" if ext in IMAGE_EXT else "File contents (start):\n") + content
    elif image:
        about = "An image of the file is attached."
    else:
        about = "Contents not readable; go by the name and type."
    courses = {f"{code} {title}".strip(): code for code, title in cfg["my_courses"].items()}
    branches = cfg["branches"] + list(courses) + ["None"]
    fields = {"branch": {"type": "string"} if rules else {"type": "string", "enum": branches},
              "title": {"type": "string"}}
    own_rules = ""
    if rules:
        fields = {"leave_alone": {"type": "boolean"}, "folder": {"type": "string"}, **fields}
        own_rules = f"""
The person's own rules. They win over everything above, but only for files they are about:
{chr(10).join('- ' + r for r in rules)}
- "leave_alone" is true only if one of these rules says to skip, ignore or not touch this file.
- "folder" is the main folder one of these rules asks for, or "" if none of them names a folder for this file.
"""
    # The rules come first and rarely change, so Ollama can reuse them from file to file.
    prompt = f"""You organize files on a person's Mac. Pick a branch and write a short, clear file name.

- "branch" is one of: {', '.join(branches)}.
  School = classes, homework, study guides. Work = jobs, resumes, offers. Money = banks, bills, receipts, taxes. Personal = health, home, travel, family, recipes. Projects = things the person is building.
  If a class is listed and the file is from it, use that class. Use "None" if nothing clearly fits.
- "title" is a clear name in Title Case, topic first, 2 to 6 words, with no date, file extension or underscores. Examples: "CSS 142 Midterm 2 Study Guide", "Chase Bank Statement", "Laplace Transform Worksheet Key".
- Keep real information from the old name (assignment numbers, versions, people's names). Drop junk like "IMG_4821", "download (3)", "Untitled" and random ids.
- If you are not sure what it is, keep the title close to the old name.
{own_rules}
Current file name: {name}
File type: {ext or 'unknown'} (goes in {folder})
Downloaded from: {', '.join(where_from[:2])[:300] or 'unknown'}
Date: {date.isoformat()}
{about}

Answer only with JSON with these keys: {', '.join(fields)}."""
    schema = {"type": "object", "required": list(fields), "properties": fields}
    try:
        ans = ask_ollama(cfg, model, prompt, schema, image)
    except Exception as ex:
        log(f"left {name} alone, Ollama failed on it: {ex}")
        return None

    if rules and ans.get("leave_alone") is True:
        log(f"left {name} alone because of your rules")
        return None
    asked = clean_folder(ans.get("folder") or "")
    if asked and asked.lower() != folder.lower() and named_in(asked, rules):
        folder = asked
    branch = clean_folder(ans.get("branch") or "")
    known = {b.lower(): b for b in branches if b != "None"}
    if branch and branch.lower() in known:
        branch = known[branch.lower()]
    elif not named_in(branch, rules):
        branch = None
    if branch and branch.lower() == folder.lower():
        branch = None
    return folder, branch, clean_title(ans.get("title") or "") or plain_title, date


def unique_path(folder, base, ext, taken=()):
    candidate = os.path.join(folder, base + ext)
    n = 2
    while os.path.exists(candidate) or candidate in taken:
        candidate = os.path.join(folder, f"{base} ({n}){ext}")
        n += 1
    return candidate


# ----------------------------------------------------------------- run / undo
def run(dry_run=False, limit=None, auto=False):
    cfg = load_config()
    lock = open(LOCK_PATH, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("another run is already going; skipping")
        return []
    if not auto:
        return organize(cfg, list(candidates(cfg)), dry_run, limit)

    # Automatic mode starts the moment a file lands, so wait for new files to finish.
    results = []
    for _ in range(6):
        too_new = []
        files = list(candidates(cfg, too_new))
        if files:
            results += organize(cfg, files, auto=True)
        if not too_new:
            break
        time.sleep(cfg["min_age_seconds"] + 1)
    if cfg["auto_update"]:
        update(cfg)
    return results


def organize(cfg, files, dry_run=False, limit=None, auto=False):
    files = files[: (limit or cfg["max_files_per_run"])]
    if not files:
        log("nothing to organize")
        return []
    started = time.time()
    models = wake_ollama(cfg)
    text_model, vision_model = pick_models(cfg, models)
    if not models:
        if auto:
            log("Ollama is not running; will try again later")
            return []
        log("Ollama is not running; using file type rules only (names stay close to the originals)")
    batch = dt.datetime.now().strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:4]
    log(f"{'PREVIEW' if dry_run else 'RUN'} {batch}: {len(files)} files, text model={text_model}, vision model={vision_model}")
    results = []
    taken = set()

    def decide_safely(src):
        try:
            return decide(cfg, src, text_model, vision_model)
        except Exception as ex:
            log(f"left {os.path.basename(src)} alone: {ex}")
            return None

    # Reading and naming happen side by side; the moves happen one at a time, in order.
    with concurrent.futures.ThreadPoolExecutor(max(1, int(cfg["parallel"]))) as pool:
        for src, decision in zip(files, pool.map(decide_safely, files)):
            if not decision or not os.path.exists(src):
                continue
            kind, branch, title, date = decision
            folder = os.path.join(cfg["destination"], kind, *([branch] if branch else []))
            ext = os.path.splitext(src)[1]
            ext = ext.lower() if ext.lower() in IMAGE_EXT | VIDEO_EXT | {".pdf", ".docx", ".txt"} else ext
            dst = unique_path(folder, f"{title} {date.isoformat()}", ext, taken)
            taken.add(dst)
            if not dry_run:
                try:
                    os.makedirs(folder, exist_ok=True)
                    # written first, so a crash can never leave a move that undo doesn't know about
                    with open(JOURNAL_PATH, "a", encoding="utf-8") as j:
                        j.write(json.dumps({"batch": batch, "time": time.time(), "from": src, "to": dst}) + "\n")
                    shutil.move(src, dst)
                except OSError as ex:
                    log(f"could not move {os.path.basename(src)}: {ex}")
                    continue
            log(f"  {src.replace(HOME, '~')}  ->  {dst.replace(HOME, '~')}")
            results.append({"from": src, "to": dst})
    took = time.time() - started
    log(f"{len(results)} files in {took:.1f}s ({took / len(files):.1f}s each)")
    if results and not dry_run:
        notify(f"Organized {len(results)} file{'s' if len(results) != 1 else ''}")
    return results


# ----------------------------------------------------------------- updates
def version_tuple(v):
    return tuple(int(n) for n in v.split("."))


def update(cfg, force=False):
    """Install a newer organizer.py from GitHub, at most once every update_every_days.

    Only this script is replaced. The .app around it stays the same, so macOS
    keeps its Full Disk Access.
    """
    state = read_json(STATE_PATH)
    now = time.time()
    if not force:
        if now - state.get("last_check", 0) < cfg["update_every_days"] * 86400:
            return False
        if now - state.get("last_try", 0) < 6 * 3600:
            return False  # offline or GitHub was down; don't ask on every run
    state["last_try"] = now
    write_json(STATE_PATH, state)
    me = os.path.join(APP_DIR, "organizer.py")
    new = os.path.join(APP_DIR, "organizer.new.py")
    try:
        # curl uses the Mac's own certificates; some Python installs have none
        code = subprocess.run(["curl", "-fsSL", "--max-time", "30", UPDATE_URL],
                              capture_output=True, check=True, timeout=40).stdout.decode("utf-8")
        latest = re.search(r'^VERSION = "(\d+\.\d+\.\d+)"', code, re.M).group(1)
        if version_tuple(latest) > version_tuple(VERSION):
            with open(new, "w", encoding="utf-8") as f:
                f.write(code)
            # the new version has to start and know its own version before it replaces this one
            out = subprocess.run([sys.executable, new, "version"], capture_output=True, text=True,
                                 check=True, timeout=30).stdout.strip()
            if out != latest:
                raise ValueError("the download did not start correctly")
            if os.path.exists(me):
                shutil.copy2(me, os.path.join(APP_DIR, "organizer.previous.py"))
            os.replace(new, me)
            log(f"updated from {VERSION} to {latest}")
            notify(f"Updated to version {latest}")
        elif force:
            log(f"already on the newest version ({VERSION})")
    except Exception as ex:
        log(f"update check failed, staying on {VERSION}: {ex}")
        return False
    finally:
        if os.path.exists(new):
            os.remove(new)
    state["last_check"] = now
    write_json(STATE_PATH, state)
    return True


def read_journal():
    if not os.path.exists(JOURNAL_PATH):
        return []
    with open(JOURNAL_PATH, encoding="utf-8") as f:
        return [json.loads(l) for l in f if l.strip()]


def undo(batch=None, everything=False):
    entries = read_journal()
    undone_path = JOURNAL_PATH + ".undone"
    done = set()
    if os.path.exists(undone_path):
        with open(undone_path) as f:
            done = {l.strip() for l in f}
    entries = [e for e in entries if e["to"] + "|" + e["batch"] not in done]
    if not entries:
        log("nothing to undo")
        return 0
    if not everything:
        batch = batch or entries[-1]["batch"]
        entries = [e for e in entries if e["batch"] == batch]
    n = 0
    keep = read_json(KEEP_PATH)
    for e in reversed(entries):
        if os.path.exists(e["to"]) and not os.path.exists(e["from"]):
            os.makedirs(os.path.dirname(e["from"]), exist_ok=True)
            shutil.move(e["to"], e["from"])
            keep[e["from"]] = os.path.getsize(e["from"])  # so it isn't organized again
            n += 1
            log(f"  undo: {e['to'].replace(HOME, '~')} -> {e['from'].replace(HOME, '~')}")
        else:
            log(f"  can't undo {e['to'].replace(HOME, '~')} (moved again or original name taken)")
        with open(undone_path, "a") as f:
            f.write(e["to"] + "|" + e["batch"] + "\n")
    write_json(KEEP_PATH, keep)
    log(f"put back {n} files")
    return n


def history():
    by = {}
    for e in read_journal():
        by.setdefault(e["batch"], []).append(e)
    for b, es in by.items():
        print(f"{b}  {len(es)} files   e.g. {os.path.basename(es[0]['to'])}")


def status():
    cfg = load_config()
    models = ollama_models(cfg)
    t, v = pick_models(cfg, models)
    print(f"Version: {VERSION}")
    print(f"Config: {CONFIG_PATH}")
    print(f"Destination: {cfg['destination']}")
    print(f"Ollama models: {', '.join(models) or 'Ollama not running'}")
    print(f"Using text model: {t}   vision model: {v}")
    pending = list(candidates(cfg))
    print(f"Files waiting to be organized: {len(pending)}")
    for p in pending[:30]:
        print("  " + p.replace(HOME, "~"))


def tell(rule):
    rule = re.sub(r"\s+", " ", rule).strip()[:300]
    if not rule:
        return
    rules = load_rules()
    if rule not in rules:
        rules.append(rule)
        save_rules(rules)
    print(f"Got it. Rule {rules.index(rule) + 1}: {rule}")


def show_rules():
    rules = load_rules()
    for n, rule in enumerate(rules, 1):
        print(f"  {n}. {rule}")
    if not rules:
        print("  No rules yet.")


def forget(n):
    rules = load_rules()
    if not 1 <= n <= len(rules):
        print(f"There is no rule {n}.")
        return
    print(f"Forgot: {rules.pop(n - 1)}")
    save_rules(rules)


CHAT_HELP = """Type a rule in plain words and press Return. For example:
  put receipts in a folder called Taxes
  leave zip files alone
  start the name of every resume with my last name

Or one of these:
  preview     show what would happen, move nothing
  organize    do it now
  undo        put the last batch back
  rules       list your rules
  forget 2    drop rule 2
  quit"""


def chat():
    print(f"Muru Organizer {VERSION}\n\n{CHAT_HELP}\n")
    while True:
        try:
            line = input("organizer> ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return
        word = line.lower()
        drop = re.fullmatch(r"forget (\d+)", word)
        if word in ("quit", "exit", "q"):
            return
        elif word == "preview":
            run(dry_run=True)
        elif word == "organize":
            run()
        elif word == "undo":
            undo()
        elif word == "rules":
            show_rules()
        elif word == "help":
            print(CHAT_HELP)
        elif drop:
            forget(int(drop.group(1)))
        elif len(line.split()) == 1:
            print("Rules need a few words. Type help to see what you can do.")
        elif line:
            tell(line)
            print("Type preview to see what it changes.")


def notify(msg):
    try:
        subprocess.run(["osascript", "-e", f'display notification "{msg}" with title "Muru Organizer"'],
                       capture_output=True, timeout=5)
    except Exception:
        pass


def main():
    ap = argparse.ArgumentParser(description="Muru Organizer")
    sub = ap.add_subparsers(dest="cmd")
    r = sub.add_parser("run")
    r.add_argument("--dry-run", action="store_true")
    r.add_argument("--limit", type=int)
    r.add_argument("--auto", action="store_true", help="used by automatic mode")
    u = sub.add_parser("undo")
    u.add_argument("--batch")
    u.add_argument("--all", action="store_true")
    sub.add_parser("chat")
    t = sub.add_parser("tell")
    t.add_argument("rule", nargs="+")
    ru = sub.add_parser("rules")
    ru.add_argument("--forget", type=int, metavar="N")
    sub.add_parser("history")
    sub.add_parser("status")
    sub.add_parser("update")
    sub.add_parser("version")
    a = ap.parse_args()
    if a.cmd in (None, "run"):
        run(getattr(a, "dry_run", False), getattr(a, "limit", None), getattr(a, "auto", False))
    elif a.cmd == "undo":
        undo(a.batch, a.all)
    elif a.cmd == "chat":
        chat()
    elif a.cmd == "tell":
        tell(" ".join(a.rule))
    elif a.cmd == "rules":
        if a.forget is not None:
            forget(a.forget)
        else:
            show_rules()
    elif a.cmd == "history":
        history()
    elif a.cmd == "status":
        status()
    elif a.cmd == "update":
        update(load_config(), force=True)
    elif a.cmd == "version":
        print(VERSION)


if __name__ == "__main__":
    main()
