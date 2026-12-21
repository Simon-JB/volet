# Volet

A keyboard-first, two-pane file manager for macOS, inspired by Marta. Native AppKit, no dependencies.

## Download

Get `Volet-<version>.dmg` from [Releases](https://github.com/Simon-JB/volet/releases), open it and drag Volet to Applications.
If there is no download there yet, build it from the source as below.

- Needs macOS 14 or later, and a Mac with Apple silicon (M1 or newer).
- The first launch asks for the permissions Volet needs: Full Disk Access to see everything, or just Desktop, Documents and Downloads.
- A short tour follows. Five animated pages show how panes, copying across and tabs work. Then it is your turn, by key or by mouse, on sample files in a practice folder that goes away at the end. Help › Welcome Tour shows it again.
- Volet does not update itself: new versions appear on the same page.

## Build from source

    ./scripts/build-app.sh          # builds "build/Volet.app" (add "debug" for a faster build)
    ./scripts/test.sh               # engine tests, including moves between disks
    ./scripts/bench.sh              # launch time, memory and the time of common actions, on sample folders

Works with the Command Line Tools alone; Xcode is not needed.

Builds are signed with your Apple certificate when there is one (`scripts/sign.sh`), so macOS keeps the app's permissions
after a rebuild. Without one it asks again after each build.

`scripts/release.sh` makes the disk image to download. It needs a “Developer ID Application” certificate and Apple's
notarization; the top of the script says how to set them up. `scripts/release.sh --trial` tries it out without either.

## Keys

| Key | Does |
| --- | --- |
| just type | Filter this folder (accents ignored, `ff` finds `fast-finder`) |
| `↩` `→` / `←` `⌫` | Open / go to parent |
| `⌘→` | Open the selected folder in the next pane, adding a pane after the last one. On a file, preview it in a pane that follows the cursor. `⌘` double-click does the same |
| `⌘←`, `⇥` / `⇧⇥` | Close the preview or go to the previous pane, next / previous pane in a loop |
| `⌥1` `⌥2` `⌥3` | List, small grid, big grid (also at the top right). In grids, `←` `→` move between items |
| `⌥⌘1`–`⌥⌘4` | Sort this pane by name, date, size or type; again to reverse |
| `⌥⌘F` | Keep folders on top, or sort folders and files together (also in the Display menu, at the top right) |
| `⌃⌘←` / `⌃⌘→` | Rotate pictures left / right |
| `⌘,` | Settings: which permissions macOS has given the app, and buttons to grant the missing ones |
| `⌥4` | Map of disk space for this folder |
| `⌥5` | Find duplicates in this folder and everything under it |
| `⌃⌘C` | Compare the two panes' folders and sync them |
| `⌃⌘S` | Show or hide the sidebar: pinned folders, drives, servers, recent folders and the Trash (also the first button at the top left) |
| `⇧⌘W` | Close pane (never fewer than two; `⌘\` shows just one) |
| `⌘P` (or `/`, `~`) | The same, folders only; `⌘↩` opens it in the other pane |
| `⇧⌘P` | The same, files only: find any file by name or by the words in it; `↩` shows it, `⌘↩` in the other pane, `⌥↩` opens it. `⇥` switches between names and contents, `⇧⇥` limits to the current folder |
| | Choosing a folder that a pane or tab already shows switches to it |
| `⇧⌘K` | Actions only, each with its shortcut |
| | While one of these is open, `⌘K`, `⌘P`, `⇧⌘P` and `⇧⌘K` switch to the others, keeping what you typed |
| `⌘J` | File operations: progress, queue and results (keys below) |
| `⌘K` or the search field in the title bar | Go to, find or do: the best folders, files and actions in one list. `⇥` / `⇧⇥` narrow it to folders, files or actions only, listed in full. Typing `/` after a folder's name, or `→`, steps into the selected folder; `desktop/` or `dev/fast/` work as paths too, starting from any folder of that name. A typed path completes with `⇥` |
| `⌘1`–`⌘9` | Pinned folders; `⌃⌘T` pins the current one |
| `⇧↑` `⇧↓` / `⇧Space` | Mark a range / mark one; `esc` clears |
| `⇧⌘C` / `⇧⌘M` | Copy / move to any folder you name. The other pane comes first, so `⇧⌘C` `↩` copies there (`F5` / `F6` also work). With more than two panes, the next one, the previous one and the rest are all listed |
| `⌘C` `⌘X` `⌘V` | Clipboard, shared with Finder |
| `⌘E` / `⇧⌘E` | Extract the archive here / compress the marked items to a zip |
| `⇧⌘S` / `⌥⌘S` | Work out the size of the marked folders / of every folder here again (sizes normally appear by themselves) |
| `⌘R`, `⇧⌘N`, `⌘⌫` | Rename, new folder, trash (`F2`, `F7`, `F8` also work) |
| `⌥⌘N` | New file. `todo` makes `todo.txt`, `notes/plan.md` makes the folder too, and it can start from the clipboard's text or image. `⌘↩` opens it |
| `⌘I` | Info on the item or on everything marked, in a pane that follows the cursor. `⌘→` turns it into the preview and back with `⌘I` |
| `⌃⌘⌫` | Go to the Trash. There, `⌘⌫` puts items back, `⌥⌘⌫` deletes them for good, `⇧⌘⌫` empties it |
| `⌃⌘K` | Connect to a server: ones used before, ones nearby, or an address (`smb://`, `afp://`, `nfs://`, `http://`) |
| `⌘Z` / `⇧⌘Z` | Undo / redo any file operation |
| `Space` / `⌘↩` | Quick Look / open with… |
| `⌘T` `⌘W` `⌃⇥` | New, close, next tab |
| `⌘L` | Show or hide the command line for the current folder |
| `?` | Every shortcut on one page |

The view and sort order are remembered for each folder. Each pane keeps its own sort order, even when two show the same folder;
a pane that hasn't sorted a folder yet starts from the last order picked for it.

When items are marked, a bar at the bottom offers what can be done with them. Do something with the mouse twice
and a tip shows its key, once.

Number and bracket shortcuts go by key position, so they work
on layouts such as AZERTY; `?` and `⌘K` show them as printed on your keyboard.

## Mouse

- **Drag and drop** between panes, onto folders, tabs or the path, and to or from Finder and other apps. It moves on the same disk and copies to another; `⌥` copies, `⌘` moves. Resting on a folder or tab opens it. Items dragged out of an archive are extracted.
- **Select**: click, `⌘`-click, `⇧`-click, or drag from an empty spot. Clicking an empty spot clears the marks.
- **Path**: click a folder to go there. When some are left out, rest on `…` to see the whole path, or click it to show it all in place and scroll sideways; `esc` shortens it again.
- **Double-click** opens. With `⌘`, it opens in the next pane.
- **Column headers** sort. A pane too narrow for two columns shows one next to the name; `•••` beside it picks size, date modified or type, for that pane only.
- **Right-click** items, empty space, tabs, the path or the column headers for a menu. Middle-click a folder for a new tab, or a tab to close it. Side buttons go back and forward.
- **Sidebar** (`⌃⌘S`, off at first): click a place to open it, `⌘`-click for the other pane, middle-click for a new tab. Drop files on a place to copy or move them there. Right-click to pin, unpin, remove from Recent or eject; drives also show an eject button on hover.
- **Top left**: sidebar, back, forward, parent, new tab, new pane, command line. Tabs and panes have `×` and `+`. Drag the line between panes to resize them, double-click it to even them out.
- The search field in the title bar, the bar for marked items, and the key hints in panels and messages work as buttons.

## Replacing Finder

Run "Use or Stop Using as Default File Manager" from `⌘K` or the File menu. Folders opened from other apps, and their
"Show in Finder" commands, then come to Volet in a new tab. Run it again to go back to Finder.

- Other apps may need reopening to notice. A few always call Finder by name.
- macOS sends "show this folder" and "open this folder" the same way, so a shown folder is opened.
- Finder keeps the desktop and its Dock icon. `⇧⌘R` still shows the selection in Finder.
- Keep the app in one place, such as `/Applications`: macOS ignores apps in temporary folders.

## File operations

Copies, moves and trash run side by side, three at once unless changed. Work on the same files waits its turn,
and renames or same-disk copies never wait for long copies. In the panel: `Space` pauses or resumes, `⌫` cancels
or removes, `⌘↩` starts a queued one now, `R` retries, `↩` shows the result, `+` `−` change how many run at
once, `C` clears finished ones, `⇥` returns to the files. `⌘.` cancels the latest operation from anywhere.

## Quick actions and services

By name in `⌘K`, first in the list of actions (`⇧⌘K`), or in the right-click menu. Only what fits the marked items is offered. Typing `quick`, `service` or `shortcut` there lists each kind.

- Rotating rewrites only the orientation note of a JPEG, HEIC or TIFF, so no quality is lost. `⌘Z` turns it back.
- Create PDF, Convert Image and Remove Background make new files next to the originals. Several pictures make one PDF.
- Services come from macOS and other apps; shortcuts are all those in the Shortcuts app. What they do can't be undone from here.

## Duplicates, comparing and the disk map

These are panes too. The map and Find Duplicates open across the whole width; `⌘↩` shows the selected item in a pane beside them, and later ones go to the same pane. Compare takes the place of the two panes it compares and leaves the others. `⇥` moves between a tool and the panes, the line between them can be dragged, and `esc` or `×` closes the tool and brings back the panes as they were.

- **Duplicates** are files with exactly the same contents, whatever their names. Nothing is ticked at first. `↩` ticks a file, `Space` previews it, `⌘↩` shows it in a pane, `A` ticks all but one of each, `⌘⌫` moves the ticked ones to the Trash, and one of each is always kept. Hidden files, app bundles and `node_modules` are left out.
- **Compare** shows what is only on one side, newer or different, and which way each item would go. Choose both ways, one way, or mirror; mirroring moves extra items to the Trash and always asks first. `↩` selects an item or leaves it alone, `→` / `←` pick its side, `Space` previews it, and the button at the bottom right or `⌘↩` syncs. `⌘Z` undoes a sync.
- **The map** draws every folder as large as the space it takes. `↩` looks inside, `⌫` goes up, `⌘↩` shows the item in a pane.

## Trash

- An item shows where it came from, in the status line and in Info, and goes back there even if the folder has to be made again. `⌘Z` works on that too.
- macOS keeps the Trash private: turn on Full Disk Access for Volet to open it. Moving items to it works without.
- Deleting for good and emptying always ask, with "Keep" as the first choice, and can't be undone.

## Servers

- A folder on a server loads in the background and shows items as they arrive. The rest of the app never waits for it.
- Leaving before it ends doesn't stop it: coming back shows what was read. The folder on screen goes first, only a few others load at a time, and each server has its own queue, so a stuck one doesn't hold up the others.
- A folder seen before shows at once from memory, then is checked again. macOS doesn't report changes made on servers by others, so the folder on screen is checked every 15 seconds or so, less often if it's slow to read.
- A server that went away shows as not connected; `↩` connects it again. Passwords are asked for and kept by macOS.
- Servers usually have no Trash: the app says so and asks before deleting for good.
- No thumbnails or folder sizes are worked out on servers by themselves.

## Archives

`↩` `→` or `⌘→` opens a zip, tar (gz, bz2, xz), 7z or rar like a folder, without unpacking it. `⌘↩` still opens it in another app.

- Inside, everything is read-only. `F5`, `⇧⌘C` or copy and paste take items out; `⌘E` takes everything out, next to the archive. Progress shows in `⌘J` and `⌘Z` undoes it.
- Opening or previewing a file unpacks just that file, as a read-only copy. Previews over 50 MB wait for `↩`.
- Password-protected archives can't be extracted here, and an archive inside another has to be copied out first.
- Entries that would land outside the chosen folder are left out, and free space is checked before starting.

## Folder sizes

Sizes appear by themselves. The first time a folder is opened, those inside it are added up in the background
(`…` meanwhile), the one on screen first. From then on they are remembered, also between launches.

- macOS tells the app which folders change, whoever changes them, and only those are read again. Sizes follow within a second or two, or about ten while another app is in front. Changes made while Volet was closed are caught up at launch.
- Sorted by size, folders take their place among the files; those without a size stay on top.
- Without Full Disk Access, `~/Library` and the Photos, Music and TV libraries are left out, as macOS would ask about each of them. They, and the folders containing them, show `–`. With access (System Settings › Privacy & Security) they are included.
- `⇧⌘S` adds up any folder by hand, again if it has a size already. Network disks are only done that way and only follow changes made in Volet.
- Files that are only in iCloud count as zero, and other disks mounted inside are skipped.
- `SizeIndex` keeps one line per folder in `~/Library/Application Support/Volet/sizes` (about 5 MB for 160,000 folders). It can be deleted at any time.

## Finding files

File search combines three sources: names read from disk when the panel opens, the Spotlight index, and text
files up to 2 MB read directly. The index adds the contents of PDFs and Office documents. Hidden files,
`~/Library` and package folders such as `node_modules` are left out.

What you use often comes first in searches: folders you go to, files you open or choose, and actions you choose there. It takes
at least two uses, recent ones count more, and in `⌘K` up to three such matches go above the rest.

## Safety

Nothing is overwritten, and nothing is permanently deleted unless you confirm it in the Trash or on a server without one: "Replace" sends the old item to the Trash, and copies are
staged under a temporary name until complete.

## Look and motion

- Each pane starts with its folder's name, then the path to it. With three panes or more, a small tray marks where copy and move land.
- Files have a symbol in the colour of their kind, the same colours as on the disk map. Pictures and videos show themselves; folders and apps keep their macOS icon.
- Free space shows once for each disk.
- Panes slide in and out, the disk map zooms into the folder you open, and files that arrive glow for a moment. The result is in place before anything moves, so keys never wait. Moving the cursor, scrolling and changing folder are never animated.
- “Reduce motion” in System Settings turns all of it off.

## Layout

The code keeps the app's first name, Fast Finder, for its modules. The app itself is `com.simonjoliveau.volet`; macOS ties permissions to that, so use an identifier of your own if you publish a changed version.

- `Sources/FastFinderCore`: directory reading, matching, folder index, file operations. No UI.
- `Sources/FastFinder`: the interface. Commands are all defined in `Actions.swift`.

Set `FF_HOME=/some/folder` to run the app against a sandbox folder instead of your home.

## Licence

[MIT](LICENSE)
