# File Organizer

An app for Mac and Windows that sorts messy folders. It looks inside each file with an AI model that runs on your own computer, gives the file a clear name, and puts it in a simple folder by type with one branch inside.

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

### On a Mac

```bash
curl -fsSL https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.sh | bash
```

Needs macOS 14 or newer and an Apple chip (M1 or newer). The first time it opens, it downloads its AI model (3 to 6 GB, depending on your Mac's memory). After that your files never leave your Mac.

### On Windows

Open PowerShell and paste:

```powershell
irm https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.ps1 | iex
```

Needs Windows 11, or Windows 10 version 22H2. No admin rights needed. Then press **Set Up the AI** in the app. It installs [Ollama](https://ollama.com), a free app that runs the AI on your PC, and downloads the AI model (3 to 7 GB, depending on your PC). After that your files never leave your PC. The AI is quick with a graphics card and slow without one.

The Windows app isn't signed yet, so Windows may warn about it. If Smart App Control is on, it blocks every unsigned app. Leave it on: a signed version has to come first.

## Use

1. Pick a folder and press **Organize**.
2. Look over the plan. Change any name, or untick anything you want left alone.
3. Press **Apply**. Undo it anytime in **History**.

### Your own rules

Type what you want in plain words on the Clean Up page and press Return:

```
> put receipts in a folder called Taxes
> leave zip files alone
```

The AI reads your rules, so check the plan after adding one. In **Settings** you can list your classes, and each one gets its own branch.

### Its memory

The app reads each file once. After that it remembers the file's name and category, so organizing again is quick, even after an undo. Every sorted file carries a small invisible tag with a random id, which is how the app knows a file you renamed or moved. The rest stays on your Mac in `~/Applications/File Organizer/Data/memory.json`: the name, the category and a few words from inside the file.

A new rule is applied from that memory too, so the files aren't opened again. Files you edit are read again. To start over, for example with a better model, press **Forget All** in Settings.

### What it never does

- It never deletes or overwrites your files.
- Code projects, photo shoots, 3D models and apps move as one piece.
- Files that changed in the last 5 minutes, unfinished downloads and files that are only in the cloud (iCloud or OneDrive) are left alone.

### Updates

The app looks for a new version on this page every 7 days and offers to install it. You can also press **Check for Updates** in Settings. macOS may ask again for access to your folders after an update.

### In Terminal

```bash
app="$HOME/Applications/File Organizer.app/Contents/MacOS/FileOrganizer"
"$app" --preview ~/Downloads
"$app" --clean ~/Downloads --rule "leave zip files alone"
"$app" --undo
```

On Windows, `Out-Host` makes PowerShell wait for the answer:

```powershell
$app = "$env:LOCALAPPDATA\Programs\File Organizer\FileOrganizer.exe"
& $app --preview $HOME\Downloads | Out-Host
& $app --clean $HOME\Downloads --rule "leave zip files alone" | Out-Host
& $app --undo | Out-Host
```

## Build it yourself

`./build.sh` with Xcode 26. To release: raise `CFBundleShortVersionString` in `Info.plist` and push to `main`. GitHub Actions builds it and publishes the download. Run `./tests/test.sh` on your Mac after a build to check the sorting.

The Windows app is in `windows/`. `dotnet publish windows/src -c Release` with the .NET 10 SDK builds it. To release: raise `Version` in `windows/src/FileOrganizer.csproj` and push to `main`. GitHub Actions tests it on Windows and publishes it as `windows-v…`, separate from the Mac versions. [windows/TESTING.md](windows/TESTING.md) lists what to check on a real PC first.
