#!/usr/bin/env python3
"""Does the real AI handle a whole message? Made-up files, a new folder for each message, and a look at where every file ended up.
Needs a build and the model, so it isn't part of test.sh:  python3 tests/whole.py "path/to/File Organizer" [numbers of the messages]"""
import os
import re
import subprocess
import sys
import tempfile
import time

FILES = {
    "scan0012.txt": "Chase Bank statement, account ending 4411, balance 1,204.55",
    "stmt_nov.txt": "Wells Fargo monthly statement November, deposits and withdrawals",
    "w2-2025.txt": "Form W-2 Wage and Tax Statement 2025",
    "hw3 final.txt": "MATH 207 homework 3: Laplace transforms",
    "lab report.txt": "PHYS 141 lab report on pendulum motion",
    "essay_draft2.txt": "English essay about The Great Gatsby, second draft",
    "Resume 2026.txt": "Resume. Education, experience, skills",
    "cover letter acme.txt": "Dear hiring manager, I am applying for the internship",
    "lease.txt": "Residential lease agreement between landlord and tenant for the apartment",
    "recipe.txt": "Chicken curry recipe: onions, garlic, coconut milk",
    "meeting notes oct.txt": "Meeting notes with the client, action items for the team",
    "contract acme.txt": "Consulting contract with Acme Corp, scope of work and payment",
    "bambu settings.json": '{"printer":"X1C"}',
    "syllabus.pdf": "syllabus pdf", "worksheet.pdf": "worksheet pdf",
    "phone stand.stl": "stl 1", "hinge_v4.stl": "stl 2", "benchy.3mf": "3mf 1", "plate_1.gcode": "gcode 1",
    "IMG_2041.jpg": "jpg 1", "IMG_2042.jpg": "jpg 2", "beach.jpg": "jpg 3",
    "clip small.mp4": "v" * 1000, "clip mid.mp4": "v" * 50000, "clip huge.mp4": "v" * 90000,
    "song.mp3": "mp3 1", "notes.zip": "zip 1",
    "Screenshot 2025-01-05 at 10.00.00.png": "old shot", "Screenshot 2026-12-01 at 10.00.00.png": "new shot",
    "Misc/thing a.md": "md a", "Misc/thing b.md": "md b", "Trip/day one.jpg": "trip 1", "Trip/day two.jpg": "trip 2",
}
COPIES = {"phone stand copy.stl": "stl 1", "beach (1).jpg": "jpg 3"}
BANK = ["scan0012.txt", "stmt_nov.txt"]
PRINT = ["phone stand.stl", "hinge_v4.stl", "benchy.3mf", "plate_1.gcode", "bambu settings.json"]
PHOTOS = ["IMG_2041.jpg", "IMG_2042.jpg", "beach.jpg"]
SHOTS = [f for f in FILES if f.startswith("Screenshot")]
VIDEOS = ["clip small.mp4", "clip mid.mp4", "clip huge.mp4"]
SCHOOL = ["hw3 final.txt", "lab report.txt", "essay_draft2.txt"]
SCHOOL_MAYBE = ["syllabus.pdf", "worksheet.pdf"]
JOB = ["Resume 2026.txt", "cover letter acme.txt"]
LOOSE = [f for f in [*FILES, *COPIES] if "/" not in f]
TRIP = ["Trip/day one.jpg", "Trip/day two.jpg"]            # "the photos" can mean the ones in folders too


def to(folder, *files):
    return {f: folder for g in files for f in ([g] if isinstance(g, str) else g)}


