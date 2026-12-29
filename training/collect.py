"""Rebuilds docs.jsonl from the public archive, using the list in sources.jsonl.
The list holds only the archive's own numbers. Names, addresses and texts aren't kept in the repository.
Usage: python collect.py        Needs pymupdf. Takes about 15 minutes and reads about 4 GB. It can be stopped and started again."""
import csv
import gzip
import json
import re
import struct
import subprocess
import sys
import tempfile
import urllib.request
import zlib
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import unquote, urlsplit

from common import wait_until_safe

HERE = Path(__file__).parent
ARCHIVE = "https://digitalcorpora.s3.amazonaws.com/corpora/files/CC-MAIN-2021-31-PDF-UNTRUNCATED/"
BASE = ARCHIVE + "zipfiles/"
# every PDF is read in a process of its own, because files from the web can be broken
READ = """import sys, json, pymupdf
pymupdf.TOOLS.mupdf_display_errors(False)
d = pymupdf.open(sys.argv[1]); t = ''
for i in range(min(d.page_count, 4)):
    t += d[i].get_text() + '\\n'
    if len(t) > 2500: break
m = d.metadata or {}
print(json.dumps(dict(text=t[:2500], pages=d.page_count, title=(m.get('title') or '')[:150], author=(m.get('author') or '')[:80], creator=(m.get('creator') or '')[:80])))"""


def part(url, start, end=""):
    for attempt in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"Range": f"bytes={start}-{end}"}), timeout=60) as r:
                return r.read()
        except OSError as e:
            error = e
    raise error


def contents(url):
    """{file name: (method, size, offset, name length)} of one zip, without downloading it"""
    with urllib.request.urlopen(urllib.request.Request(url, headers={"Range": "bytes=-160000"}), timeout=60) as r:
        tail = r.read()
    i = tail.rfind(b"PK\5\6")
    size, off = struct.unpack("<II", tail[i + 12:i + 20])
    cd = tail[i - size:i] if size <= i else part(url, off, off + size - 1)
    out, p = {}, 0
    while cd[p:p + 4] == b"PK\1\2":
        method, = struct.unpack("<H", cd[p + 10:p + 12])
        packed, _, n, x, c = struct.unpack("<IIHHH", cd[p + 20:p + 34])
        at, = struct.unpack("<I", cd[p + 42:p + 46])
        out[cd[p + 46:p + 46 + n].decode().rsplit("/", 1)[-1]] = (method, packed, at, n)
        p += 46 + n + x + c
    return out


def one_zip(z, docs, tmp):
    url, out = f"{BASE}{z // 1000 * 1000:04d}-{z // 1000 * 1000 + 999:04d}/{z:04d}.zip", []
    files = contents(url)
    for d in docs:
        wait_until_safe()
        pdf = tmp / f"{d['id']}.pdf"
        try:
            method, packed, at, n = files[d["id"] + ".pdf"]
            raw = part(url, at, at + 330 + n + packed)
            a, b = struct.unpack("<HH", raw[26:30])
            data = raw[30 + a + b:30 + a + b + packed]
            pdf.write_bytes(zlib.decompress(data, -15) if method == 8 else data)
            r = json.loads(subprocess.run([sys.executable, "-I", "-c", READ, str(pdf)], capture_output=True, text=True, timeout=30).stdout)
        except (OSError, KeyError, ValueError, zlib.error, subprocess.TimeoutExpired) as e:
            print("skipped", d["id"], type(e).__name__)
            continue
        finally:
            pdf.unlink(missing_ok=True)
        text = re.sub(r"\s+", " ", r["text"]).strip()[:1200]
        out.append(dict(id=d["id"], guess=d["guess"], name=d["name"], site=urlsplit(d["url"]).hostname or "", text=text, pages=r["pages"],
                        title=r["title"].strip(), author=r["author"].strip(), creator=r["creator"].strip()))
    return out


def addresses(ids):
    """{id: web address}, from the archive's own list of all 8.4 million files"""
    out = {}
    with urllib.request.urlopen(ARCHIVE + "metadata/cc-provenance-20230303.csv.gz", timeout=60) as r, gzip.open(r, "rt", encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.split(",", 2)
            if len(p) == 3 and p[1][:-4] in ids:
                out[p[1][:-4]] = next(csv.reader([line]))[2]
                if len(out) == len(ids):
                    break
    return out


def file_name(url):
    n = unquote(urlsplit(url).path).rstrip("/").rsplit("/", 1)[-1]
    return (re.sub(r"(?i)(\.pdf)+$", "", n).strip() or "download") + ".pdf"


def main():
    path = HERE / "docs.jsonl"
    have = {json.loads(l)["id"] for l in path.open()} if path.exists() else set()
    zips = defaultdict(list)
    wait_until_safe()
    todo = [d for d in map(json.loads, (HERE / "sources.jsonl").open()) if d["id"] not in have]
    url = addresses({d["id"] for d in todo}) if todo else {}
    for d in todo:
        if d["id"] in url:
            zips[int(d["id"]) // 1000].append(dict(d, url=url[d["id"]], name=file_name(url[d["id"]])))
    print(sum(map(len, zips.values())), "files to get", flush=True)
    done = 0
    with tempfile.TemporaryDirectory() as tmp, path.open("a") as f, ThreadPoolExecutor(12) as pool:
        for rows in pool.map(lambda j: one_zip(*j, Path(tmp)), zips.items()):
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
            f.flush()
            done += len(rows)
            if done % 200 < len(rows):
                print(done, flush=True)


if __name__ == "__main__":
    main()
