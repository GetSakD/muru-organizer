#!/bin/bash
# Runs the built app on a throwaway folder and checks where everything ends up.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/dist/File Organizer.app/Contents/MacOS/FileOrganizer"
T="$(mktemp -d "$HOME/file-organizer-test.XXXXXX")"   # not /var: macOS gives that path two names
export ASKED="$T/asked"; touch "$ASKED"               # every file the AI was asked about
python3 tests/fake_ollama.py & FAKE=$!
trap 'kill $FAKE; rm -rf "$T"' EXIT
sleep 1
defaults write com.murusak.fileorganizer courses "MATH 207 Differential Equations"

asked() { sort -u "$ASKED" | paste -sd, -; : > "$ASKED"; }
list() { (cd "$T/d" && find . -type f ! -name '.*' ! -name $'Icon\r' | sort); }
has() { if ! list | grep -qxF "./$1"; then echo "MISSING: $1"; list; exit 1; fi; echo "ok: $1"; }
hasnt() { if [ -e "$T/d/$1" ]; then echo "SHOULD BE GONE: $1"; list; exit 1; fi; echo "ok, not there: $1"; }
clean() { "$BIN" --clean "$T/d" --ollama fake "$@"; }
age() { find "$T/d" -exec touch -t 202612010900 {} +; }
fresh() { rm -rf "$T/d"; mkdir -p "$T/d"; }

echo "== types, branches, classes, whole projects"
fresh; cd "$T/d"
echo "Chase statement" > scan001.txt; echo "Laplace transform" > ws.md; echo "mystery" > untitled.txt
echo "invented" > trip.txt; echo x > "Blender 4.dmg"; echo x > song.zip
mkdir -p site/src "My Notes"; echo '{}' > site/package.json; echo hi > site/src/a.js; echo "Chase statement two" > "My Notes/image2.txt"
cd - >/dev/null; age; before="$(list)"
clean
has "Documents/Money/Chase Bank Statement 2026-12-01.txt"
has "Documents/Money/Chase Bank Statement 2026-12-01 2.txt"
has "Code/Personal/site/package.json"
has "Code/Personal/site/src/a.js"
has "Zips/Song 2026-12-01.zip"
hasnt "Banana"; hasnt "My Notes"
list | grep -q "^./Documents/MATH 207 Differential Equations/" || { echo "class branch missing"; list; exit 1; }
list | grep -q "^./Apps/Blender 4 " || { echo "installer missing"; list; exit 1; }

echo "== a second cleanup changes nothing"
after="$(list)"; clean | grep "already tidy"; [ "$(list)" = "$after" ]

echo "== undo puts everything back"
"$BIN" --undo; [ "$(list)" = "$before" ] || { list; exit 1; }

echo "== after an undo it still knows every file"
: > "$ASKED"; clean; [ "$(list)" = "$after" ] || { list; exit 1; }
[ -z "$(asked)" ] || { echo "it asked the AI again"; exit 1; }

echo "== it knows files that were renamed or dragged away by hand, and reads only new and edited ones"
clean --redo | grep "already tidy"; [ "$(list)" = "$after" ] || { list; exit 1; }
mkdir "$T/d/mine"; mv "$T/d/Documents/Money/Chase Bank Statement 2026-12-01.txt" "$T/d/mine/image3.txt"
f="$(list | grep "/Laplace Worksheet")"; mv "$T/d/$f" "$T/d/ws.md"; echo "and more" >> "$T/d/ws.md"
echo "Chase statement three" > "$T/d/image4.txt"; touch -t 202612010900 "$T/d/image4.txt" "$T/d/ws.md"
clean; got="$(asked)"; [ "$got" = "image4.txt,ws.md" ] || { echo "asked about: $got"; exit 1; }
has "Documents/Money/Chase Bank Statement 2026-12-01.txt"; has "Documents/Money/Chase Bank Statement 2026-12-01 3.txt"

echo "== numbered folders from the old version are opened up"
fresh; mkdir -p "$T/d/40-49 Life Admin/42 Money and Bills/42.01 Bank" "$T/d/20-29 Creative/21 Photo Shoots/21.03 Beach Shoot" "$T/d/90-99 Archive/91 Backups" "$T/d/10-19 My Own"
echo "Chase statement" > "$T/d/40-49 Life Admin/42 Money and Bills/42.01 Bank/scan1.txt"
for i in $(seq 1 13); do echo x > "$T/d/20-29 Creative/21 Photo Shoots/21.03 Beach Shoot/IMG_$i.jpg"; done
echo x > "$T/d/90-99 Archive/91 Backups/old stuff.zip"; echo map > "$T/d/00.00 Folder Map.md"
age; before="$(list)"; clean
has "Documents/Money/Chase Bank Statement 2026-12-01.txt"
has "Photos/Personal/Beach Shoot/IMG_1.jpg"
has "Zips/Old Stuff 2026-12-01.zip"
hasnt "40-49 Life Admin"; hasnt "20-29 Creative"; hasnt "90-99 Archive"; hasnt "00.00 Folder Map.md"
"$BIN" --undo; [ "$(list)" = "$(echo "$before" | grep -v 'Folder Map')" ] || { list; exit 1; }