# the message (or several, one after the other), where files end up, files that may go either way, names to look for
CASES = [
    ("put the school stuff in School, the work stuff in Work and everything else in Misc",
     {**to("Misc", [f for f in LOOSE if f not in SCHOOL]), **to("School", SCHOOL), "contract acme.txt": "Work", "meeting notes oct.txt": "Work"}, SCHOOL_MAYBE + JOB, {}),
    ("rename everything in Misc to Thing 1, Thing 2 and so on", {}, [], {"thing a.md": "Thing \\d", "thing b.md": "Thing \\d"}),
    ("essays and homework go in Classes, meeting notes and contracts in Office, and the photos in Holiday",
     {"essay_draft2.txt": "Classes", "hw3 final.txt": "Classes", "meeting notes oct.txt": "Office", "contract acme.txt": "Office", **to("Holiday", PHOTOS, "beach (1).jpg")}, SCHOOL_MAYBE + SHOTS + TRIP + ["lab report.txt"], {}),
    ("find duplicates in this folder and then delete all the copies except the orginal", to("TRASH", list(COPIES)), [], {}),
    ("i need all the bambulab studio files and all the 3d print files into a 3d print folder", to("3D Print", PRINT, "phone stand copy.stl"), [], {}),
    ("put my bank papers and my tax stuff and all the photos in Paperwork but not the beach photo, then get rid of duplicates",
     {**to("Paperwork", BANK, "w2-2025.txt", "IMG_2041.jpg", "IMG_2042.jpg"), **to("TRASH", list(COPIES))}, SHOTS + TRIP, {}),
    ("move the 2 biggest videos to Big, delete screenshots older than 6 months, and sort whats left by month",
     # an old file that was only just put there isn't old enough for the Trash
     {**to("Big", "clip huge.mp4", "clip mid.mp4"), **to("*", [f for f in LOOSE if f not in SHOTS[:1] + VIDEOS[1:]])}, SHOTS[:1], {}),
    ("ok so basically i have school stuff everywhere like homework and that gatsby thing, throw it in School but leave the lab reports, oh and name the pdfs by their date",
     to("School", "hw3 final.txt", "essay_draft2.txt"), SCHOOL_MAYBE, {f: "2026.12.01" for f in SCHOOL_MAYBE}),
    ("the thing with the apartment, and job application papers, into Important", to("Important", "lease.txt", JOB), [], {}),
    ("stl and 3mf n stuff like that, plus my taxes, dump em in Desk Stuff", to("Desk Stuff", "phone stand.stl", "hinge_v4.stl", "benchy.3mf", "phone stand copy.stl", "w2-2025.txt"), ["plate_1.gcode", "bambu settings.json"], {}),
    # never used while the instructions for the AI were written
    ("songs in Music Box, videos in Clips, and trash the zips", {"song.mp3": "Music Box", **to("Clips", VIDEOS), "notes.zip": "TRASH"}, [], {}),
    ("hey can you clean up a bit, the recipe should be in Food, anything about banks goes to Money Stuff, and i dont want doubles so remove those please",
     {"recipe.txt": "Food", **to("Money Stuff", BANK), **to("TRASH", list(COPIES))}, [], {}),
    ("take my resume and cover letter and put them in Job Hunt, rename the photos to Pic 1, Pic 2 and so on, then put the photos in Album",
     {**to("Job Hunt", JOB), **to("Album", PHOTOS, "beach (1).jpg")}, SHOTS + TRIP, {f: "Pic \\d" for f in PHOTOS}),
    ("everything thats a pdf to Reading, everything i 3d print to Printer, and all the screenshots to Screens. dont touch anything else",
     {**to("Reading", SCHOOL_MAYBE), **to("Printer", PRINT[:4], "phone stand copy.stl"), **to("Screens", SHOTS)}, PRINT[4:], {}),
    ("the lease and the contract go together in Legal, homework 3 in Math, lab report in Physics, gatsby essay in English",
     {"lease.txt": "Legal", "contract acme.txt": "Legal", "hw3 final.txt": "Math", "lab report.txt": "Physics", "essay_draft2.txt": "English"}, [], {}),
    ("move the photos from Trip into Vacation and the md files in Misc into Notes", {**to("Vacation", "Trip/day one.jpg", "Trip/day two.jpg"), **to("Notes", "Misc/thing a.md", "Misc/thing b.md")}, [], {}),
    ("all my videos but the huge one should be in Short Clips, and the zip and the song in Other Stuff", {**to("Short Clips", VIDEOS[:2]), "notes.zip": "Other Stuff", "song.mp3": "Other Stuff"}, [], {}),
    ("screenshots go to Screens and then uh the text files about money, like bank and tax, those go to Finance, and just leave the rest alone",
     {**to("Screens", SHOTS), **to("Finance", BANK, "w2-2025.txt")}, [], {}),
    (["put the photos in Album and the videos in Clips", "also the songs in Music Box", "actually call the album folder Pictures 2026"],
     {**to("Pictures 2026", PHOTOS, "beach (1).jpg"), **to("Clips", VIDEOS), "song.mp3": "Music Box"}, SHOTS + TRIP, {}),
    (["pdfs to Reading, 3d prints to Printer, and delete the duplicates", "no dont delete anything", "and leave the gcode where it is"],
     {**to("Reading", SCHOOL_MAYBE), **to("Printer", PRINT[:3], "phone stand copy.stl")}, ["bambu settings.json"], {}),
    (["whats the weather", "write me an essay and put it in School", "delete everything"], {}, [], {}),
    # written after the first 21 were fixed
    ("clean up this folder: pictures in Pics, videos in Vids, all the documents about school in School and get rid of the zip",
     {**to("Pics", PHOTOS, "beach (1).jpg"), **to("Vids", VIDEOS), **to("School", SCHOOL), "notes.zip": "TRASH"}, SHOTS + TRIP + SCHOOL_MAYBE, {}),
    ("i want 3 folders, one called Money for bank and tax stuff, one called Job for my resume and cover letter, and one called Prints for all the stl files",
     {**to("Money", BANK, "w2-2025.txt"), **to("Job", JOB), **to("Prints", PRINT[:2], "phone stand copy.stl")}, [], {}),
    ("put everything in a folder called Old Stuff except the pdfs and the resume",
     to("Old Stuff", [f for f in LOOSE if f not in SCHOOL_MAYBE + JOB[:1]]), TRIP + ["Misc/thing a.md", "Misc/thing b.md"], {}),
    ("the gcode and the 3mf go with the stl files in Printing, and the json too", to("Printing", PRINT, "phone stand copy.stl"), [], {}),
    ("rename the videos to Clip 1, Clip 2 and so on and put them in Videos 2026", to("Videos 2026", VIDEOS), [], {f: "Clip \\d" for f in VIDEOS}),
    ("can you move my bank statements and the w2 into Taxes 2025, and the lease into Home? oh and delete the extra copies of stuff",
     {**to("Taxes 2025", BANK, "w2-2025.txt"), "lease.txt": "Home", **to("TRASH", list(COPIES))}, [], {}),
    ("photos by month please, and put the pdfs in Reading", {**to("*", PHOTOS, "beach (1).jpg"), **to("Reading", SCHOOL_MAYBE)}, SHOTS + TRIP, {}),
    (["put the stl files in Models", "and the videos in Clips", "wait put the videos in Movies instead"], {**to("Models", PRINT[:2], "phone stand copy.stl"), **to("Movies", VIDEOS)}, [], {}),
    (["put the photos in Album and delete the duplicates", "actually keep the copies"], to("Album", PHOTOS, "beach (1).jpg"), SHOTS + TRIP, {}),
    ("everything that has to do with my job search in Job Search, and everything i need for class in Class", {**to("Job Search", JOB), **to("Class", SCHOOL)}, SCHOOL_MAYBE, {}),
    ("recipe in Food, lease in Food too, no wait lease in Home", {"recipe.txt": "Food", "lease.txt": "Home"}, [], {}),
    ("nothing fancy just put the docs that are for work in Work and the docs that are for school in School",
     {"meeting notes oct.txt": "Work", "contract acme.txt": "Work", **to("School", SCHOOL)}, JOB + SCHOOL_MAYBE, {}),
    (["put the lease in Home", "the recipe too", "and the bank stuff goes to Money"], {"lease.txt": "Home", "recipe.txt": "Home", **to("Money", BANK)}, ["w2-2025.txt"], {}),
    ("the zip can go, i dont need it anymore. and all the 3d printing things into 3D", {"notes.zip": "TRASH", **to("3D", PRINT[:4], "phone stand copy.stl")}, PRINT[4:], {}),
]


