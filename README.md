# HdrTracer

English | [한국어](README.ko.md)

<img src="docs/1.png" width="700" alt="HdrTracer main window">

*Main window — type a file name and press Enter.*

<img src="docs/2.png" width="700" alt="App menu">

*App menu — settings, filters, language, search help and more.*

<img src="docs/3.png" width="700" alt="Search results with a folder filter">

*Search results*

A fast file search tool for Windows that finds files on NTFS drives by name.

## Features

- Search by file name or extension (supports patterns like `*.jpg`, `*.png`)
- Powerful search syntax — exclusion (`-word`), folder filter (`D:\Backup\`), size (`>100MB`), date (`>2026-01`, `>week`), name wildcards (`IMG_*_edit.txt`)
- Searches multiple drives at once (fixed disks like C, D, plus USB)
- Real-time updates via the USN journal — adding, deleting, or renaming a file is reflected in results immediately
- Results refresh automatically when a USB drive is plugged in or removed
- Pinned searches — pin frequent queries (📌) and run them instantly with `Ctrl+1~9`
- Work with results — right-click (open / show in folder / search in this folder / copy path / delete),
  drag & drop into File Explorer (copy, move), export to CSV, selection count & total size in the status bar
- Delete stubborn items — files and folders Explorer cannot handle (names ending with a space or a dot, paths over 260 characters) can be deleted directly. When a delete fails, the reason is shown along with the program holding the file
- Excluded folders — hide system-ish folders like WinSxS or node_modules from results
- Remembers your window size & position, column widths, and sort order
- Lives in the tray + optional "Start with Windows" (no UAC prompt at sign-in, off by default)
- Global hotkey `Win + Alt + S` — summon the window from any app (press Esc to hide it; can be disabled in Settings)
- Dark theme, 7 languages: Korean, English, Chinese (Simplified), Japanese, Spanish, German, French (first run follows your Windows display language)

## Requirements

- 64-bit Windows (Windows 11)
- NTFS file system (FAT32 and exFAT are not indexed)
- Administrator approval once, during installation

### Standard mode and administrator mode

Reading the MFT and USN journal directly requires low-level access to the volume.
You choose how the app gets that access during installation, and you can change it at any time in Settings.

| | Standard mode (recommended) | Administrator mode |
|---|---|---|
| UAC prompt at startup | None | Every time |
| Finding files | All files | All files |
| Deleting system files | Not possible | Possible |
| Background helper | HdrTracer Helper runs with Windows | Not installed |

The **HdrTracer Helper** is a small Windows service. It only reads the file name list of your drives,
along with file sizes and dates, and passes it to the app. It never opens or changes file contents and never
connects to the internet. It is removed when you uninstall HdrTracer or switch to administrator mode.

In both modes, the app does not modify or delete any file without an explicit user action.

## Installation

Download `HdrTracer_Setup_*.exe` from the [latest release](../../releases/latest) and run it.

The installer and executable are not code-signed, so the first time you run them
Windows may show a "Windows protected your PC" (SmartScreen) warning.
Click **More info → Run anyway** to proceed.

The .NET runtime is bundled, so there is nothing else to install.

## Usage

1. On launch, the app indexes connected NTFS drives (once, takes a few seconds depending on drive size).
2. Type a file name or extension in the search box and press Enter.

### Search syntax

| Type | Meaning |
|---|---|
| `vacation photo` | names containing both words (space = AND) |
| `*.jpg *.png` | those extensions only |
| `report -draft` | skip names containing 'draft' (`-*.log` excludes an extension) |
| `photo D:\Backup\` | search only under that folder (wrap paths with spaces in `"quotes"`) |
| `*.mp4 >500MB` | size condition (unit required: KB MB GB TB · works alone) |
| `photo >2026-01` · `>week` | modified-date condition (year-month-day · today / week / month / year) |
| `IMG_*_edit.txt` | whole-name match incl. extension (use `IMG_*_edit*` for any extension) |
| `project folder:` | folders only (use `file:` for files only) |

Full details: app menu (HdrTracer ▼) → Search help.

### Pinned searches

Click the search box to see recent searches. Pin one with the 📌 button to keep it at the
top of the list, and run pinned searches instantly with `Ctrl+1~9` (top to bottom).

### Dragging results into File Explorer

Drag selected results into a File Explorer window or onto the desktop to **copy** them.
The originals stay where they are, even when the destination is on the same drive.

One thing to watch: **dragging while holding Shift performs a plain move**.
After picking items with Shift, let go of the key and then drag — that copies.
Holding Ctrl to pick items, or clicking a single item, is not affected.

### Deleting files

Right-click a result → **Move to Recycle Bin**. Normal files go to the Recycle Bin and can be
restored.

Items Explorer cannot handle — names ending with a space or a dot, or paths over 260
characters — cannot be sent to the Recycle Bin. For these, HdrTracer asks for a separate
confirmation and then deletes them permanently. **Nothing is ever permanently deleted without
that confirmation**, and protected system paths (Windows, Program Files, etc.) are never
escalated to permanent delete.

When a delete fails, the reason is shown — in use by another program, access denied, invalid
name or path, and so on — together with the name and PID of the program holding the item.

### Hidden / system items

Items with the hidden + system attribute that don't appear in File Explorer
(e.g. protection folders created by antivirus software, NTFS internal files)
are excluded from results by default. Turn on "Show hidden/system items" in
settings to include them.

## Settings

- Removable drive (USB) indexing on/off
- Close button behavior (minimize to tray / exit)
- Show hidden/system items
- Folder names to exclude from search (e.g. `WinSxS; node_modules`)
- Standard mode on/off (turning it off switches to administrator mode)
- Start with Windows (runs at sign-in without a UAC prompt, off by default)
- Global hotkey on/off
- Restore the last search on startup

## Privacy & data

- File names, paths, and contents are **never sent anywhere**, and no usage/telemetry data is collected. (No internet connection or account required.)
- The only network access is an update check: when the app starts, it asks GitHub for the latest version number. Nothing about your files is included, and nothing is downloaded or installed automatically.
- Index and settings are stored **locally only**:
  - Index cache: `%LocalAppData%\HdrTracer\indexes\`
  - Settings: `%LocalAppData%\HdrTracer\settings.json`
- Uninstalling removes the `HdrTracer` folder above, including all stored data.

## Notes

- NTFS only. Other file systems are not indexed.
- No file content search. Only names and paths are searched.
- Dragging results into File Explorer copies them. Holding Shift while dropping moves them
  instead — that is a Windows rule the app cannot override.
- SmartScreen warning appears because the build is not code-signed.
- Deletion moves items to the Recycle Bin by default. Items that cannot be sent there are
  permanently deleted only after a separate confirmation. If system-critical paths are
  included, an extra warning is shown before deleting.
- Locked files and files you do not own cannot be deleted. The reason is shown instead —
  HdrTracer does not force ownership changes or terminate processes.

## License

The code is released under the MIT License.

The app icon was created by [Muhammad_Usman](https://www.flaticon.com/) and
obtained from [Flaticon](https://www.flaticon.com/) (free to use with attribution).