echo "== rules"
fresh; echo "Chase statement" > "$T/d/scan1.txt"; echo x > "$T/d/holiday.zip"; age
clean --rule "put bank statements in a folder called Taxes" --rule "leave zip files alone"
has "Taxes/Chase Bank Statement 2026-12-01.txt"; has "holiday.zip"

echo "== files that a rule leaves alone stay, whatever the AI thinks"
fresh; for n in a b c; do echo $n > "$T/d/$n trip.zip"; echo $n > "$T/d/doc $n.pdf"; done; echo "Chase statement" > "$T/d/scan1.txt"; age
clean --rule "Never touch my zip files." --rule "ignore pdfs" --rule "leave the garden stuff alone"
has "a trip.zip"; has "b trip.zip"; has "c trip.zip"; has "doc a.pdf"; hasnt "scan1.txt"
clean --rule "leave zip files alone" --ask "put the zip files in a folder called Old"; hasnt "a trip.zip"

echo "== when the AI picks every file, it's asked again"
fresh; for n in 1 2 3 4 5 6 7; do echo "Laplace transform $n" > "$T/d/scan00$n.txt"; done; age
clean --ask "put the ones about scuba diving in a folder called Sea" | grep "I didn't find any"; hasnt "Sea"
clean --ask "put the ones about laplace in a folder called Sums"; [ "$(find "$T/d/Sums" -type f | wc -l)" -eq 7 ] || { list; exit 1; }

echo "== exact copies are looked at once"
fresh; for n in scan1 scan2 "scan2 (1)"; do echo "Chase statement" > "$T/d/$n.txt"; done; echo "nothing special" > "$T/d/scan9.txt"; age; : > "$ASKED"; clean
[ "$(grep -c scan "$ASKED")" = 2 ] || { echo "it looked at the copies too:"; cat "$ASKED"; exit 1; }
[ "$(find "$T/d/Documents/Money" -name 'Chase*' | wc -l)" -eq 3 ] || { find "$T/d"; exit 1; }

echo "== an answer in pieces and without numbers is read the first time"
fresh; for n in scan1 scan2 scan3; do echo "Chase statement split $n" > "$T/d/$n.txt"; done; echo "mystery split" > "$T/d/scan4.txt"; age; : > "$ASKED"; clean
[ "$(wc -l < "$ASKED")" -eq 4 ] || { echo "it asked again:"; cat "$ASKED"; exit 1; }
[ "$(find "$T/d/Documents/Money" -name 'Chase*' | wc -l)" -eq 3 ] || { find "$T/d"; exit 1; }

fresh; for n in scan1 scan2 scan3; do echo "Chase statement in lines $n" > "$T/d/$n.txt"; done; age; : > "$ASKED"; clean
[ "$(wc -l < "$ASKED")" -eq 3 ] && [ "$(find "$T/d/Documents/Money" -name 'Chase*' | wc -l)" -eq 3 ] || { cat "$ASKED"; find "$T/d"; exit 1; }

echo "== a new rule is applied from memory, and an old set of rules is remembered"
fresh; echo "Chase statement" > "$T/d/scan1.txt"; echo x > "$T/d/holiday.zip"; age; clean; has "Documents/Money/Chase Bank Statement 2026-12-01.txt"
"$BIN" --undo; : > "$ASKED"
clean --rule "put bank statements in a folder called Taxes"; has "Taxes/Chase Bank Statement 2026-12-01.txt"
"$BIN" --undo; : > "$ASKED"; clean; has "Documents/Money/Chase Bank Statement 2026-12-01.txt"
[ -z "$(asked)" ] || { echo "it asked the AI again"; exit 1; }

echo "== when a rule comes or goes, the AI only looks again at the files it could be about"
fresh; echo "Chase statement" > "$T/d/scan1.txt"; for i in 1 2 3; do echo "nothing special $i" > "$T/d/scan1$i.txt"; done; age; clean; "$BIN" --undo; : > "$ASKED"
clean --rule "put bank statements in a folder called Money Stuff"; "$BIN" --undo
[ "$(asked)" = "scan1.txt" ] || { echo "it asked about more"; exit 1; }
sed -i.bak "s/\"[0-9a-f]\{12\}\":{/\"000000000000\":{/g" "$HOME/Applications/File Organizer/Data/memory.json"      # as if every answer came from other rules
clean; [ -z "$(asked)" ] || { echo "it asked the AI again"; exit 1; }

echo "== it understands requests"
cut -d= -f1 tests/requests.txt | sed 's/ *$//' | "$BIN" --explain > "$T/read"; diff tests/requests.txt "$T/read"; echo "ok: $(wc -l < tests/requests.txt) requests"

echo "== a typed request only touches what it asks for"
fresh; mkdir "$T/d/Trip"; echo "Chase statement" > "$T/d/scan1.txt"; echo "Laplace transform" > "$T/d/ws.md"; echo x > "$T/d/holiday.zip"; echo x > "$T/d/IMG_1.jpg"
echo "Chase statement" > "$T/d/Trip/a1.txt"; echo x > "$T/d/Trip/IMG_2.jpg"; age
clean --ask "organize the photos in my Trip folder"; has "Trip/Photos/Personal/Clear Title 2026-12-01.jpg"; has "Trip/a1.txt"; has "IMG_1.jpg"; has "scan1.txt"
clean --ask "put bank statements in a folder called Taxes"
has "Taxes/Chase Bank Statement 2026-12-01.txt"; has "Taxes/Chase Bank Statement 2026-12-01 2.txt"; has "ws.md"; has "holiday.zip"; has "IMG_1.jpg"
clean --ask "organize my school stuff" | grep "ws.md"; hasnt "ws.md"; has "holiday.zip"
clean --ask "organize the zip files from today" | grep "I didn't find any"; clean --ask "organize unicorns" | grep "I didn't find any"
clean --ask "organize everything except zips"; has "holiday.zip"; hasnt "IMG_1.jpg"

