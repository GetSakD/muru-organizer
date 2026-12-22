# Training File Organizer's Qwen

Teaches the Qwen 3.5 model inside File Organizer to sort and name files better. Everything runs on the Mac. Nothing is uploaded.

What it learns from:
- `docs.jsonl`: real files that anyone could download from the web, taken from the public CC-MAIN-2021-31-PDF-UNTRUNCATED archive (Common Crawl). First words, name and document details only. The texts belong to their authors, so this file isn't in the repository: `collect.py` makes it again from the list in `sources.jsonl`.
- `personal.py`: made-up names for things people don't put on the web, such as bank statements and trip photos.
- `other_jobs.py`: the app's other questions (picking files, talking), answered by the untouched model, so it doesn't forget them.

What it is measured on, and never trained on:
- `test.jsonl`: web files labelled by hand. Their websites are left out of the training too.
- Optionally the person's own files that the app remembers, read only on their Mac, against labels made by hand. Only totals are printed.

`app_wording.json` is copied from the Swift code (version 8.0, branch `speed-3.7`). If the app's prompts change, copy it again and train again.

## Steps

`APP` is a full copy of the model the app uses. `TEACHER` is a bigger Qwen that fits in the Mac's memory.

```bash
python collect.py                                                         # gets the web files
python score.py APP --memory MEMORY --labels LABELS                      # 0. before
python other_jobs.py APP                                                  # 1a.
python label.py TEACHER                                                   # 1b. carries on where it stopped
python build.py                                                           # 2.
python train.py APP                                                       # 3.
python score.py APP --adapter adapter --memory MEMORY --labels LABELS     # 4. after
```

Long steps pause by themselves while the Mac is hot, on battery or has its lid closed. `label.py` and `collect.py` carry on where they stopped, and so does `train.py` with `--resume`.

Needs `mlx-lm` 0.32 or newer and `pymupdf`.

Use the new model only if it has fewer WRONG answers on both tests, doesn't ask to open many more files, and keeps real names as well as before.
