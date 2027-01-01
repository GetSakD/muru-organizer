# File Organizer

A Mac app in Swift that sorts messy folders with an AI model that runs on the Mac. `README.md` says what it does for people. This file is for Claude.

How the owner wants apps to look, work and get built: @.claude/app-style.md

This repository is public. Never commit real names, file lists, paths, screenshots or anything else from someone's own computer.

## Check your work

| What | Command | Needs |
| --- | --- | --- |
| Build | `./build.sh` | a Mac with an Apple chip and Xcode 26 |
| Tests with a stand-in AI | `./tests/test.sh` | a build |
| How the real AI reads messages | `tests/messages.sh "dist/File Organizer.app/Contents/MacOS/FileOrganizer"` | a build and the model. Read the answers yourself |
| Pictures of every screen | `"dist/File Organizer.app/Contents/MacOS/FileOrganizer" --snapshot FOLDER` | a build |
| Scripts only | `bash -n FILE`, `python3 -m py_compile FILE` | nothing |

On Linux the app can't be built, so only the last row works there. Then say that the Swift code was not compiled. Passing with the stand-in AI doesn't show that the real AI understands, so always say which one was used.

On someone's own Mac, `tests/test.sh` changes one of the app's settings (`courses`), and `--type` and `--clean` use the installed app's data. Run them with a separate `HOME` or ask first.

## Where things are (Sources/FileOrganizer)

- Reading messages: `Request`, `Understand`, `Dialog`
- Deciding places: `Sorter`, `Taxonomy`, `Rules`, `CustomRules`, `Planner`
- Titles: `Names`. Prompts and model: `AI`
- Scanning and reading files: `Inventory`, `Reader`
- Moving and undo: `Organizer`. Remembering: `Memory`, `Index`. Finding: `Lookup`
- Duplicates and big files: `Storage`, `StorageView`
- Voice: `Talk`, `Voice`, `Speech`. Updates: `Updater`. Window: `App`. Terminal: `Main`

## Rules that never change

- Never delete or overwrite a file. Only ticked files go to the Trash, after a yes, and one copy of a duplicate always stays.
- Nothing moves before a yes. Save the undo record before each move, not after the batch.
- Code projects, photo sets, 3D models and apps move as one piece.
- Skip files changed in the last 5 minutes, unfinished downloads and files that are only in iCloud.
- The app does every part of a message, adds nothing and drops nothing. When one message is read wrong, fix the cause and try others of the same kind, not only that sentence.
- The installer never replaces an app it didn't create.

## Releasing

A push to `main` publishes a release when `CFBundleShortVersionString` in `Info.plist` is new. So work on a branch, and raise the version only when a release was asked for.