echo "== kinds of files by their ending, together in one folder, keeping their names and without the AI"
fresh; mkdir "$T/d/old"; echo x > "$T/d/bracket v2.stl"; echo x > "$T/d/old/part_7.STL"; echo x > "$T/d/hinge.obj"; echo "Chase statement" > "$T/d/scan1.txt"; age; : > "$ASKED"
clean --ask "stl files and group them all together nothing else leave evrything else untouched"
has "STL Files/bracket v2.stl"; has "STL Files/part_7.STL"; has "hinge.obj"; has "scan1.txt"; [ -z "$(asked)" ] || { echo "it asked the AI"; exit 1; }
"$BIN" --undo; has "bracket v2.stl"; has "old/part_7.STL"
clean --ask "put the stl and obj files in a folder called Prints and leave the rest alone"
has "Prints/Bracket v2 2026-12-01.stl"; list | grep -q "^./Prints/Hinge.*obj$" || { list; exit 1; }; has "scan1.txt"

echo "== sizes, the newest ones, and dates to leave out"
fresh; for i in 1 2 3; do echo "Laplace $i" > "$T/d/ws$i.md"; done; age; touch -t 202611010900 "$T/d/ws1.md"; touch -t 202612050900 "$T/d/ws3.md"; head -c 2000000 /dev/zero > "$T/d/movie.dat"; touch -t 202612010900 "$T/d/movie.dat"
clean --ask "put the 2 newest documents in a folder called New and keep the names"; has "ws1.md"; has "New/ws2.md"; has "New/ws3.md"; has "movie.dat"; "$BIN" --undo
clean --ask "put everything bigger than 1 mb in a folder called Big and keep the names"; has "Big/movie.dat"; has "ws1.md"; "$BIN" --undo

echo "== by month, only better names, and only the files that aren't in folders"
fresh; mkdir "$T/d/keep"; echo x > "$T/d/IMG_1.jpg"; echo x > "$T/d/IMG_2.jpg"; echo x > "$T/d/keep/IMG_3.jpg"; age; touch -t 202511020900 "$T/d/IMG_2.jpg"
clean --ask "sort the photos by month, keep the names, but leave the folders alone"; has "Photos/December 2026/IMG_1.jpg"; has "Photos/November 2025/IMG_2.jpg"; has "keep/IMG_3.jpg"; "$BIN" --undo
clean --ask "sort the photos by year"; list | grep -q "^./Photos/2025/" || { list; exit 1; }; "$BIN" --undo
clean --ask "give the photos better names"; has "Clear Title 2026-12-01.jpg"; has "Clear Title 2025-11-02.jpg"; has "keep/Clear Title 2026-12-01.jpg"; hasnt "Photos"

echo "== one folder per type, even next to someone's own PDF folder"
fresh; mkdir "$T/d/PDF"; echo "Chase statement" > "$T/d/PDF/scan1.pdf"; echo "Laplace transform" > "$T/d/PDF/ws.pdf"; echo "Chase statement" > "$T/d/scan2.pdf"; echo x > "$T/d/Final Guide.docx.pdf"; echo "Chase statement" > "$T/d/3f2b9c1a-77d0-4e1b-9f00-aa12bbccdd56.pdf"; age
clean --rule "organize the pdf in my downloads" --ask "organize the pdf"
has "PDFs/Money/Chase Bank Statement 2026-12-01.pdf"; has "PDFs/Money/Chase Bank Statement 2026-12-01 3.pdf"; has "PDFs/Personal/Final Guide 2026-12-01.pdf"
[ "$(ls "$T/d")" = "PDFs" ] || { list; exit 1; }
python3 - "$T/d/PDF" <<'PY'
import os, subprocess, sys                          # what 3.3 left behind: a PDF folder marked as sorted
d = sys.argv[1]; os.mkdir(d); open(d + "/scan3.pdf", "w").write("Chase statement")
if sys.platform == "darwin": subprocess.run(["xattr", "-w", "com.fileorganizer.folder", "1", d], check=True)
else: os.setxattr(d, "user.com.fileorganizer.folder", b"1")
PY
age; clean; has "PDFs/Money/Chase Bank Statement 2026-12-01 4.pdf"; [ "$(ls "$T/d")" = "PDFs" ] || { list; exit 1; }

