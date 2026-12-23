# File Organizer

A Mac app that sorts messy folders. An AI model that runs on your own Mac works out what each file is, gives it a clear name, and puts it in a simple folder by type with one branch inside.

```
Desktop/
  Photos/       School, Personal, Projects...
  Screenshots/
  PDFs/         School, Money, Work...
  Documents/
  Videos/  Music/  Design/  Code/  Apps/  Zips/  Files/
```

A folder is only made when something goes in it.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.sh | bash
```

Needs macOS 14 or newer and an Apple chip (M1 or newer). The first time it opens, it downloads its AI model (about 3 GB). After that your files never leave your Mac.

## Use

1. Write what you want organized in the message box, in your own words.
2. Look over the plan. Change any name, untick anything you want left alone, or write what should be different: "also the STL files", "skip the resumes".
3. Press **Apply**. Undo it anytime in **History**.

### Ask for exactly what you want

```
organize the PDFs in Downloads from last week
put bank statements in a folder called Taxes
organize everything on my desktop except screenshots
everything but the ones about work
group all my STL files together, leave everything else
organize the 10 newest PDFs in Downloads
move videos bigger than 500 MB from Desktop to Movies
sort the photos in Downloads by month
give my screenshots better names
rename IMG_2041.jpg to Beach Day
```

The AI reads the whole message first, typos and all, and turns it into a list of steps. You see that list, one plan for all of it, and say yes once. For example: "put the school stuff in School, delete the duplicates, name the PDFs by date and put everything else in Misc". If a part of your message isn't in the list, it says so. If it can't tell which files you mean, it asks. The folder in the message box is where it looks when you don't name one. It only organizes files: it won't answer anything else.

### Find any file

```
where's my passport?
show me the photos from last week
find the lease I signed for my apartment
```

It searches file names, the names files had before they were organized, categories and the text inside, in all your folders. If nothing has that name, the AI thinks of other words for it. Open a file from the list, show it in Finder, or drag it into a mail.

### Talk with it

Press the microphone (⌘L) and have a conversation:

> **You:** Organize the PDFs in my downloads.\
> **App:** You want me to organize the PDFs in Downloads. They'd be sorted by topic, unless you say together. Is that right?\
> **You:** Yes.\
> **App:** 52 files go to School, 17 to Personal and 5 to Work. Should I go ahead?\
> **You:** Skip the resumes.

It waits until you've been quiet for a moment, so you can stop to think. Then it says back what it understood, and nothing starts before you say yes (or press **Yes**). Files only move after a second yes to the plan, and you can say "undo". Files only go to the Trash if you ask for it, and after another yes. The microphone is off while it talks or works.

Hearing and talking run on your Mac, with [Parakeet](https://huggingface.co/moondream/parakeet-ultra) and [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) through [FluidAudio](https://github.com/FluidInference/FluidAudio). They are downloaded the first time you use the microphone (about 600 MB). In **Settings** you can pick another voice, change how long it waits, or have it answer in text only.

### What a request can do

It only sorts the files you asked for. Folder names, file types, sizes and dates are checked first, and the AI picks files by what they're about. It works in one folder at a time. If it can't do a part of what you ask, like unzipping, it says which part.

You can be as exact as you like:

```
move the 10 biggest videos from Downloads to Movies
put school stuff in School, work stuff in Work and everything else in Misc
move files with invoice or receipt in the name to a folder called Money
rename the photos in my Trip folder to Trip 1, Trip 2 and so on
put the date in front of the name of every PDF in Downloads
put photos from December 5 2025 in a folder called Party
```

### Move files somewhere else

```
move the PDFs from Desktop to Documents
move last week's photos from Downloads to Pictures by month
move my Robotics folder to Documents
put the receipts from Downloads in a folder called Taxes in Documents
move photos to Pictures and PDFs to Documents
```

A folder that was organized before stays organized: new files go into its folders by type. In any other folder they land right where you said, with the names they have. You can change both before it starts, and **Undo** brings everything back.

Ask for several things in one sentence and it does them one after the other. Each part gets its own plan. "Do the same for Downloads" repeats the last request in another folder.

### Rules it always follows

Start a request with "always", "never" or "from now on", and it becomes a rule for every cleanup:

```
always put receipts in a folder called Taxes
never touch zip files
```

You can see and remove your rules in **Settings**. The AI reads them, so check the plan after adding one.

### How it picks a category

The AI's pick is one vote, not the final word. The app also looks for clear signs in the name, the text and the site a file came from ("worksheet", "invoice", "passport"), and compares each file with similar ones. Versions of the same file stay together. The review shows the reason for every category.

If one is wrong, pick another category in the review, or drag the file to another category folder in Finder. The app remembers that and sorts similar files the same way.

### Free up space

**Storage** finds files with exactly the same contents, files over 200 MB, and installers older than 30 days. You tick what goes, and it moves to the Trash. Or write it in the message box: "find duplicates in Downloads and delete the copies". It ticks the copies, shows them, and moves them after you say yes. You can say which copy to keep ("but keep the newest one"), or name other files exactly: "delete screenshots older than 6 months". It doesn't guess when it's about the Trash, so "delete the photos about work" isn't possible. One copy of a duplicate always stays, and copies inside code projects, photo sets and backups are never offered.

### Its memory

A file with a good name, like `Chem Lab Report 3.pdf`, is sorted by that name and isn't opened. Only names that say too little, like `IMG_4821.jpg` or `scan (2).pdf`, make the app look inside. If you ask for files about something ("the ones about my old job"), it looks inside those too.

The app does this once per file. After that it remembers the file's name and category, so organizing again is quick, even after an undo. Every sorted file carries a small invisible tag with a random id, which is how the app knows a file you renamed or moved. The rest stays on your Mac in `~/Applications/File Organizer/Data/memory.json`: the name, the category and a few words from inside the file.

While the app is open and your Mac is plugged in with the lid open, it also gets new files ready in folders you organized before: it works out their names and categories, but moves nothing. You can turn that off in **Settings**.

A new rule is applied from that memory too, so the files aren't opened again. Files you edit are read again. To start over, for example with a better model, press **Forget All** in Settings. Names and categories you corrected are kept.

### What it never does

- It never deletes or overwrites your files. Only **Storage** moves files to the Trash, and only the ones that are ticked, after you say yes.
- Code projects, photo shoots, 3D models and apps move as one piece.
- Files that changed in the last 5 minutes, unfinished downloads and files that are only in iCloud are left alone.

### Updates

The app looks for a new version on this page every 7 days and offers to install it. You can also press **Check for Updates** in Settings. macOS may ask again for access to your folders after an update.

### In Terminal

```bash
app="$HOME/Applications/File Organizer.app/Contents/MacOS/FileOrganizer"
"$app" --preview ~/Downloads
"$app" --clean ~/Downloads --rule "leave zip files alone"
"$app" --storage ~/Downloads    # only lists
"$app" --undo
"$app" --talk                   # the conversation, typed
```

## Build it yourself

`./build.sh` with Xcode 26. To release: raise `CFBundleShortVersionString` in `Info.plist` and push to `main`. GitHub Actions builds it and publishes the download. Run `./tests/test.sh` on your Mac after a build to check the sorting.
