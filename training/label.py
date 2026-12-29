"""Step 1 (Mac). A bigger Qwen reads every web file and labels it, twice, with the categories in a different order.
Usage: python label.py TEACHER_MODEL        Safe to stop and start again: it carries on where it was."""
import json
import random
import sys

from mlx_lm import batch_generate, load

from common import HERE, W, chat, is_clear, name_title, wait_until_safe

HINT = dict(W["branches"])
ASK = """A person has the file below on their computer. Decide which category they would look in to find it again.

Categories:
{cats}
- None: it fits none of these for a normal person, for example a newsletter, a news article, a policy or a report of some organization

How to decide:
- Go by what the file is for, not by one word in it.
- School: made for learning or for getting into a school. A budget worksheet for adults is Money, not School.
- Work: about having, getting or doing a job, or an agreement or meeting for work.
- Money: money that is owed, paid, earned, taxed or insured, and orders and warranties.
- Personal: about one person's or family's own life, home, car, pets, health, travel, legal papers or government forms.
- Projects: something creative or technical that a person makes: a design, script, plan, product, prototype or shoot.

Then write a title: 2 to 7 words, the topic first, like "CSS 142 Midterm 2 Study Guide" or "Chase Bank Statement". Use only facts that are in the file. No date and no file extension.{keep}

The file:
{file}

Reply with ONLY one JSON object: {{"category": "...", "title": "...", "sure": true}}
"sure" is false if another category would be about as good."""

NAME = """A person has a file with the name below on their computer. You can't open it. Which category would it be in?

Categories:
{cats}

File name: {name}

Reply with ONLY one word: the category, or ? if the name alone doesn't make it clear."""


def cats(rng):
    b = list(HINT)
    rng.shuffle(b)
    return "\n".join(f"- {x}: {HINT[x]}" for x in b)


def main():
    model, tok = load(sys.argv[1])
    out = HERE / "labels.jsonl"
    done = {json.loads(l)["key"] for l in out.open()} if out.exists() else set()
    jobs = []
    for d in map(json.loads, (HERE / "docs.jsonl").open()):
        rng = random.Random(d["id"])
        stem = d["name"].rsplit(".", 1)[0]
        clear = is_clear(stem)
        for run in (0, 1):
            keep = ' Keep every real word and number of the current name.' if clear and run == 0 else ""
            shown = (f"Name: {d['name']}\n" if run == 0 else "") + f"Document title: {d['title']}\nPages: {d['pages']}\nText: {d['text'][:900]}"
            jobs.append((f"{d['id']}-{run}", ASK.format(cats=cats(rng), keep=keep, file=shown), 80))
        if clear:
            jobs.append((f"{d['id']}-n", NAME.format(cats=cats(rng), name=name_title(stem)), 6))
    jobs = [j for j in jobs if j[0] not in done]
    jobs.sort(key=lambda j: (j[2], len(j[1])))
    print(len(jobs), "questions to go", flush=True)
    with out.open("a") as f:
        for i in range(0, len(jobs), 16):
            wait_until_safe()
            part = jobs[i:i + 16]
            r = batch_generate(model, tok, [chat(tok, "You are careful and follow the format exactly.", p) for _, p, _ in part], max_tokens=part[0][2])
            for (key, _, _), text in zip(part, r.texts):
                f.write(json.dumps({"key": key, "answer": text}) + "\n")
            f.flush()
            if i % 160 == 0:
                print(f"{i + len(part)}/{len(jobs)}", flush=True)


if __name__ == "__main__":
    main()