echo "== clear signs beat the AI, versions stay together, and dragging a file to another category teaches it"
fresh; cd "$T/d"
echo "the AI says Personal" | tee "CHEM 142 Worksheet 3.txt" "W-2 Wages 2025.txt" "Resume Summer Camp.txt" "Rocket Notes.txt" >/dev/null
cd - >/dev/null; age; clean
has "Documents/School/CHEM 142 Worksheet 3 2026-12-01.txt"; has "Documents/Money/W-2 Wages 2025 2026-12-01.txt"; has "Documents/Work/Resume Summer Camp 2026-12-01.txt"
has "Documents/Personal/Rocket Notes 2026-12-01.txt"
mkdir -p "$T/d/Documents/Projects"; mv "$T/d/Documents/Personal/Rocket Notes 2026-12-01.txt" "$T/d/Documents/Projects/"
echo "more" > "$T/d/Rocket Notes (2).txt"; echo "even more" > "$T/d/Rocket Notes final.txt"; touch -t 202612010900 "$T/d/"Rocket*; clean
has "Documents/Projects/Rocket Notes 2 2026-12-01.txt"; has "Documents/Projects/Rocket Notes Final 2026-12-01.txt"
clean --redo | grep "already tidy"; clean --ask "organize the documents" | grep "already in the right place"

echo "== a file with a good name isn't opened, unless the name isn't enough"
fresh; cd "$T/d"
for n in "Biology Lecture Notes" "Garden Party Guests" "Secret Plan Alpha" "Topic of Some Essay" "Water Bill March 4821734" scan0001; do echo "Chase statement: $n" > "$n.txt"; done
for i in 1 2 3 4; do echo "Chase statement $i" > "Garden Walk $i.txt"; done
cd - >/dev/null; age; : > "$ASKED"; clean
has "Documents/School/Biology Lecture Notes 2026-12-01.txt"; has "Documents/Work/Garden Party Guests 2026-12-01.txt"; has "Documents/Work/Garden Walk 3 2026-12-01.txt"
has "Documents/Money/Secret Plan Alpha 2026-12-01.txt"; has "Documents/Money/Topic of Some Essay 2026-12-01.txt"      # a guess isn't enough
got="$(asked)"; [ "$got" = "Secret Plan Alpha.txt,Topic of Some Essay.txt,Water Bill March 4821734.txt,name of Documents: Garden Party Guests,name of Documents: Garden Walk 1,name of Documents: Secret Plan Alpha,name of Documents: Topic of Some Essay,scan0001.txt" ] || { echo "asked about: $got"; exit 1; }
"$BIN" --undo; clean --ask "put bank statements in a folder called Taxes" >/dev/null; asked | grep -q "Garden Party Guests.txt" || { echo "it didn't look inside"; exit 1; }

echo "== new files are made ready without moving them, and the cleanup doesn't ask again"
fresh; echo "Chase statement" > "$T/d/scan1.txt"; age; clean
echo "Chase statement" > "$T/d/scan2.txt"; echo hi > "$T/d/Garden Party Food.txt"; touch -t 202612010900 "$T/d/"*.txt; before="$(list)"; : > "$ASKED"
"$BIN" --prepare --ollama fake | grep "2 ready in d"; [ "$(list)" = "$before" ] || { list; exit 1; }
[ "$(asked)" = "name of Documents: Garden Party Food,scan2.txt" ] || exit 1
clean; [ -z "$(asked)" ] || { echo "it asked the AI again"; exit 1; }
has "Documents/Money/Chase Bank Statement 2026-12-01 2.txt"; has "Documents/Work/Garden Party Food 2026-12-01.txt"

echo "== downloads with the same empty name are read one by one"
fresh; for i in 1 2 3 4; do echo "nothing special $i" > "$T/d/download ($i).txt"; done; echo "Chase statement" > "$T/d/download (3).txt"; age
clean
has "Documents/Money/Chase Bank Statement 2026-12-01.txt"
[ "$(list | grep -c Chase)" = 1 ] || { list; exit 1; }

echo "== someone's own Photos folder is safe"
fresh; mkdir -p "$T/d/Photos"; for i in $(seq 1 13); do echo x > "$T/d/Photos/IMG_$i.jpg"; done; age; before="$(list)"
clean; [ "$(list)" = "$before" ] || { list; exit 1; }

echo "== a cleanup that was cut off can still be undone"
fresh; mkdir -p "$T/d/PDFs"; echo x > "$T/d/PDFs/New.pdf"; echo y > "$T/d/two.pdf"
H="$HOME/Applications/File Organizer/History"; mkdir -p "$H"
python3 - "$T/d" "$H/9999999999.json.moving" <<'PY'
import json, sys
d, log = sys.argv[1:]
def step(a, b): return json.dumps({"file": "9999999999.json", "date": 900000000, "folder": d, "createdFolders": [d + "/PDFs"],
                                   "moves": [{"from": f"{d}/{a}", "to": f"{d}/{b}"}], "undone": False})
# the first move happened, the second was only written down, the third line was cut off
open(log, "w").write(step("one.pdf", "PDFs/New.pdf") + "\n" + step("two.pdf", "PDFs/Two.pdf") + "\n" + step("three.pdf", "PDFs/Three.pdf")[:40])
PY
"$BIN" --undo; [ "$(list)" = "$(printf './one.pdf\n./two.pdf')" ] || { list; exit 1; }
rm -f "$H/9999999999.json"

