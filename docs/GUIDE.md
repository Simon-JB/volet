# Volet guide

Every key, and how each part of Volet behaves. Inside the app, `?` shows every shortcut on one page.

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
| `⌥6` | Inbox: name and put away new files |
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
| `⇧⌘C` / `⇧⌘M` | Copy / move to any folder you name. A folder that doesn't exist yet is offered as **New folder**, and made along with the move or copy. The other pane comes first, so `⇧⌘C` `↩` copies there (`F5` / `F6` also work). With more than two panes, the next one, the previous one and the rest are all listed |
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

## Ask

`⇧⌘A` opens a column at the right for questions and requests, in English or French. Your panes stay in use beside it, and each request is about the folder or the marked files in the pane you were last in. `⇧⌘A` again goes back to it, and `esc` closes it. If the screen is too small, it takes the place of the other pane until it closes.

- **Questions**: "how many invoices do I have?", "combien ai-je payé à EDF au total ?", "what takes the most room?". The answer comes with the files it was found in, so you can check it. Subfolders are searched too.
- **Summaries**: "summarize this folder", "résume les contrats d'assurance". You get a short overview, then a line on each file. It covers up to 60 files, the most recent first.
- **Plans**: "range les factures par fournisseur et par année", "number the photos trip 01, trip 02". Every change is listed first, with the old name beside the new one. `↩` ticks a line, `E` edits its name or folder, `⌘↩` applies the ticked ones, and `⌘Z` undoes them all. Plans cover the marked files, or those directly in the folder.
- Ask only renames, moves and makes folders. It can't delete or replace anything.
- Amounts, dates and company names must be written in the file, or they are left out. The model can still misread a request or a file, so look over the list.
- When a question could concern more than 60 files, it reads the 60 most likely ones and says so. A plan goes through every file it covers, so a large folder takes a while.
- Ask is optional, and needs macOS 27.2 or later. Nothing is downloaded until you open it and agree: it uses a free language model, Qwen3 4B (2.27 GB, from huggingface.co). macOS prepares the model on first use and keeps about 2.3 GB more for it, so Ask wants 8 GB free before it downloads.
- The model runs on your Mac with Core AI, which is part of macOS: there is nothing else to install, and files and requests stay there. It stays in memory for 10 minutes after your last request, or less if your Mac needs the room, since loading it takes 20 to 30 seconds and about 2.3 GB of free disk for a moment. After many requests it is reloaded to keep memory down.
- It reads text, PDF, Word, PowerPoint, Excel and OpenDocument files, and scans. A file it can't read is never used for an answer.

## Inbox

`⌥6`, Inbox at the top of the sidebar, or the tray in the title bar opens a column with the files that have just arrived in Downloads and on the Desktop. That includes AirDrops, which macOS puts in Downloads, and screenshots. Each comes with a clearer name and, once Volet knows it, the folder where you put files like it. The sidebar and the tray show how many new ones are waiting.

- It is off until you turn it on. **New** starts with the last seven days, and **Older** has the rest, read only while you look at it.
- `F` lists the watched folders: `↩` stops watching one or starts again, and typing finds any other to add. Only files directly in a folder are listed, not its subfolders. A file you move there yourself in Volet isn't counted as new.
- `↩` accepts, `→` changes the name, `M` picks a folder, with the ones used last at the top, or names a new one, `R` takes the folder of the file before, `S` skips a file and leaves it as it is, `Space` previews it, `P` shows it in a pane. The button or `⌘↩` accepts every file with a suggestion. `⌘Z` takes it back.
- Nothing is renamed or moved until you accept it, and a taken name gets a number, so nothing is replaced. Inbox never suggests deleting a file.
- Names look like "Who – What – Date". A file whose name is already clear keeps it, and one with nothing sure to go by is left for you.
- Names come from rules first. When those aren't sure, Apple's own model, which is part of macOS, reads the file or looks at the picture, and Volet checks what it says against the file. That needs macOS 27 and Apple Intelligence, with nothing to download. It can still misread a scan, so look before you accept. Without it, the rules do what they can.
- Folders are learned from what you move out of the watched folders in Volet, by who a file is from, what it is, and the words of its old and new names. One move is enough when the sender is the same, two when only the type of document or a word is. Each row shows where the file is and, after an arrow, where it would go; the selected one says why. A move you undo is forgotten, and moves made in the Finder aren't seen.
- Folders named after a date are followed: once you put a bill from March 2026 in `Factures/2026` or `2026/03 - Mars`, one from January 2027 goes to that year's and month's folder. If that folder isn't there yet, Volet suggests making it, shown with a **+**, and `⌘Z` removes it again. It goes by the date in the name, or by the day the file arrived if that is how you file. A folder like `Rome 2026` is taken for a project and stays as it is.
- Reading is done by a helper that quits when the last file is read, so Volet itself stays as small as with Inbox off.
- Files are read one at a time in the background while Volet is open, and not while the Mac is in Low Power Mode, unless the column is open. Everything stays on your Mac. Files that are only in iCloud aren't downloaded to be read.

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
- `FolderIndex` keeps the list of folders you can jump to in `folders`, with their dates in `folders.dates`. Only folders that changed are read again, and all of them once a day or with `⌥⌘R`.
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

