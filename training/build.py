"""Step 2 (Mac). Turns the labels into practice questions in the app's own wording: train.jsonl and valid.jsonl.
Usage: python build.py        Reads docs.jsonl, labels.jsonl and test.jsonl (whose files are never used here)."""
import json
import random
import re
from collections import Counter, defaultdict

from common import BRANCHES, HERE, W, clean_name, is_clear, item_text, items_prompt, name_title, names_prompt, real_words, title_case
from personal import personal_names

R = random.Random(5)
FOLDERS = ["Downloads", "Desktop", "Documents", "Downloads", "Desktop", "Old Files", "Misc", "Stuff", "New Folder"]
JUNK_NAMES = ["document ({n})", "download ({n})", "scan_{n:04d}", "Scan {n}", "Untitled {n}", "file-{n}", "Document{n}", "{h}", "{l}", "doc{l}", "export-{l}", "IMG_{n:04d}"]


def answer(text):
    try:
        o = json.loads(text[text.index("{"):text.rindex("}") + 1])
        return str(o["category"]).strip(), str(o["title"]).strip(), bool(o.get("sure", True))
    except (ValueError, KeyError):
        return None


def good_title(t, d, stem):
    """2 to 7 words, nothing made up, and everything a real name already said."""
    t = title_case(clean_name(re.sub(r"\b(19|20)\d\d-\d\d(-\d\d)?\b", "", t)))
    if not 2 <= len(t.split()) <= 9:
        return None
    seen = re.sub(r"[^a-z0-9]", "", f"{stem} {d['title']} {d['text']} {d['author']}".lower())
    words = real_words(t)
    if not words or sum(w[:5] in seen for w in words) < 0.8 * len(words) or any(n not in seen for n in re.findall(r"\d+", t)):
        return None
    if stem and is_clear(stem):
        flat = re.sub(r"[^a-z0-9]", "", t.lower())
        if not all(w in flat for w in real_words(name_title(stem))):
            t = name_title(stem)
            if len(t.split()) > 9:
                return None
    return t


def load():
    test = {json.loads(l)["id"] for l in (HERE / "test.jsonl").open()}
    test_sites = {d["site"] for d in map(json.loads, (HERE / "docs.jsonl").open()) if d["id"] in test}
    labels = {}
    for l in (HERE / "labels.jsonl").open():
        r = json.loads(l)
        labels[r["key"]] = r["answer"]
    docs, why = [], Counter()
    for d in map(json.loads, (HERE / "docs.jsonl").open()):
        if d["id"] in test or d["site"] in test_sites:
            why["kept for the test"] += 1
            continue
        a, b = (answer(labels.get(f"{d['id']}-{k}", "")) for k in (0, 1))
        if not a or not b:
            why["no answer"] += 1
            continue
        same = a[0] == b[0]
        if a[0] not in BRANCHES or b[0] not in BRANCHES:
            why["fits no category"] += 1
            continue
        d["branch"] = a[0]
        d["sure"] = same and a[2] and b[2]
        # the web address is a third opinion that the teacher never saw
        if d["sure"] and d["guess"] in BRANCHES and d["guess"] != a[0]:
            d["sure"] = False
        d["stem"] = d["name"].rsplit(".", 1)[0]
        d["named"] = good_title(a[1], d, d["stem"])
        d["blind"] = good_title(b[1], d, "")
        n = re.search(r"\?|" + "|".join(BRANCHES), labels.get(f"{d['id']}-n", ""))
        d["by_name"] = n[0] if n else None
        why["sure" if d["sure"] else "unsure"] += 1
        docs.append(d)
    print(dict(why))
    return docs


def courses_for(docs):
    """Sometimes the person has listed classes. Only the exact class wins, other school work stays in School."""
    codes = []
    for d in docs:
        m = re.search(r"\b([A-Z]{2,5})[ -]?(\d{3})\b", d["stem"] + " " + d["text"][:300])
        if d["branch"] == "School" and m and d["sure"]:
            codes.append((d["id"], f"{m[1]} {m[2]}"))
    others = [f"{p} {n}" for p in ("MATH", "CSS", "CHEM", "ENGL", "PHYS", "HIST", "BIOL", "ECON") for n in (101, 126, 142, 207, 215)]
    if R.random() < 0.55:
        return [], {}
    mine = dict(codes[:1]) if R.random() < 0.7 else {}
    c = list(dict.fromkeys(list(mine.values()) + R.sample(others, R.randint(1, 3))))
    R.shuffle(c)
    return c, {d["id"]: c2 for d in docs for c2 in c if d["branch"] == "School" and d["sure"] and re.search(r"\b" + c2.replace(" ", "[ -]?") + r"\b", d["stem"] + " " + d["text"][:300])}


def opened(docs):
    """Files that had to be opened. Most have a name that says nothing."""
    texts, rows = [], []
    for d in docs:
        junk = not is_clear(d["stem"]) or not d["named"] or (d["blind"] and R.random() < 0.65)
        t = d["blind"] if junk else d["named"]
        word = "word" in d["creator"].lower() and R.random() < 0.4
        ext, kind = (".docx", "document") if word else (".pdf", "PDF")
        name = d["stem"]
        if junk and is_clear(name):
            name = R.choice(JUNK_NAMES).format(n=R.randint(1, 99), l=R.randint(10**7, 10**10), h="%016x" % R.getrandbits(64))
        date = f"20{R.randint(21, 26)}-{R.randint(1, 12):02d}-{R.randint(1, 28):02d}"
        shown = dict(d, title=d["title"] if R.random() < 0.6 else "")
        texts.append(item_text(shown, name + ext, R.choice(["", "", "", "Old Files", "Misc"]), kind, date, site=R.random() < 0.4, rng=R))
        rows.append((t, d["branch"], round(R.uniform(0.88, 0.97), 2) if d["sure"] else round(R.uniform(0.3, 0.5), 2)))
    return texts, rows


