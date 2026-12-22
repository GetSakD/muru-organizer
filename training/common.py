"""What every step shares: the app's exact wording, how files are shown to the model, and how answers are read."""
import json
import random
import re
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).parent
W = json.loads((HERE / "app_wording.json").read_text())      # copied from the app's Swift code
BRANCHES = [b for b, _ in W["branches"]]
JUNK = set(W["junk_words"])


def categories(courses=(), lessons=()):
    p = "Branches (name: what goes there):\n" + "\n".join(f"- {n}: {h}" for n, h in W["branches"])
    if courses:
        p += "\n" + "\n".join(f"- {c}: only things from this exact class. Work from any other class goes in School" for c in courses)
    p += "\n" + W["pick"]
    if lessons:
        p += "\n\nThe person corrected these before, so sort similar items the same way:\n" + "\n".join(f"- {l}" for l in lessons)
    return p


def names_ask(lines, courses=(), lessons=()):
    """(system, user), as Names.fixed and Names.prompt. The system part is the same for a whole clean-up, so the app reads it once."""
    n = len(lines)
    return (W["names_instructions"] + "\n\n" + categories(courses, lessons) + "\n\n" + W["names_reply"],
            "Files:\n" + "\n".join(f"{i + 1}. {l}" for i, l in enumerate(lines)) + f"\n\nReply with ONLY {n} line{'' if n == 1 else 's'}.")


def items_ask(items, courses=(), rules=(), lessons=()):
    """(system, user), as Prompt.fixed and Prompt.batch."""
    p, n = W["instructions"] + "\n\n" + categories(courses, lessons), len(items)
    if rules:
        p += "\n\nThe person's own rules. They win over everything above, but only for items they are about:\n" + "\n".join(f"- {r}" for r in rules)
    want = f"one JSON array with {n} object{'' if n == 1 else 's'}." if rules else f"{n} line{'' if n == 1 else 's'}: number | clear title | branch | 0 to 9"
    return (p + "\n\n" + W["reply_rules" if rules else "reply_short"],
            "Items to organize:\n\n" + "\n\n".join(f"### Item {i + 1}\n{t}" for i, t in enumerate(items)) + "\n\nReply with ONLY " + want)


def item_line(i, title, branch, sure):
    """The answer for one item, in the app's short form. `sure` is 0 to 1."""
    return f"{i} | {title} | {branch} | {round(sure * 9)}"


# ---------------------------------------------------------------- names, as in Rules.swift and Names.swift

def plain(stem):
    s = re.sub(r"\s*\(\d+\)", "", stem).replace("_", " ")
    s = re.sub(r"(?<!\d)(?:19|20)\d{2}[-. ]?(?:0[1-9]|1[0-2])[-. ]?(?:0[1-9]|[12]\d|3[01])(?!\d)", " ", s)
    return re.sub(r"\s+", " ", s).strip(" -.,")


def clean_name(s, limit=80):
    s = s.replace("&", " and ")
    s = "".join(c if c.isalnum() or c in ".-" else " " for c in s)
    s = re.sub(r"\s+", " ", s).strip(" .-")
    return s if len(s) <= limit else s[:limit].rsplit(" ", 1)[0].strip(" .-")


SMALL = {"a", "an", "and", "as", "at", "but", "by", "for", "in", "of", "on", "or", "the", "to", "vs", "with"}


def title_case(s):
    out = []
    for i, w in enumerate(s.split()):
        if any(c.isupper() for c in w[1:]) or any(c.isdigit() for c in w) or w == w.upper():
            out.append(w)
        elif i and w.lower() in SMALL:
            out.append(w.lower())
        else:
            out.append(w[:1].upper() + w[1:])
    return " ".join(out)


def name_title(stem):
    return title_case(clean_name(plain(stem)))


def real_words(s):
    return [w for w in re.findall(r"[a-z]+", s.lower()) if len(w) >= 3 and w not in JUNK]


def is_clear(stem):
    """Close to Names.isClear: such a file is sorted from its name and not opened."""
    toks = re.findall(r"[^\W_]+", plain(stem))
    if any(sum(c.isdigit() for c in t) >= 5 for t in toks):
        return False
    words = [w for w in real_words(plain(stem)) if re.search("[aeiouy]", w)]
    return len(words) >= 2 or (len(words) == 1 and len(toks) >= 2)


