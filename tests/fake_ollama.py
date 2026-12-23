"""A stand-in for Ollama that gives fixed answers, so the tests know what to expect."""
import http.server
import json
import os
import re


def answer(item, text, rules):
    name = re.search(r"Name: (.+?)\. Now at", text).group(1)
    low = text.lower()
    a = {"item": item, "title": "Clear Title", "branch": "Personal", "confidence": 0.9}
    if "statement" in low:
        a.update(title="Chase Bank Statement", branch="Money")
    elif "laplace" in low:
        a.update(title="Laplace Worksheet", branch="MATH 207")
    elif "mystery" in low:
        a.update(confidence=0.1)
    elif "invented" in low:
        a.update(branch="../Banana", folder="Banana")
    if "Taxes" in rules and "statement" in low:
        a.update(folder="Taxes")
    if "organize the pdf" in rules and "statement" in low:
        a.update(folder="PDF")                      # the real AI does this too
    if "leave zip" in rules and name.endswith(".zip"):
        a.update(leave_alone=True)
    return a


class Handler(http.server.BaseHTTPRequestHandler):
    def send(self, data):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def do_GET(self):
        self.send({"models": [{"name": "fake"}]})

    def do_POST(self):
        prompt = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["prompt"]
        if '{"steps": [...]' in prompt:                # the whole message at once
            said = re.search(r'The person just said: "(.+)"', prompt).group(1).lower()
            now = re.search(r"which they may change: (.+)", prompt)
            now = json.loads(now.group(1))["steps"] if now else []
            again = "You read this message before" in prompt
            r = {"steps": [], "say": "I moved everything!"}             # it can't, so the app must not repeat it
            if "mess" in said:
                r = {"steps": [{"do": "sort", "files": ["everything"], "in": "Downloads"}]}
            elif "from my bank" in said:
                r = {"steps": [{"do": "skip", "files": ["bank"]}]}
            elif "weather" in said:
                r = {"steps": [], "say": "It's sunny and 25 degrees!"}
            elif "little robots" in said:
                r = {"steps": [{"do": "move", "files": ["3D print files", "Bambu Studio files", "bank statements"], "in": "Pictures", "folder": "Robots"}]}
            elif "homework" in said:                                    # a correction gives all the steps again
                r = {"steps": now[:-1] + [dict(now[-1], files=now[-1]["files"] + ["laplace files"])]}
            elif "apartment" in said:                                   # the real AI forgets one now and then
                r = {"steps": [{"do": "move", "files": ["job application papers"] + (["apartment files"] if again else []), "in": "Important"}]}
            elif "those things" in said:
                r = {"steps": [], "say": "Which files do you mean?"}
            elif "pasta thing" in said:                                 # one message with everything in it
                r = {"steps": [
                    {"do": "duplicates", "in": "", "trash": True, "keep": ""},
                    {"do": "move", "files": ["pasta recipe"], "folder": "Kitchen"},
                    {"do": "move", "files": ["pdfs"], "folder": "Papers"},
                    {"do": "rename", "files": ["pdfs"], "name": "Paper 1, Paper 2 and so on"},
                    {"do": "trash", "files": ["everything"]},           # nobody said that, so it can't be done
                    {"do": "move", "files": ["everything else"], "folder": "Misc"}]}
            elif "songs come first" in said:                            # the names before the folder
                r = {"steps": [{"do": "rename", "files": ["mp3 files"], "name": "Song 1, Song 2 and so on"}, {"do": "move", "files": ["mp3 files"], "folder": "Music Box"},
                               {"do": "move", "files": ["everything else"], "folder": "Misc"}]}
            elif "submarine" in said:
                r = {"steps": [{"do": "move", "files": ["pdfs"], "folder": "Papers"}, {"do": "move", "files": ["text files"], "folder": "Notes"}]}
            self.send({"response": json.dumps(r)})
            return
        if "The person just said" in prompt:
            said = re.search(r'The person just said: "(.+)"', prompt).group(1).lower()
            r = {"say": "I moved everything!", "do": "answer"}          # it can't, so the app must not repeat it
            if "mess" in said:
                r = {"do": "organize", "files": [], "in": "Downloads"}
            elif "from my bank" in said:
                r = {"do": "skip", "files": ["bank"]}
            elif "weather" in said:
                r = {"say": "It's sunny and 25 degrees!", "do": "other"}
            elif "little robots" in said:
                r = {"do": "organize", "files": ["3D print files", "Bambu Studio files", "bank statements"], "in": "Pictures", "folder": "Robots", "sort": "together"}
            elif "homework" in said:                                    # a correction gives the whole request again
                so_far = json.loads(re.search(r"asked for so far: (.+)", prompt).group(1))
                r = dict(so_far, do="organize", files=so_far["files"] + ["laplace files"])
            elif "apartment" in said:                                   # the real AI forgets one now and then
                r = {"do": "organize", "files": ["job application papers"]}
            elif "those things" in said:
                r = {"do": "ask", "say": "Which files do you mean?"}
            self.send({"response": json.dumps(r)})
            return
        if "Which single words are likely" in prompt:
            self.send({"response": '["lease", "landlord", "tenant"]' if "signed" in prompt.split('computer: "')[1].split('"')[0] else "[]"})
            return
        if "could one of the rules be about" in prompt:
            rules = prompt.lower().partition("which of these")[0]
            words = [w for w in ("statement", "zip", "pdf") if w in rules]
            hits = [int(n) for n, line in re.findall(r"^(\d+)\. (.+)$", prompt, re.M) if any(w in line.lower() for w in words)]
            self.send({"response": str(hits)})
            return
        if "Reply with one letter." in prompt:
            line = re.search(r"File: (.+)", prompt).group(1).lower()
            menu = re.findall(r"^([A-Z])\. (.+)$", prompt, re.M)
            self.send({"response": next((a for a, t in menu if all(w.rstrip("s") in line for w in t.lower().split())), menu[-1][0])})
            return
        if "Which of these files do they mean" in prompt:
            about = re.search(r'"the files about (.+?)"', prompt).group(1).lower().split()
            groups = " ".join(about).split(" or ")
            lines = re.findall(r"^- (.+)$", prompt, re.M)
            hits = [line.split(" | ")[0] for line in lines if any(all(w.rstrip("s") in line.lower() for w in g.split()) for g in groups)]
            if "scuba" in about:                        # the real AI picks every file when it finds none
                hits = [line.split(" | ")[0] for line in lines]
            self.send({"response": f"Sure! {json.dumps(hits)}"})
            return
        if "\nFiles:\n" in prompt:                    # only names: nothing was opened
            names = re.findall(r"^(\d+)\. (.+?) \(from the folder", prompt.partition("\nFiles:\n")[2], re.M)
            with open(os.environ["ASKED"], "a") as f:
                f.write("".join(f"name of {n}\n" for _, n in names))
            self.send({"response": "\n".join(f"{i} " + ("?" if "Secret" in n else "Work" if "Garden Party" in n or "Garden Walk" in n else "Personal") for i, n in names)})
            return
        rules, _, rest = prompt.partition("Items to organize:")
        rules = rules.partition("own rules.")[2].partition("Reply with ONLY")[0]
        with open(os.environ["ASKED"], "a") as f:
            f.write("".join(n + "\n" for n in re.findall(r"Name: (.+?)\. Now at", rest)))
        items = re.split(r"### Item (\d+)\n", rest)[1:]
        out = [answer(int(n), t, rules) for n, t in zip(items[::2], items[1::2])]
        if '"item"' not in prompt:                     # without rules it wants short lists
            if "in lines" in rest.lower():             # the real AI has several ways to answer
                text = "\n".join(f'{a["item"]} | {a["title"]} | {a["branch"]} | {int(a["confidence"] * 10)}' for a in out)
            elif "split" in rest.lower():
                text = "\n".join(json.dumps([[a["title"], a["branch"], a["confidence"]]]) for a in out)
            else:
                text = json.dumps([[a["item"], a["title"], a["branch"], a["confidence"]] for a in out])
            self.send({"response": text})
            return
        self.send({"response": json.dumps(out)})

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", 11434), Handler).serve_forever()
