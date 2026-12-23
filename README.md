# Volet

A two-pane file manager for macOS, made to be used from the keyboard.

[Download](https://github.com/Simon-JB/volet/releases/latest). Requires macOS 14+ and Apple silicon.

![Three panes, each one folder deeper](docs/images/panes.png)

## Features

- Two or more panes side by side, with tabs.
- Type in a folder to filter it. `⌘K` finds folders, files (by name or content) and commands.
- Folder sizes are calculated automatically and kept up to date.
- Copies and moves run in the background. You can pause, queue or cancel them.
- Every file operation can be undone with `⌘Z`.
- Files are never overwritten: replaced items go to the Trash.
- Opens zip, tar, 7z and rar archives like folders.
- Ask (`⇧⌘A`): ask questions about your files, get a folder summarized, or describe how to rename and sort files and review each change first. Optional, runs on your Mac, needs macOS 27.2+.
- Inbox (`⌥6`): new files in Downloads and on the Desktop, each with a clear name and the folder where you usually put its kind. You accept or change each one. Optional, runs on your Mac.
- Disk usage map, duplicate finder, folder compare and sync.
- Preview pane, Quick Look, Shortcuts and Services.
- Network drives load in the background.
- Can be set as the default file manager instead of Finder.
- Native AppKit, no dependencies.

**Search folders, files and commands with `⌘K`**

![Search results for "pa": commands and files in one list](docs/images/search.png)

**Picture grid next to a list**

![Thumbnails in the left pane, Downloads in the right pane](docs/images/pictures.png)

**Disk usage map**

![Files drawn by size and coloured by kind](docs/images/map.png)

## Install

1. Download `Volet-<version>.dmg` from [Releases](https://github.com/Simon-JB/volet/releases/latest).
2. Drag Volet to Applications.
3. On first launch, grant Full Disk Access, or just access to Desktop, Documents and Downloads.

A short tour runs on first launch. Replay it from Help › Welcome Tour.

Volet does not update itself. Check Releases for new versions.

## Basic keys

| Key | Action |
| --- | --- |
| type | Filter the folder |
| `↩` / `←` | Open / go up |
| `⇥` | Next pane |
| `F5` / `F6` | Copy / move |
| `⌘K` | Go to, find, run a command |
| `Space` | Quick Look |
| `⇧⌘A` | Ask about files, or plan changes |
| `⌥6` | Inbox: name and put away new files |
| `⌘Z` | Undo |
| `?` | All shortcuts |

Full reference: [docs/GUIDE.md](docs/GUIDE.md).

## Fork it

Forks are welcome. Change what you don't like, add what you need, and send a pull request if others might want it.

Build with Apple's Command Line Tools (Xcode not required):

```bash
./scripts/build-app.sh    # builds build/Volet.app
./scripts/test.sh         # runs the tests
```

- `Sources/FastFinderCore`: file engine (reading folders, search, sizes, file operations). No UI.
- `Sources/FastFinder`: the app. All commands are in `Actions.swift`.
- `FF_HOME=/some/folder` runs the app on a test folder instead of your home.

If you distribute your own build, change the bundle identifier in `scripts/build-app.sh`. `scripts/release.sh` makes a signed disk image.

## License

[MIT](LICENSE)
