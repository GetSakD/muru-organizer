"""A stand-in for Ollama and for GitHub's list of releases, so the tests know what to expect.

Usage: fake_ollama.py [folder with releases/<version>/File-Organizer-Windows.zip]
The model name picks how it behaves: "fake" answers well, "fake-garbage" doesn't answer with JSON, "fake-error" fails.
"""
import hashlib
import http.server
import json
import pathlib
import re
import sys

RELEASES = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else None


def answer(item, text, rules):
    name = re.search(r"Names?: (.+?)\. Now at", text).group(1)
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
    elif "badname" in low:
        a.update(title='a<b>c:"d/e\\f|g?h*... ', confidence="0.9")
    elif "device" in low:
        a.update(title="NUL")
    elif "novel" in low:
        a.update(title="Long " * 60)
    if "Taxes" in rules and "statement" in low:
        a.update(folder="Taxes")
    if "leave zip" in rules and name.endswith(".zip"):
        a.update(leave_alone=True)
    return a


class Handler(http.server.BaseHTTPRequestHandler):
    def send(self, data, status=200):
        body = data if isinstance(data, bytes) else json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/api/tags":
            return self.send({"models": [{"name": "fake"}, {"name": "qwen3.5:4b"}, {"name": "qwen3.5:9b"}]})
        if self.path == "/releases":
            out = [{"tag_name": "v9.9.9", "draft": False, "prerelease": False, "assets": [{"name": "File-Organizer.zip", "browser_download_url": "x"}]}]
            for z in sorted(RELEASES.glob("*/File-Organizer-Windows.zip")):
                digest = "0" * 64 if (z.parent / "damaged").exists() else hashlib.sha256(z.read_bytes()).hexdigest()
                out.append({"tag_name": f"windows-v{z.parent.name}", "draft": False, "prerelease": False,
                            "assets": [{"name": z.name, "digest": f"sha256:{digest}",
                                        "browser_download_url": f"http://127.0.0.1:11434/download/{z.parent.name}"}]})
            return self.send(out)
        if self.path.startswith("/download/"):
            return self.send((RELEASES / self.path.split("/")[-1] / "File-Organizer-Windows.zip").read_bytes())
        self.send({}, 404)

    def do_POST(self):
        ask = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if ask["model"] == "fake-garbage":
            return self.send({"response": "Sure! I think [these] are {files}."})
        if ask["model"] == "fake-error":
            return self.send({"error": "out of memory"}, 500)
        rules, _, rest = ask["prompt"].partition("Items to organize:")
        rules = rules.partition("own rules.")[2]
        items = re.split(r"### Item (\d+)\n", rest)[1:]
        self.send({"response": json.dumps([answer(int(n), t, rules) for n, t in zip(items[::2], items[1::2])])})

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", 11434), Handler).serve_forever()
