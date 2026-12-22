"""Step 1b (Mac). Asks the untouched app model questions like the app's other ones (picking files for a request, and talking),
and keeps its answers as practice, so learning to sort doesn't make it worse at those.
Usage: python other_jobs.py MODEL"""
import json
import random
import sys

from mlx_lm import batch_generate, load

from common import HERE, W, chat, wait_until_safe
from personal import personal_names

ABOUT = ["receipts", "things from my old job", "school stuff", "photos of trips", "bank statements", "resumes", "homework", "anything about my car", "bills", "family photos",
         "medical papers", "3D prints", "my essays", "travel papers", "videos I edited"]
SAID = ["hey what can you do", "organize the photos in downloads", "can you clean up my desktop", "how many files do you remember", "thanks that looks great", "what is the weather", "where do my receipts go",
        "I want my homework sorted", "leave the resumes where they are", "only move the photos", "those statements should be in personal", "delete everything", "undo that", "why is my resume in work",
        "do you send my files anywhere", "sort the pdfs in documents", "what happens if I say yes", "find duplicates", "I don't like this plan", "tell me a joke", "put the trip photos in personal",
        "what's in the plan", "is anything going to be deleted", "good morning", "my downloads folder is a mess", "skip the bank stuff", "what does projects mean", "can you rename my files", "stop", "make a folder for taxes"]
TALK = """Facts:
Folders by file type: Photos, Screenshots, Videos, Music, PDFs, Documents, Design, Code, Apps, Zips, Files. Categories inside them: School, Work, Money, Personal, Projects.
The app can sort files in a folder, find duplicates and huge files, undo a cleanup, and follow rules such as "always put receipts in Money".
It remembers {n} files it has read. Last cleanup: {last}
{plan}
The conversation so far:
(it just started)

The person just said: "{said}"

Reply with ONLY one JSON object: {{"say": "what you answer out loud", "do": "talk", "what": "", "to": ""}}
"do" is one of:
- "talk": only answer, or ask a short question if it isn't clear what they want
- "organize": they want files sorted. "what" is the full request with the folder if they named one, like "organize the photos in Downloads"
{more}"""
MORE = """- "skip": some files in the plan should stay where they are. "what" says which, like "resumes"
- "only": only some files in the plan should move. "what" says which
- "move": some files in the plan belong in another category. "what" says which, "to" is the category"""
PICK = """A person said: "organize {about}"
Which of these items do they mean? Their folder, file type and dates were already checked, so only judge what each item is about: {about}
Each line is: number. what it is | category | first name | words from inside

{lines}

Reply with ONLY a JSON array of the numbers that match, for example [2, 5]. If none match, reply []."""


def questions():
    rng = random.Random(9)
    files = [f for f in personal_names(rng, 900) if f[2] != "?"]
    out = []
    for i in range(120):
        about = ABOUT[i % len(ABOUT)]
        part = rng.sample(files, rng.randint(5, 25))
        lines = "\n".join(f"{k + 1}. {t} | {kind} {b} | {t.lower().replace(' ', rng.choice('_- '))} | " for k, (kind, t, b, _) in enumerate(part))
        out.append((W["instructions"], PICK.format(about=about, lines=lines)))
    for i in range(150):
        plan = i % 2 == 0
        part = rng.sample(files, 12)
        facts = ("A plan is on the screen and waits for a yes. It has 12 files.\nSome files in it:\n" + "\n".join(f"- {t}, goes to {k} {b}" for k, t, b, _ in part) + "\n") if plan else "No plan is open.\n"
        out.append((W["talk_instructions"], TALK.format(n=rng.randint(0, 900), last=rng.choice(["none yet.", "42 files in Downloads."]), plan=facts, said=SAID[i % len(SAID)], more=MORE if plan else "")))
    return out


if __name__ == "__main__":
    model, tok = load(sys.argv[1])
    qs = questions()
    with (HERE / "other_jobs.jsonl").open("w") as f:
        for i in range(0, len(qs), 8):
            wait_until_safe()
            r = batch_generate(model, tok, [chat(tok, *q) for q in qs[i:i + 8]], max_tokens=220)
            for (s, u), a in zip(qs[i:i + 8], r.texts):
                a = a.strip()
                if a.endswith(("]", "}")):        # cut-off or odd answers aren't worth copying
                    f.write(json.dumps({"system": s, "user": u, "answer": a}, ensure_ascii=False) + "\n")