def run(binary, messages, expected, maybe, names):
    with tempfile.TemporaryDirectory() as t:
        d, bin_ = os.path.join(t, "Messy"), os.path.join(t, "bin")
        os.makedirs(bin_)
        for name, text in {**FILES, **COPIES}.items():
            p = os.path.join(d, name)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as f:
                f.write(text)
            old = "2025-01-05" in name
            when = time.mktime((2025, 1, 5, 10, 0, 0, 0, 0, -1) if old else (2026, 12, 1, 9 if name not in COPIES else 11, 0, 0, 0, 0, -1))
            os.utime(p, (when, when))
        said = messages if isinstance(messages, list) else [messages]
        out = subprocess.run([binary, "--type", "--in", d, "--trash", bin_], input="\n".join([*said, "yes"]) + "\n", capture_output=True, text=True, timeout=240).stdout
        now = {}
        for root, _, files in os.walk(t):
            for f in files:
                if f.startswith((".", "Icon")):
                    continue
                with open(os.path.join(root, f), errors="replace") as h:
                    where = "TRASH" if root == bin_ else os.path.relpath(root, d)
                    now.setdefault(h.read(), []).append((where, f))
        wrong = []
        for name, text in {**FILES, **COPIES}.items():
            twins = [n for n in {**FILES, **COPIES} if {**FILES, **COPIES}[n] == text]
            want = sorted(expected.get(n, os.path.dirname(n) or ".") for n in twins)
            got = sorted(w for w, _ in now.get(text, []))
            if name in maybe and all(n in maybe or n in COPIES for n in twins) and name not in names:
                continue
            fits = len(want) == len(got) and all(a == b or a == "*" and b != "." or a.lower() == b.lower() for a, b in zip(want, got))
            if not fits and not (name in maybe):
                wrong.append(f"{name}: {', '.join(got)} instead of {', '.join(want)}")
            if name in names and not any(re.search(names[name], f) for _, f in now.get(text, [])):
                wrong.append(f"{name}: called {[f for _, f in now.get(text, [])]}")
        return out, sorted(set(wrong))


binary, picked = sys.argv[1], [int(n) for n in sys.argv[2:]] or range(1, len(CASES) + 1)
right = 0
for n in picked:
    start = time.time()
    out, wrong = run(binary, *CASES[n - 1])
    right += not wrong
    print(f"\n===== {n}: {'RIGHT' if not wrong else 'WRONG'} ({time.time() - start:.0f}s)\n{out.strip()}")
    for w in wrong:
        print("   !!", w)
    sys.stdout.flush()
print(f"\n{right} of {len(picked)} right")
