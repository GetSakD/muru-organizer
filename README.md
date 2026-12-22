# Muru Organizer

A small Mac app that keeps your files tidy on its own. It sorts loose files into simple folders by type, adds one branch inside, and gives each file a clear name using a free AI model running on your own Mac ([Ollama](https://ollama.com)).

```
Organized/
  Photos/        2026, School, Personal...
  Screenshots/
  PDFs/          School, Money, Work...
  Documents/
  Videos/  Music/  Design/  Code/  Apps/  Zips/  Files/
```

```
~/Desktop/download (3).pdf      ->  ~/Organized/PDFs/School/CSS 142 Midterm 2 Study Guide 2026-12-14.pdf
~/Downloads/statement_8812.pdf  ->  ~/Organized/PDFs/Money/Chase Bank Statement 2026-12-01.pdf
```

A folder is only made when you have a file for it.

Nothing leaves your Mac. No API keys, no cloud.

## Safety

- Never deletes or overwrites a file. Name clashes get ` (2)`, ` (3)`.
- Only touches loose files sitting directly in Home, Desktop, Downloads, Documents, Pictures and Movies. Folders you've set up, apps, code projects, libraries and files still downloading are left alone.
- Every move is logged. `muru-organize undo` puts the last batch back; `undo --all` puts everything back.

## Install

One line in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.sh | bash
```

It checks for Apple's developer tools and Ollama, downloads a small AI model, installs the app, and opens the Full Disk Access settings.

### Manual install

Needs macOS on Apple Silicon or Intel, Xcode Command Line Tools (`xcode-select --install`) and [Ollama](https://ollama.com/download).

```bash
ollama pull qwen2.5:3b        # text model (names files)
ollama pull qwen2.5vl:3b      # optional vision model (photos with no text in them)
git clone https://github.com/GetSakD/muru-organizer.git
cd muru-organizer
./install.sh
```

Then open **System Settings → Privacy & Security → Full Disk Access** and add `~/Applications/Muru Organizer.app`. macOS won't let any app touch Desktop, Documents or Downloads without this.

## Use

```bash
muru-organize run --dry-run   # preview: shows new names, moves nothing
muru-organize chat            # type your own rules
muru-organize run             # organize now
muru-organize undo            # put the last batch back
muru-organize history         # list past batches
muru-organize update          # check GitHub for a newer version now
muru-organize status          # models in use, files waiting
muru-organize-auto on         # run when Downloads/Desktop change, and every 15 min
muru-organize-auto off
```

(`muru-organize` lives in `~/.local/bin`; add it to your PATH or call `~/.local/bin/muru-organize`.)

## Your own rules

`muru-organize chat` opens a prompt where you type what you want in plain words:

```
organizer> put receipts in a folder called Taxes
organizer> leave zip files alone
organizer> preview
```

Rules are saved and used on every run, automatic ones included. `rules` lists them and `forget 2` drops one. To add one without opening the prompt: `muru-organize tell "put receipts in a folder called Taxes"`. The AI reads the rules, so check `preview` after adding one.

## Updates

In automatic mode the app checks this repo every 7 days. If `VERSION` in `organizer.py` on `main` is higher than the installed one, it downloads the new script, checks that it starts, and swaps it in. The old one is kept as `organizer.previous.py`. Set `"auto_update": false` in the settings to turn this off.

Only `organizer.py` updates itself. Changes to `install.sh`, `launcher.c` or `ocr.swift` need the install command run again.

Releasing: change the code, raise `VERSION`, push to `main`.

## Settings

`~/Library/Application Support/Muru Organizer/config.json`: folders to watch, destination, branches, models, and `my_courses` to give each class its own branch.

## License

MIT
