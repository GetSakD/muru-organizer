"""Runs the organizer on a throwaway home folder with a stand-in for Ollama."""
import http.server
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


class FakeOllama(http.server.BaseHTTPRequestHandler):
    asked = []
    fail = False
    extra = {}

    def reply(self, code, data):
        self.send_response(code)
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def do_GET(self):
        self.reply(200, {"models": [
            {"name": "qwen2.5:14b", "size": 9_000_000_000},
            {"name": "qwen2.5:3b", "size": 1_900_000_000},
            {"name": "nomic-embed-text", "size": 300_000_000}]})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        FakeOllama.asked.append(body)
        if FakeOllama.fail:
            return self.reply(500, {"error": "broken"})
        answer = {"branch": "School", "title": "Laplace/Worksheet 2026-12-01 Key", **FakeOllama.extra}
        self.reply(200, {"response": json.dumps(answer)})

    def log_message(self, *args):
        pass


class OrganizerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FakeOllama)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        FakeOllama.asked = []
        FakeOllama.fail = False
        FakeOllama.extra = {}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = pathlib.Path(os.path.realpath(tmp.name))
        self.app = self.home / "Library/Application Support/Muru Organizer"
        self.app.mkdir(parents=True)
        self.downloads = self.home / "Downloads"
        self.downloads.mkdir()
        self.config(min_age_seconds=0, auto_update=False)

    def config(self, **settings):
        settings["ollama_url"] = f"http://127.0.0.1:{self.server.server_port}"
        (self.app / "config.json").write_text(json.dumps(settings))

    def add(self, name, text="some words"):
        path = self.downloads / name
        path.write_text(text)
        return path

    def organizer(self, *args, script=ROOT / "organizer.py", typed=""):
        out = subprocess.run([sys.executable, str(script), *args], capture_output=True, text=True, input=typed,
                             env={**os.environ, "HOME": str(self.home)}, timeout=60)
        self.assertEqual(out.returncode, 0, out.stderr)
        return out.stdout

    def organized(self):
        return sorted(p.name for p in (self.home / "Organized").rglob("*") if p.is_file())

    def test_moves_and_never_overwrites(self):
        self.add("a.txt", "first")
        self.add("b.txt", "second")
        self.organizer("run")
        files = [p for p in (self.home / "Organized/Documents/School").iterdir()]
        self.assertEqual(len(files), 2)
        self.assertEqual({p.read_text() for p in files}, {"first", "second"})
        self.assertTrue(all(p.name.startswith("Laplace Worksheet Key 20") for p in files))

    def test_uses_the_small_model(self):
        self.add("a.txt")
        self.organizer("run")
        self.assertEqual(FakeOllama.asked[0]["model"], "qwen2.5:3b")

    def test_installers_and_zips_skip_the_ai(self):
        self.add("Blender 4.dmg")
        self.add("photos.zip")
        self.organizer("run")
        self.assertEqual(FakeOllama.asked, [])
        self.assertEqual(len(self.organized()), 2)

    def test_leaves_folders_partial_and_project_files(self):
        (self.downloads / "My Folder").mkdir()
        (self.downloads / "My Folder/inside.txt").write_text("x")
        for name in ("movie.crdownload", ".hidden", "package.json"):
            self.add(name)
        self.organizer("run")
        self.assertEqual(self.organized(), [])

    def test_failed_ai_leaves_the_file(self):
        FakeOllama.fail = True
        path = self.add("a.txt")
        self.organizer("run")
        self.assertTrue(path.exists())

    def test_preview_moves_nothing(self):
        path = self.add("a.txt")
        self.assertIn("Laplace Worksheet Key", self.organizer("run", "--dry-run"))
        self.assertTrue(path.exists())

    def test_undo_sticks(self):
        path = self.add("a.txt")
        self.organizer("run")
        self.assertFalse(path.exists())
        self.organizer("undo")
        self.assertTrue(path.exists())
        self.organizer("run", "--auto")
        self.assertTrue(path.exists())

    def test_auto_waits_for_a_new_file(self):
        self.config(min_age_seconds=2, auto_update=False)
        path = self.add("a.txt")
        self.organizer("run", "--auto")
        self.assertFalse(path.exists())

    def test_types_pick_the_top_folder(self):
        for name in ("a.pdf", "b.docx", "c.py", "d.dmg", "e.zip", "f.mp3", "g.xyz"):
            self.add(name)
        self.organizer("run")
        top = sorted(p.name for p in (self.home / "Organized").iterdir())
        self.assertEqual(top, ["Apps", "Code", "Documents", "Files", "Music", "PDFs", "Zips"])

    def test_rule_can_name_a_folder(self):
        FakeOllama.extra = {"leave_alone": False, "folder": "Taxes", "branch": "None"}
        self.organizer("tell", "put receipts in a folder called Taxes")
        self.add("receipt.pdf")
        self.organizer("run")
        self.assertEqual(len(list((self.home / "Organized/Taxes").iterdir())), 1)
        self.assertIn("put receipts in", FakeOllama.asked[0]["prompt"])

    def test_ai_cannot_invent_folders(self):
        FakeOllama.extra = {"leave_alone": False, "folder": "Banana", "branch": "../Up"}
        self.organizer("tell", "keep names short")
        self.add("a.pdf")
        self.organizer("run")
        self.assertEqual(len(list((self.home / "Organized/PDFs").glob("*.pdf"))), 1)

    def test_rule_can_leave_files_alone(self):
        FakeOllama.extra = {"leave_alone": True, "folder": ""}
        self.organizer("tell", "leave zip files alone")
        path = self.add("a.zip")
        self.organizer("run")
        self.assertTrue(path.exists())

    def test_chat(self):
        path = self.add("a.txt")
        out = self.organizer("chat", typed="keep names short\nrules\npreview\norganise\nforget 1\nrules\nquit\n")
        self.assertIn("1. keep names short", out)
        self.assertIn("PREVIEW", out)
        self.assertIn("Rules need a few words", out)
        self.assertIn("No rules yet", out)
        self.assertTrue(path.exists())

    # updates: an installed copy that reads its "GitHub" from a local file
    def install(self, latest):
        code = (ROOT / "organizer.py").read_text()
        github = self.home / "Library/github.py"
        github.write_text(latest(code))
        start = code.index('UPDATE_URL = "')
        end = code.index("\n", start)
        installed = self.app / "organizer.py"
        installed.write_text(code[:start] + f'UPDATE_URL = "{github.as_uri()}"' + code[end:])
        return installed

    @staticmethod
    def as_version(code, version):
        start = code.index('VERSION = "')
        return code[:start] + f'VERSION = "{version}"' + code[code.index('"', start + 11) + 1:]

    def test_auto_update(self):
        installed = self.install(lambda code: self.as_version(code, "99.0.0"))
        self.config(min_age_seconds=0)
        self.organizer("run", "--auto", script=installed)
        self.assertEqual(self.organizer("version", script=installed).strip(), "99.0.0")
        self.assertTrue((self.app / "organizer.previous.py").exists())

    def test_checks_only_every_seven_days(self):
        installed = self.install(lambda code: self.as_version(code, "99.0.0"))
        self.config(min_age_seconds=0)
        day = 86400
        state = self.app / "state.json"
        state.write_text(json.dumps({"last_check": time.time() - 6 * day}))
        self.organizer("run", "--auto", script=installed)
        self.assertNotEqual(self.organizer("version", script=installed).strip(), "99.0.0")
        state.write_text(json.dumps({"last_check": time.time() - 8 * day}))
        self.organizer("run", "--auto", script=installed)
        self.assertEqual(self.organizer("version", script=installed).strip(), "99.0.0")

    def test_broken_update_is_not_installed(self):
        installed = self.install(lambda code: self.as_version(code, "99.0.0") + "\nthis is not python\n")
        before = installed.read_text()
        self.organizer("update", script=installed)
        self.assertEqual(installed.read_text(), before)
        self.assertFalse((self.app / "organizer.new.py").exists())


if __name__ == "__main__":
    unittest.main()