def ex(system, user, ans):
    return {"system": system, "user": user, "answer": ans}


def items_example(docs, rules=False):
    courses, mine = courses_for(docs)
    texts, rows = opened(docs)
    rows = [(t, mine.get(d["id"], b), c) for d, (t, b, c) in zip(docs, rows)]
    if not rules:
        return ex(W["instructions"], items_prompt(texts, courses), json.dumps([[i + 1, *r] for i, r in enumerate(rows)], ensure_ascii=False))
    kinds = [("syllabuses", "Syllabi", r"syllab"), ("resumes", "Job Hunt", r"resume|curriculum vitae"), ("invoices", "Invoices", r"\binvoice"),
             ("recipes", "Cookbook", r"\brecipe"), ("warranties", "Warranties", r"warrant"), ("job descriptions", "Openings", r"job description"),
             ("worksheets", "Practice", r"worksheet"), ("business plans", "Startup", r"business plan"), ("medical forms", "Health", r"patient|medical history")]
    hit = [k for k in kinds if any(re.search(k[2], d["stem"] + " " + d["text"][:200], re.I) for d in docs)]
    what, folder, pat = R.choice(hit or kinds)
    leave = R.random() < 0.3
    rule = f"leave {what} alone" if leave else R.choice(["put {w} in a folder called {f}", "{w} go in {f}", "always put {w} in a folder named {f}"]).format(w=what, f=folder)
    out = []
    for i, (d, (t, b, c)) in enumerate(zip(docs, rows)):
        on = bool(re.search(pat, d["stem"] + " " + d["text"][:200], re.I))
        out.append({"item": i + 1, "title": t, "branch": b, "folder": folder if on and not leave else "", "leave_alone": on and leave, "confidence": c})
    return ex(W["instructions"], items_prompt(texts, courses, [rule]), json.dumps(out, ensure_ascii=False))


def names_example(pool, extra):
    n = R.choice([25, 25, 25, 12, 8, 3])
    part = R.sample(pool, min(n * 3 // 5, len(pool))) + R.sample(extra, n - n * 3 // 5)
    R.shuffle(part)
    lines, ans = [], []
    lesson = []
    if R.random() < 0.12:
        i = R.randrange(len(part))
        kind, title, b, site = part[i]
        b = R.choice([x for x in BRANCHES if x != b])
        part[i], lesson = (kind, title, b, site), [f"{title} goes in {b}"]
    for i, (kind, title, b, site) in enumerate(part):
        s = f", downloaded from {site}" if site and R.random() < 0.4 else ""
        lines.append(f"{kind}: {title} (from the folder {R.choice(FOLDERS)}{s})")
        ans.append(f"{i + 1} {b}")
    return ex(W["names_instructions"], names_prompt(lines, lessons=lesson), "\n".join(ans))


def main():
    docs = load()
    usable = [d for d in docs if d["named"] or d["blind"]]
    names = []
    for d in docs:
        if is_clear(d["stem"]) and d["by_name"]:
            # the name is enough only if it leads to the same category as reading the whole file
            b = d["branch"] if d["sure"] and d["by_name"] == d["branch"] else "?"
            kind = "Documents" if "word" in d["creator"].lower() and R.random() < 0.4 else "PDFs"
            names.append((kind, name_title(d["stem"]), b, d["site"]))
    print("names:", Counter(b for _, _, b, _ in names))
    # every category about equally often, so the model doesn't learn to say School
    by = defaultdict(list)
    for d in usable:
        by[d["branch"] if d["sure"] else "unsure"].append(d)
    print("opened:", {k: len(v) for k, v in by.items()})
    top = sorted(len(by[b]) for b in BRANCHES)[2]
    pool = []
    for b in BRANCHES:
        v = by[b]
        pool += v if len(v) >= top else v * (min(2, top // max(len(v), 1)) or 1)
        if len(v) > top * 1.5:
            pool = [d for d in pool if d["branch"] != b] + R.sample(v, int(top * 1.5))
    pool += R.sample(by["unsure"], min(len(by["unsure"]), len(pool) // 8))
    R.shuffle(pool)
    out = []
    i = 0
    while i < len(pool):
        n = R.choice([1, 2, 3, 4, 6, 6])
        part = list({d["id"]: d for d in pool[i:i + n]}.values())
        i += n
        part = [d for d in part if d["named"] or d["blind"]]
        part = [dict(d, blind=d["blind"] or d["named"]) for d in part]
        if part:
            out.append(items_example(part, rules=R.random() < 0.12))
    balanced = []
    want = sorted(Counter(b for _, _, b, _ in names).values())[-2] if names else 0
    for b in BRANCHES + ["?"]:
        v = [x for x in names if x[2] == b]
        balanced += R.sample(v, min(len(v), want))
    extra = personal_names(R, 1500)
    out += [names_example(balanced, extra) for _ in range(len(out) * 2 // 3)]
    # practice from the untouched model on the app's other jobs, so it doesn't forget them
    other = HERE / "other_jobs.jsonl"
    if other.exists():
        rows = [json.loads(l) for l in other.open()]
        out += rows
        print(len(rows), "examples from the app's other jobs")
    R.shuffle(out)
    k = max(20, len(out) // 20)
    for name, rows in (("valid", out[:k]), ("train", out[k:])):
        (HERE / f"{name}.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        print(name, len(rows))


if __name__ == "__main__":
    main()
