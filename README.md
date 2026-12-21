# Volet

**A fast, keyboard-first file manager for macOS.**

Volet shows your files in two panes side by side, so moving and copying between folders takes a key or a drag. You can do everything from the keyboard, the mouse works everywhere too, and Finder stays on your Mac if you still want it.

It's a native Mac app, small and free, and it's open source: if something doesn't suit you, change it.

[**Download Volet for Mac**](https://github.com/Simon-JB/volet/releases/latest) · macOS 14 or later · Apple silicon (M1 or newer)

---

## Why Volet

**Panes, not windows.** Two folders side by side, or as many as you like. Press `F5` `↩` to copy to the other pane, `F6` `↩` to move, or just drag. Add tabs to keep several places open.

**Type to get anywhere.** Start typing in a folder to filter it (`ff` finds `fast-finder`, accents don't matter). `⌘K` jumps to any folder, finds any file by name or by the words inside it, and runs any command, all from one box. It learns where you go and puts those places first.

**Folder sizes, always.** Every folder shows its size, worked out in the background and kept up to date as files change. Sort by size and see at once what fills your disk.

**Copies that don't get in your way.** Copies, moves and trash run side by side in the background. Pause them, queue them, cancel them, retry them. Undo any file operation with `⌘Z`.

**Nothing is lost by accident.** Volet never overwrites a file: a replaced item goes to the Trash. Copies only take their final name once they're complete. Deleting for good always asks first.

**Tools built in:**
- **Disk map:** every folder drawn as large as the space it takes.
- **Find duplicates:** files with the same contents, whatever their names. Tick the ones to clear and one copy of each is always kept.
- **Compare and sync:** two folders side by side, showing what's missing, newer or different, then synced in one step.
- **Archives as folders:** open a zip, tar, 7z or rar and browse it without unpacking it.
- **Preview pane, Quick Look, quick actions** (rotate pictures, make a PDF, remove a background) and your Shortcuts and Services.
- **Network drives** that load in the background, so a slow server never freezes the app.

**Feels like a Mac app.** Native AppKit, no dependencies, a few megabytes in size, and it opens instantly. It respects "Reduce motion", it handles keyboard layouts such as AZERTY, and it can [take over from Finder](docs/GUIDE.md#replacing-finder) as your default file manager.

## Install

1. Download `Volet-<version>.dmg` from the [Releases page](https://github.com/Simon-JB/volet/releases/latest).
2. Open it and drag **Volet** to **Applications**.
3. Launch it. Volet asks for the access it needs: **Full Disk Access** to see everything, or just Desktop, Documents and Downloads.

A short tour follows the first launch. Five animated pages cover panes, copying and tabs, then you try them out on sample files in a practice folder that is removed afterwards. You can watch it again from **Help › Welcome Tour**.

Volet doesn't update itself. New versions appear on the [Releases page](https://github.com/Simon-JB/volet/releases).

To uninstall, drag Volet from Applications to the Trash.

## First keys to learn

| Key | Does |
| --- | --- |
| just type | Filter the current folder |
| `↩` `→` / `←` | Open / go up |
| `⇥` | Switch pane |
| `F5` / `F6` | Copy / move, to the other pane by default |
| `⌘K` | Go to, find or do anything |
| `Space` | Quick Look |
| `⌘Z` | Undo the last file operation |
| `?` | Every shortcut on one page |

The [guide](docs/GUIDE.md) covers every key and every feature.

## Make it yours: fork it

Volet is a personal project, shared so others can shape it to their own taste. **Forking is welcome.** Change the keys, the look or the behaviour, add the feature you've always wanted, and make it your own. If you build something others would like, open a pull request or tell people about your fork.

The code is plain Swift with no dependencies. You only need Apple's Command Line Tools, not Xcode.

```bash
git clone https://github.com/<you>/volet.git
cd volet
./scripts/build-app.sh        # builds build/Volet.app ("debug" for a quicker build)
./scripts/test.sh             # tests for the file engine
./scripts/bench.sh            # launch time, memory and speed of common actions
```

Where things are:
- `Sources/FastFinderCore`: the file engine, covering folder reading, search, sizes and file operations. It has no interface code and is fully tested. ("Fast Finder" was Volet's first name.)
- `Sources/FastFinder`: the interface. Every command is defined in `Actions.swift`, which is the best place to start.
- Set `FF_HOME=/some/folder` to try the app on a sandbox folder instead of your home folder.

If you share your own build, give it your own bundle identifier in `scripts/build-app.sh`. `scripts/release.sh` turns it into a signed disk image, ready for others to download. The top of that script explains what it needs.

## Licence

[MIT](LICENSE): use it, change it and share it freely.
