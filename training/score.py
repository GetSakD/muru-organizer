"""Steps 0 and 4 (Mac). Scores a model, with or without what it learned, in the app's own wording.
Usage: python score.py MODEL [--adapter adapter] [--memory memory.json --labels replay-labels.json]
Prints numbers only, never a file name. memory.json is only read."""
import argparse
import json
import re
import time
from collections import Counter
from pathlib import Path

from mlx_lm import batch_generate, load

from common import BRANCHES, HERE, W, chat, is_clear, item_text, items_prompt, name_title, names_prompt, read_items, read_names, real_words, wait_until_safe


def run(model, tok, asks, limit):
    out, t = [], time.time()
    for i in range(0, len(asks), 4):
        wait_until_safe()
        out += batch_generate(model, tok, [chat(tok, s, u) for s, u in asks[i:i + 4]], max_tokens=limit).texts
    return out, time.time() - t


def groups(v, n):
    return [v[i:i + n] for i in range(0, len(v), n)]


def names_score(model, tok, rows, title):
    """rows: (line, accepted categories)"""
    g = groups(rows, 25)
    texts, sec = run(model, tok, [(W["names_instructions"], names_prompt([l for l, _ in p])) for p in g], 450)
    c = Counter()
    for p, t in zip(g, texts):
        got = read_names(t, len(p))
        for i, (_, ok) in enumerate(p):
            a = got.get(i, "?")
            c["asked to open it" if a not in BRANCHES else "right" if a in ok else "WRONG"] += 1
    print(f"{title}, names only: {dict(c)}, {sec:.0f} s for {len(rows)}")


def items_score(model, tok, rows, title):
    """rows: (text, accepted categories, name, all words the title may use)"""
    g = groups(rows, 6)
    texts, sec = run(model, tok, [(W["instructions"], items_prompt([r[0] for r in p])) for p in g], 480)
    c, titles, conf = Counter(), Counter(), {True: [], False: []}
    for p, t in zip(g, texts):
        got = read_items(t, len(p))
        for i, (_, ok, name, seen) in enumerate(p):
            if i not in got:
                c["no answer"] += 1
                continue
            t2, b, f = got[i]
            c["right" if b in ok else "WRONG"] += 1
            conf[b in ok].append(f)
            words = real_words(t2)
            titles["2 to 7 words"] += 2 <= len(t2.split()) <= 7
            titles["nothing made up"] += bool(words) and sum(w[:5] in seen for w in words) >= 0.8 * len(words)
            if is_clear(name):
                titles["had a real name"] += 1
                titles["kept the real name"] += all(w in re.sub("[^a-z]", "", t2.lower()) for w in real_words(name))
    mean = {("right" if k else "wrong"): round(sum(v) / len(v), 2) for k, v in conf.items() if v}
    print(f"{title}, opened: {dict(c)}, {sec:.0f} s for {len(rows)}\n   titles: {dict(titles)}\n   confidence when {mean}")


def main():
    a = argparse.ArgumentParser()
    a.add_argument("model")
    a.add_argument("--adapter")
    a.add_argument("--memory")
    a.add_argument("--labels")
    a = a.parse_args()
    model, tok = load(a.model, adapter_path=a.adapter)
    docs = {d["id"]: d for d in map(json.loads, (HERE / "docs.jsonl").open())}
    test = [dict(docs[t["id"]], **t) for t in map(json.loads, (HERE / "test.jsonl").open())]
    stem = lambda d: d["name"].rsplit(".", 1)[0]
    flat = lambda *s: re.sub("[^a-z0-9]", "", " ".join(s).lower())
    names_score(model, tok, [(f"PDFs: {name_title(stem(d))} (from the folder Downloads)", d["accept"]) for d in test if is_clear(stem(d))], "Web test")
    rows = []
    for i, d in enumerate(test):
        n = d["name"] if i % 2 else f"document ({i}).pdf"
        rows.append((item_text(d, n, site=False), d["accept"], n.rsplit(".", 1)[0], flat(n, d["title"], d["text"], d["author"])))
    items_score(model, tok, rows, "Web test")
    if a.memory:
        mem = json.loads(Path(a.memory).expanduser().read_text())
        labels = json.loads(Path(a.labels).expanduser().read_text())
        known = [(mem[k], v) for k, v in labels.items() if k in mem]
        print(len(known), "of the person's own files")
        kind = lambda e: "PDFs" if e["was"].lower().endswith(".pdf") else "Photos" if re.search(r"\.(png|jpe?g|heic)$", e["was"].lower()) else "Documents"
        st = lambda e: e["was"].rsplit(".", 1)[0]
        names_score(model, tok, [(f"{kind(e)}: {name_title(st(e))} (from the folder Downloads)", ok) for e, ok in known if is_clear(st(e))], "Own files")
        items_score(model, tok, [(f"A FILE. Name: {e['was']}. Now at: {e['was']}. Type: {'PDF' if kind(e) == 'PDFs' else 'image' if kind(e) == 'Photos' else 'document'}.\nContent: {e.get('hint', '')}",
                                  ok, st(e), flat(e["was"], e.get("hint", ""))) for e, ok in known], "Own files")


if __name__ == "__main__":
    main()