# ---------------------------------------------------------------- reading answers, as the app does

def read_items(text, n):
    """{index: (title, branch, confidence)}"""
    out = {}
    try:
        arr = json.loads(text[text.index("["):text.rindex("]") + 1])
    except ValueError:
        for l in text.splitlines():             # 1 | title | branch | 9
            p = [x.strip(" \t*`\"") for x in l.strip(" |").split("|")]
            if len(p) >= 4 and re.fullmatch(r"\d+", p[0]) and re.fullmatch(r"\d", p[-1]) and 0 < int(p[0]) <= n:
                out.setdefault(int(p[0]) - 1, (" ".join(p[1:-2]), p[-2], int(p[-1]) / 9))
        return out
    if arr and not isinstance(arr[0], (list, dict)):
        arr = [arr]
    for i, a in enumerate(arr):
        if isinstance(a, dict):
            a = [a.get("item", i + 1), a.get("title", ""), a.get("branch", ""), a.get("confidence", 0.5)]
        if len(a) >= 3:
            try:
                k = int(a[0]) - 1
                if 0 <= k < n:
                    out[k] = (str(a[1]), str(a[2]), float(a[3]) if len(a) > 3 else 0.5)
            except (TypeError, ValueError):
                pass
    return out


def read_names(text, n):
    """{index: category or '?'}"""
    out = {}
    for l in text.splitlines():
        m = re.match(r"^\W*(\d+)[\s.:)\-]+(\?|[^?\n]+?)\W*$", l + ("" if l.rstrip().endswith("?") else " "))
        if m and 1 <= int(m[1]) <= n and int(m[1]) - 1 not in out:
            out[int(m[1]) - 1] = "?" if m[2] == "?" else m[2].strip()
    return out


def chat(tok, system, user):
    return tok.apply_chat_template([{"role": "system", "content": system}, {"role": "user", "content": user}],
                                   add_generation_prompt=True, enable_thinking=False, tokenize=True, return_dict=False)


# ---------------------------------------------------------------- how a file is shown

def item_text(d, name, folder="", kind="PDF", date="2026-05-04", site=True, meta=True, rng=random):
    t = f"A FILE. Name: {name}. Now at: {folder + '/' if folder else ''}{name}. Type: {kind}. Date: {date}."
    if meta:
        m = ["kind: PDF document" if kind == "PDF" else "kind: Microsoft Word document", f"{d['pages']} pages"]
        if d["title"]:
            m.append(f"document title: {d['title'][:120]}")
        if d["author"]:
            m.append(f"author: {d['author']}")
        if d["creator"]:
            m.append(f"made with: {d['creator']}")
        t += f" Mac knows: {'; '.join(m)}."
    if site:
        t += f" Downloaded from: https://{d['site']}/{name.replace(' ', '%20')}."[:180]
    return t + f"\nContent: {d['text'][:800]}"


# ---------------------------------------------------------------- keeping the Mac safe

def _out(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def unsafe():
    """Why heavy work must wait, or "" if it may go on. What can't be checked counts as unsafe."""
    if sys.platform != "darwin":
        return ""
    lid = re.search(r'"AppleClamshellState" = (Yes|No)', _out("ioreg", "-r", "-k", "AppleClamshellState", "-d", "4"))
    if not lid or lid[1] == "Yes":
        return "the lid is closed" if lid else "the lid can't be checked"
    if "AC Power" not in _out("pmset", "-g", "batt"):
        return "it isn't plugged in"
    heat = re.search(r"(\d+)\s*$", _out("notifyutil", "-g", "com.apple.system.thermalpressurelevel"))
    if not heat:
        return "the heat can't be checked"
    return "it's hot" if int(heat[1]) >= 2 else ""


def wait_until_safe():
    """Called between small pieces of work. Pauses while the Mac is hot, closed or on battery, then lets it cool for 3 minutes."""
    why = unsafe()
    if not why:
        return
    print(f"{time.strftime('%H:%M')} waiting: {why}", flush=True)
    calm = 0
    while calm < 6:
        time.sleep(30)
        calm = 0 if unsafe() else calm + 1
    print(f"{time.strftime('%H:%M')} going on", flush=True)