echo "== a conversation asks where to look, takes changes, and moves nothing without a clear yes"
says() { echo "$got" | grep -qF -- "$1" || { echo "NOT SAID: $1"; echo "$got"; exit 1; }; echo "ok, said: $1"; }
D="$HOME/Desktop/Talking Files"; [ ! -e "$D" ] || { echo "$D is in the way"; exit 1; }
trap 'kill $FAKE; rm -rf "$T" "$D"' EXIT; mkdir -p "$D"
echo "Chase statement" > "$D/scan1.txt"; echo "hello" > "$D/Resume Old.txt"; echo "hello" > "$D/Garden Notes.txt"; touch -t 202612010900 "$D"/*; before="$(cd "$D" && ls)"
talk() { printf '%s\n' "$@" | "$BIN" --talk --ollama fake; }
got="$(talk "Can you organize the documents?" "the Talking Files folder" "yes" "how's the weather" "what's going to Money?" "why is the bank statement there" "yes, but not the resume" "who are you" "no wait" "stop")"
says "Which folder should I look in?"; says "You want me to organize the Documents in Talking Files. They'd be sorted by topic, unless you say together. Is that right?"; says "to Work. Should I go ahead?"; says "I only organize files"; says "1 file goes to Money: Chase Bank Statement."; says "because"
says "Resume Old stays where it is. That leaves 2. Should I go ahead?"; says "I haven't changed anything."; says "nothing was moved"
[ "$(cd "$D" && ls)" = "$before" ] || { echo "it moved files without a yes"; ls "$D"; exit 1; }
got="$(talk "organize the documents in my Talking Files folder" "Now." "stop")"; says "I won't."
if echo "$got" | grep -q "I'm looking"; then echo "it started without a yes"; exit 1; fi
got="$(talk "Um, organize the PDFs. In my Talking Files folder." "no, the documents" "that's right" "put the garden notes in Projects" "skip everything from my bank" "yes" "undo" "no" "bye")"
says "organize the PDFs in Talking Files."; says "organize the Documents in Talking Files."; says "goes to Projects, and I'll remember that."; says "Chase Bank Statement stays where it is"; says "Organized 2 items"; says "Should I put them back?"; says "I left everything where it is"
[ -f "$D/Documents/Projects/Garden Notes 2026-12-01.txt" ] && [ -f "$D/scan1.txt" ] && [ ! -e "$D/Resume Old.txt" ] || { find "$D"; exit 1; }
got="$(talk "organize the documents in my Talking Files folder" "together" "yes" "no" "stop")"; says "into a folder called Documents. Is that right?"; says "3 files go to Documents"
got="$(talk "organize the documents in my Talking Files folder" "yes" "cancel" "do the same for downloads" "no" "stop")"; says "organize the Documents in Downloads"
before2="$(cd "$D" && find . -type f | sort)"
got="$(talk "from my Talking Files folder put the pdfs in a folder called Pages and the documents in a folder called Papers" "yes" "yes" "stop")"; says "You want me to do 2 things. 1. PDFs in Talking Files, into a folder called Pages"; says "3 files go to Papers. This part has nothing to do: “PDFs in Talking Files, into a folder called Pages”. I didn't find any files like that. Should I go ahead?"
[ -d "$D/Papers" ] || { find "$D"; echo "$got"; exit 1; }
"$BIN" --undo; [ "$(cd "$D" && find . -type f | sort)" = "$before2" ] || { find "$D" -type f; exit 1; }
got="$(talk "always put receipts in Money" "no")"; says "I didn't add that rule."
got="$(talk "undo that" "yes please")"; says "Put back 2 items"; [ "$(cd "$D" && ls)" = "$before" ] || { ls "$D"; exit 1; }

echo "== typing goes straight to the plan, the AI reads the whole message, and it only organizes files"
echo solid > "$D/arm.stl"; echo x > "$D/Bambu settings.json"; echo Laplace > "$D/hw3.txt"; echo x > "$D/song.mp3"; touch -t 202612010900 "$D"/*; before="$(cd "$D" && ls)"
typed() { printf '%s\n' "$@" | "$BIN" --type --ollama fake --in "$D"; }
got="$(typed "i need all the bambulab studio files and all the 3d print files into a 3d print folder" "no")"
says "Bambu Studio files and 3D print files in Talking Files, into a folder called 3d print"; says "2 files go to 3D Print"
got="$(typed "the ones i make my little robots with and my bank papers should all sit in a folder called Robots" "oh and my homework belongs in there as well" "how's the weather" "yes")"
says "Bambu Studio files and 3D print files, and everything about “bank statements”, in Talking Files, into a folder called Robots"; says "3 files go to Robots"; says "“bank statements” or “laplace”"; says "4 files go to Robots"; says "I only organize files"
if echo "$got" | grep -qi "sunny"; then echo "it talked about something else"; exit 1; fi
[ "$(ls "$D")" = "$(printf 'Garden Notes.txt\nResume Old.txt\nRobots\nsong.mp3')" ] || { ls "$D"; echo "$got"; exit 1; }
got="$(typed "the thing with the apartment, and job application papers, into Important")"; says "“job application papers” or “apartment” in Talking Files, into a folder called Important"
got="$(typed "move those" "put the documents in a folder called Papers" "also the mp3 files")"; says "Which files do you mean"; says "4 files go to Papers"; says "MP3 files and Documents"; says "5 files go to Papers"
got="$(typed "put the documents in a folder called Papers" "skip the garden notes" "also the mp3 files" "also the garden notes" "what will happen to them")"; says "That leaves 3"; says "5 files go to Papers"
[ "$(echo "$got" | grep -c "4 files go to Papers")" = 2 ] || { echo "$got"; exit 1; }
got="$(typed "what can you do" "will you delete my stuff" "put the documents in a folder called Papers" "what are you going to move" "take out the garden notes")"; says "Tell me which files, and where"; says "I never delete files"; says "They are"; says "Garden Notes stays where it is"
got="$(typed "undo" "yes" "put those things over there" "the mp3 files" "cancel" "zip files")"; says "Which files do you mean?"; says "1 file goes to Music"; says "I dropped the plan"; says "I didn't find any files like that"
[ "$(cd "$D" && ls)" = "$before" ] || { ls "$D"; exit 1; }

echo "== copies go to the Trash after a typed yes, one of each stays, and nothing else goes"
cp "$D/arm.stl" "$D/arm copy.stl"; cp "$D/arm.stl" "$D/arm (1).stl"; echo Laplace2 > "$D/hw3 copy.txt"; rm "$D/song.mp3" "$D/Resume Old.txt"; touch -t 202612010900 "$D"/*; mkdir "$T/bin"
binned() { printf '%s\n' "$@" | "$BIN" --type --ollama fake --in "$D" --trash "$T/bin"; }
got="$(binned "find duplicates in this folder and then delete all the copies except the orginal" "no" "find the duplicates" "yes" "how's the weather")"
says "Looking for duplicates in Talking Files"; says "I found 2 extra copies"; says "Should I move the 2 ticked files to the Trash?"; says "nothing went to the Trash"; says "Tick what should go"
[ -z "$(ls "$T/bin")" ] || { echo "it moved files without a yes"; exit 1; }
if echo "$got" | grep -q "huge"; then echo "it looked for more than was asked"; echo "$got"; exit 1; fi
got="$(binned "delete all duplicates" "yes" "delete all duplicates")"; says "Moved 2 files"; says "There are no duplicates"
[ "$(ls "$T/bin")" = "$(printf 'arm (1).stl\narm copy.stl')" ] && [ -f "$D/arm.stl" ] && [ -f "$D/hw3 copy.txt" ] || { ls "$D" "$T/bin"; exit 1; }
cp "$D/arm.stl" "$D/arm copy.stl"; touch -t 202612010900 "$D"/*; rm -f "$T/bin/"*
got="$(printf '%s\n' "I need you to open the Talking Files folder and find all the duplicates and then delete all the duplicates but keep one copy of it." "Yes, that is right, but I needed to be specific." "no" "stop" | "$BIN" --talk --ollama fake --trash "$T/bin")"; says "in Talking Files. It's “arm copy.stl”."
says "look for duplicates in Talking Files"; says "move the extra copies to the Trash, so one of each stays. Is that right?"
if echo "$got" | grep -qE "huge|organize everything"; then echo "it wasn't specific"; echo "$got"; exit 1; fi
echo "== files they describe exactly can go to the Trash too, and only those"
rm "$D"/arm*; rm -f "$T/bin/"*; echo x > "$D/old.png"; echo x > "$D/new.png"; echo y > "$D/old.jpg"; touch -t 202501010900 "$D"/*.png "$D/old.jpg"; before="$(cd "$D" && ls)"
got="$(binned "delete the png files" "no" "delete photos about the beach" "delete everything")"; says "I found 2 files"; says "nothing went to the Trash"; says "won't put them in the Trash"; says "say exactly which ones"
[ "$(cd "$D" && ls)" = "$before" ] || { ls "$D"; exit 1; }
got="$(binned "delete png files smaller than 1 mb with old in the name, then put the text files in a folder called Notes" "yes")"; says "This is what I understood:"; says "1 file goes to the Trash: old.png."; says "to Notes"; says "Moved 1 file"
[ "$(ls "$T/bin")" = old.png ] && [ -f "$D/new.png" ] && [ -f "$D/old.jpg" ] || { ls "$D" "$T/bin"; exit 1; }

echo "== the copy that stays is the one they want"
rm -f "$T/bin/"*; mkdir "$D/Keep"; echo same > "$D/a.md"; echo same > "$D/Keep/a copy.md"; touch -t 202501010900 "$D/a.md" "$D/Keep/a copy.md"
got="$(binned "delete the duplicate md files but keep the one in the Keep folder" "yes")"; says "the one in Keep"; says "Moved 1 file"
[ -f "$D/Keep/a copy.md" ] && [ ! -e "$D/a.md" ] || { ls -R "$D"; exit 1; }

echo "== a folder that is there is where they mean, without the word folder"
mkdir "$D/Misc"; mv "$D/Keep/a copy.md" "$D/Misc/"
got="$(binned "find duplicates in Keep" "delete the md files in Misc" "no" "find duplicates in Purple" "rename everything in Misc to Thing 1, Thing 2 and so on" "yes")"; says "duplicates in Keep"; says "MD files in Misc. Should I move the 1 ticked"; says "couldn't find a folder called Purple"; says "a copy.md becomes Thing 1.md"
[ -f "$D/Misc/Thing 1.md" ] && [ -f "$D/new.png" ] || { ls -R "$D"; exit 1; }
got="$(binned "put school stuff in School, work stuff in Work and everything else in Misc")"; says "Everything about “school” in Talking Files, into a folder called School."

echo "== a part it can't do is said, and the rest is done"
got="$(binned "put the jpg files in a folder called Pics and then unzip the zips")"; says "I can't do this part: “unzip the zips”"; says "to Pics"
echo "== one message with everything in it is one plan and one yes"
rm -rf "$D"/*; rm -f "$T/bin/"*; for f in "Pasta Recipe.txt" lease.pdf ticket.pdf song.mp3 list.csv; do echo "$f" > "$D/$f"; done; cp "$D/lease.pdf" "$D/lease copy.pdf"; mkdir "$D/Old Stuff"; echo x > "$D/Old Stuff/keep.md"; touch -t 202501010900 "$D"/*.* "$D/Old Stuff/keep.md"; before="$(cd "$D" && find . -type f | sort)"
all="ok so toss the extra copies, that pasta thing goes in Kitchen, the pdfs in Papers and call them Paper 1, Paper 2 and so on, whatever is left in Misc"
got="$(binned "$all" "no")"; says "1. Duplicates in Talking Files, keeping one of each, to the Trash."; says "Everything else in Talking Files, into a folder called Misc."; says "2 files go to Misc, 2 to Papers and 1 to Kitchen."; says "1 file goes to the Trash: lease copy.pdf. One of each stays."
[ "$(cd "$D" && find . -type f | sort)" = "$before" ] && [ -z "$(ls "$T/bin")" ] || { echo "it moved files without a yes"; exit 1; }
got="$(binned "$all" "yes")"; says "Moved 1 file"
[ "$(cd "$D" && find . -type f | sort)" = "$(printf './Kitchen/Pasta Recipe 2025-01-01.txt\n./Misc/List 2025-01-01.csv\n./Misc/Song 2025-01-01.mp3\n./Old Stuff/keep.md\n./Papers/Paper 1.pdf\n./Papers/Paper 2.pdf')" ] && [ "$(ls "$T/bin")" = "lease copy.pdf" ] || { find "$D" -type f; echo "$got"; exit 1; }
"$BIN" --undo; [ "$(cd "$D" && find . -type f | sort)" = "$(echo "$before" | grep -v "lease copy")" ] || { find "$D" -type f; exit 1; }
got="$(binned "songs come first, mp3 files called Song 1, Song 2 and so on in Music Box, everything else in Misc" "yes")"; [ -f "$D/Music Box/Song 1.mp3" ] && [ "$(ls "$D/Misc" | wc -l)" -eq 4 ] || { find "$D"; echo "$got"; exit 1; }
"$BIN" --undo
echo "== a part it didn't get is said, and nobody has to notice it's missing"
got="$(binned "pdfs in Papers, text files in Notes, submarine blueprints in Dive" "no")"; says "I didn't get this part: “submarine blueprints in Dive”"; says "to Papers"
rm -rf "$T/bin"
rm -rf "$D"

echo "== exact names, the biggest ones, and several folders in one message"
fresh; for i in 1 2 3; do head -c $((i * 3000)) /dev/zero > "$T/d/v$i.mp4"; echo "p$i" > "$T/d/IMG_$i.jpg"; done; echo x > "$T/d/holiday.zip"; echo x > "$T/d/b.pdf"; age; : > "$ASKED"
clean --ask "move the 2 biggest videos into a folder called Big and keep the names"; has "Big/v3.mp4"; has "Big/v2.mp4"; has "v1.mp4"
clean --ask "rename all the photos to Beach 1, Beach 2 and so on"; has "Beach 1.jpg"; has "Beach 3.jpg"; hasnt "IMG_1.jpg"; has "v1.mp4"
clean --ask "put the date in front of the name of every photo"; has "2026-12-01 Beach 1.jpg"; has "holiday.zip"
clean --ask "replace Beach with Lake in the names of the photos"; has "2026-12-01 Lake 1.jpg"
[ -z "$(asked)" ] || { echo "it asked the AI for something that was said exactly"; exit 1; }
"$BIN" --undo; "$BIN" --undo; "$BIN" --undo; has "IMG_1.jpg"; has "IMG_3.jpg"

echo "== what can't be moved stays, the reason is given, and the rest still goes"
if [ "$(id -u)" != 0 ]; then
    fresh; mkdir "$T/d/ro"; echo "Chase statement" > "$T/d/scan1.txt"; echo "Laplace" > "$T/d/ro/ws.txt"; age; chmod 555 "$T/d/ro"
    clean | grep "1 item stayed where it was, because it's locked"; chmod 755 "$T/d/ro"; has "ro/ws.txt"; hasnt "Documents/School"
    "$BIN" --undo; has "scan1.txt"
fi

echo "== one file by its name, and the ones to leave out"
fresh; echo x > "$T/d/IMG_2041.jpg"; echo x > "$T/d/IMG_20411.jpg"; echo "Chase statement" > "$T/d/scan1.txt"; echo "Laplace transform" > "$T/d/ws.md"; age; : > "$ASKED"
clean --ask "rename IMG_2041.jpg to Beach Day" | grep "Gave 1 item a better name"; has "Beach Day.jpg"; has "IMG_20411.jpg"; has "scan1.txt"
[ -z "$(asked)" ] || { echo "it asked the AI for a name it was given"; exit 1; }
clean --ask "dont touch anything"; has "scan1.txt"; has "Beach Day.jpg"
clean --ask "organize everything except the ones about laplace"; has "ws.md"; hasnt "scan1.txt"
"$BIN" --undo; clean --ask "leave everything alone except the photos"; has "scan1.txt"; has "ws.md"; hasnt "IMG_20411.jpg"

echo "== better names can differ in capitals only"
fresh; echo "x" > "$T/d/garden party 2026-12-01.txt"; age; clean --ask "give my files better names"; "$BIN" --undo; has "garden party 2026-12-01.txt"

echo "== storage finds copies, old installers and huge files, and leaves projects alone"
fresh; cd "$T/d"; mkdir -p site Films
{ head -c 299999 /dev/urandom; printf 'a'; } > report.pdf; cp report.pdf "report copy.pdf"; cp report.pdf "report (1).pdf"
head -c 300000 /dev/urandom > other.pdf                                                 # same size, not a copy
{ head -c 299999 report.pdf; printf 'z'; } > almost.pdf                                  # differs at the very end
echo small > a.txt; cp a.txt b.txt; echo '{}' > site/package.json; cp report.pdf site/logo.pdf; ln report.pdf link.pdf
head -c 300000 /dev/urandom > Old.dmg; head -c 210000000 /dev/zero > Films/big.mov
cd - >/dev/null; age; touch -t 202601010900 "$T/d/Old.dmg"; before="$(list)"
got="$("$BIN" --storage "$T/d" | cut -f1,3 | tr '\t' ':' | sort | paste -sd, -)"
case "$got" in "copy:report (1).pdf,copy:report copy.pdf,installer:Old.dmg,keep:"*",large:Films/big.mov") echo "ok: $got" ;; *) echo "WRONG: $got"; exit 1 ;; esac
[ "$(list)" = "$before" ]


echo "== files move to another folder, in one piece or sorted, and undo brings them back"
fresh; mkdir -p "$T/d/from/Robot Arm/parts" "$T/d/to"; echo "Chase statement" > "$T/d/from/scan1.txt"; echo solid > "$T/d/from/a.stl"; echo solid 2 > "$T/d/from/Robot Arm/parts/b.stl"; echo solid 3 > "$T/d/to/a.stl"; echo old > "$T/d/to/c.stl"; age; before="$(list)"
move() { "$BIN" --clean "$T/d/from" --ask "$1" --ollama fake; }
: > "$ASKED"; move "move the stl files to $T/d/to" | grep "Moved 2 items to to"; [ -z "$(asked)" ] || { echo "it asked the AI"; exit 1; }
has "to/a.stl"; has "to/a 2.stl"; has "to/b.stl"; has "from/scan1.txt"; hasnt "from/Robot Arm"
"$BIN" --undo; [ "$(list)" = "$before" ] || { list; exit 1; }
move "move my Robot Arm folder to $T/d/to" | grep "Moved 1 item"; has "to/Robot Arm/parts/b.stl"; has "from/a.stl"; "$BIN" --undo; [ "$(list)" = "$before" ] || { list; exit 1; }
move "move everything to $T/d/to and sort them" >/dev/null; has "to/Documents/Money/Chase Bank Statement 2026-12-01.txt"; has "to/a.stl"; "$BIN" --undo; [ "$(list)" = "$before" ] || { list; exit 1; }
move "move the stl files to $T/d/to/Prints" >/dev/null; has "to/Prints/a.stl"; "$BIN" --undo; hasnt "to/Prints"; [ "$(list)" = "$before" ] || { list; exit 1; }
{ move "move the stl files to $T/d/nowhere/Prints" || true; } | grep "couldn't find the folder"; { move "move the stl files to $T/d/from" || true; } | grep "already in"
{ move "move my from folder to $T/d/from" || true; } | grep -E "itself|already"; [ "$(list)" = "$before" ]

echo "== it finds a file from a few words"
fresh; echo "Chase statement" > "$T/d/scan1.txt"; echo "nothing special" > "$T/d/Passport Scan.txt"; echo "I agree to pay the landlord" > "$T/d/Rental Agreement Elm Street.txt"; echo solid > "$T/d/bracket.stl"; age; clean >/dev/null
find1() { "$BIN" --find "$1 in $T/d" | head -1 | sed "s#^$T/d/##"; }
is() { got="$(find1 "$1")"; [ "$got" = "$2" ] || { echo "$1: got $got"; exit 1; }; echo "ok: $1  ->  $2"; }
is "where's my passport?" "Documents/Personal/Passport Scan 2026-12-01.txt"
is "find my pasport scan" "Documents/Personal/Passport Scan 2026-12-01.txt"
is "can you find the lease" "$("$BIN" --find "elm street in $T/d" | head -1 | sed "s#^$T/d/##")"
is "show me the stl files" "Design/Projects/Bracket 2026-12-01.stl"
echo solid > "$T/d/hinge.stl"; age; is "find all the stl files from december" "hinge.stl" # not sorted yet, so it isn't remembered
is "find scan1" "Documents/Money/Chase Bank Statement 2026-12-01.txt  (it was called scan1.txt)"
is "where is my purple elephant" ""
"$BIN" --find "the paper I signed for my flat in $T/d" --ollama fake | grep -F "Rental Agreement Elm Street" || { echo "it didn't think of the lease"; exit 1; }
got="$(talk "how many pdfs do i have" "how many documents do i have" "stop")"; says "You have no PDFs"; says "on the screen"
got="$(talk "where's my passport" "yes" "find my purple elephant" "stop")"; says "Passport Scan, in"; says "Should I show it to you?"; says "Okay, here it is."; says "I couldn't find purple elephant."

echo "ALL PASSED"
