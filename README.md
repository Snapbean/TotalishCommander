# TotalishCommander

A keyboard-first, two-panel file manager for macOS, inspired by Total Commander.

## Install

```sh
brew trust snapbean/tap   # Homebrew 7 loads casks from other taps only once you trust them
brew install snapbean/tap/totalishcommander
```

## Build & run

```sh
./scripts/create-signing-identity.sh   # once: stable local signing, so macOS remembers folder permissions
./scripts/make-app.sh          # builds build/TotalishCommander.app
open build/TotalishCommander.app
swift test                     # core file-operation tests
swift scripts/make-icon.swift  # only after changing the icon drawing: rewrites Resources/AppIcon.icns
```

Needs only the Xcode Command Line Tools (Swift 6.2+), macOS 14+.

## Keys

| Key | Action |
| --- | --- |
| Tab | Switch panel |
| ↑ ↓ / Home End / PgUp PgDn | Move cursor |
| Return, ⌘↓ | Open folder / open archive as a folder / open file in default app |
| Backspace, ⌘↑ | Parent folder (cursor lands on the folder, or archive, you left) |
| Space | Mark / unmark file, move down; marking a folder also calculates its size |
| ⌥⇧Return | Calculate the size of every folder shown in the active panel |
| ⌘A / ⌘⇧A | Mark all / unmark all |
| ⌘S / ⌘⇧D, Num+ / Num− | Mark / unmark the files matching a pattern (`*.jpg`, `report-*`) |
| ⌘I, Num* | Invert the marks |
| ⌘F | Quick filter: narrows the active panel as you type; Return or ↓ goes back to the list, Esc clears the filter |
| typing letters | Jump to file by name |
| F3 | Quick Look the file under the cursor (follows the cursor; F3/Esc closes). Inside an archive the preview does not follow by itself: F3 shows the file the cursor is on, Esc closes |
| F4 | Edit the file under the cursor in the default text editor (the app that opens `.txt`); remote files are uploaded back on save |
| ⌘1 / ⌘2 / ⌘3 / ⌘4 | Sort by name / extension / size / date (again = reverse); or click a column header. Remembered per tab |
| F5 | Copy marked files (or file under cursor) to the other panel; into a zip archive when that panel is inside one |
| ⌥F5 | Pack marked files (or file under cursor) into a new zip archive in the other panel |
| F6 | Move to the other panel; into a zip archive when that panel is inside one |
| ⇧F6 | Rename |
| ⌃M | Multi-rename the marked files (or the file under the cursor) by a rule, with a preview |
| ⌘Z | Undo the last multi-rename |
| F7 | New folder (`a/b/c` creates nested folders); inside a zip archive, a folder in it |
| F8, ⌘⌫ | Move to Trash (remote, and inside a zip archive: delete permanently) |
| ⌥F7 | Find files below the active panel's folder, by name and by the text they contain |
| ⌘⇧F | Feed the search results to the active panel: a list of the found files to mark, view, edit, copy, move and delete |
| ⌘. | Stop the search, the comparison for Synchronize and the folder-size calculations; with none running, cancel the most recent copy/move (or click Cancel on its progress bar); with no transfer running or queued either, the most recent command-bar command |
| ⌘P | Pause the running copy/move; when none is running, resume the first paused one (or click Pause / Resume on a progress bar) |
| ⌥F1 / ⌥F2 | Go to, for the left / right panel: This Mac, volumes, Tailscale machines, visited folders, or a typed path |
| ⌘R | Refresh |
| ⌘⇧. | Show / hide hidden files |
| ⌘⇧G | The same go-to list for the active panel: type parts of a visited folder (`dev tot`) or a path (`~`, relative paths, file paths, `host:/path`) |
| ⌘D | Favorites: a menu of bookmarked folders at the active panel, with Add Current Folder and Remove Current Folder |
| ⌘⇧H | Home |
| ⌘= | Show the active panel's folder in the other panel |
| F9 | Open a terminal in the active panel's folder (remote: `ssh` to the machine, in that folder) |
| ⇧F9 | Command bar: type a command, Return runs it in the active panel's folder, Esc goes back to the panel |
| ⇧F2 | Compare the two panels: marks what the other panel lacks or has in an older or different version |
| ⌃S | Synchronize the two panels' folders, after a preview of every copy |
| ⌘T | New tab in the active panel, showing the same folder |
| ⌘W | Close the tab (the last tab of a panel stays) |
| ⌃Tab / ⌃⇧Tab | Next / previous tab |
| ⌘L | Lock / unlock the tab: a locked tab keeps its folder, going elsewhere opens a new tab |
| ⌘K | Command palette: every menu action with its shortcut; type to filter, Return runs it for the active panel |

Copy/move dialogs accept a target folder or a new name. Existing folders are merged; for each existing
file you choose Overwrite, Overwrite if Newer (only when the source was modified later), Skip,
Rename (keep both: the new file becomes `name (2).txt`) or Cancel, which cancels the whole operation.
"Apply to all" answers the remaining files the same way. An answer goes for the file you saw: a file
that only appears at the target afterwards, or that changed after you chose Overwrite, is skipped and
listed when the transfer ends.

Copies and moves form a queue: they run one at a time in the order you started them, each with its own
progress bar, and you keep working meanwhile. A transfer started while another runs is shown as Queued.
Pause holds a transfer, also a queued one, and lets the next one start; a paused transfer that you resume
continues where it stopped as soon as nothing else is running. Cancel removes a transfer; the file it was
writing is removed, finished files stay.

Files you change while a transfer is paused or queued are not lost: a local file that changed while it
was being copied is not kept at the target but reported, and a move deletes only the files that are still
as they were copied; the others stay in the source and are listed when the transfer ends.

Files can also be dragged. A drag takes the marked files, or the row you drag when nothing is marked
(never `..`). Dropped on the other panel it copies them to the folder shown there, dropped on a folder row
into that folder; hold ⌘ when you drop to move instead, as in Finder. There is no dialog asking where to:
the drop is the answer. From there on it is F5 / F6: the same questions about existing files, the same
queue and progress bars. Dropped in Finder or another app, the files are offered as file URLs, to copy
only; files on a remote machine or inside an archive have none, so they can be dragged to the other panel
but not out of the app. Files dragged in from Finder or another app are copied to the panel, or moved with
⌘ where that app allows it. A drop is refused where F5 / F6 are switched off: nothing is dropped into
search results or into an archive that is no zip, and nothing is moved out of an archive. It is also refused within one
panel, and while the go-to list is open. The keyboard works as before.

Each panel has tabs (menu Tabs). ⌘T opens the folder you are in once more, in a new tab right of the
current one, with the cursor on the same file and the same sort order; from there the tab goes its own
way. Every tab keeps its own folder, cursor, marks, sort order, quick filter and folder sizes; coming
back to a tab on this Mac also shows what changed in its folder meanwhile (not inside an archive, and not
while the tab is calculating folder sizes: ⌘R refreshes those). ⌃Tab / ⌃⇧Tab go to the next / previous
tab, ⌘W closes the tab, and a panel always keeps its last one. The tabs are in a strip above each panel:
click a tab to show it, its × to close it, + for a new one. They share the width; when there are too many
to stay readable the strip scrolls and keeps the shown tab in view. Commands work on the tab that is
shown: F5 / F6 go to the other panel's shown tab, ⇧F2 and ⌃S compare the two shown tabs. When a copy,
move, rename or delete ends, the marks it clears and the cursor it moves are those of the tab it was
started in, even if you have switched to another tab meanwhile, and the tab it copied or moved to is
listed again also when it is in the background. While the go-to list (⌥F1 / ⌥F2 / ⌘⇧G)
is open the tab commands are switched off.

⌘L locks a tab to its folder, shown by a lock in the strip. Whatever would change the folder of a locked
tab, Return on a folder or an archive, Backspace, ⌘⇧G, ⌥F1 / ⌥F2, ⌘D, ⌘⇧H, ⌘= from the other panel, opens
that folder in a new tab right of it instead, and the locked tab stays as it is. ⌘L again unlocks it. A
locked tab whose folder is deleted is unlocked and moves to the nearest folder that still exists, like
any other tab.

A new tab appears once its folder is listed: at once on this Mac, after a moment for a remote folder or
an archive (the title bar says what is being opened). Asking for the same folder again while it is on
its way opens no second tab, and if you have gone to another tab by the time it arrives, that one stays
shown. A folder that can't be listed gets a message and no tab.

Tabs are restored at launch with their folder, sort order and lock, and the tab that was shown; cursor
and marks are not. Only folders on this Mac are restored: a tab on a remote machine is left out, a tab
inside an archive comes back as the folder the archive is in, and a tab whose folder no longer exists
is dropped. A panel whose tabs are all remote comes back as it was when it last had a local one.

Return on an archive (`.zip`, `.tar`, `.tar.gz` / `.tgz`, `.tar.bz2` / `.tbz`, `.tar.xz` / `.txz`, `.7z`)
opens it like a folder, nested folders included; the path line shows where you are inside it, and
Backspace at its top level returns to the folder it is in, with the cursor on the archive. The archive is
listed from its index and not unpacked (a compressed tar has to be read through once, so a large one
takes a moment). Sorting, marking, the quick filter, F3 and Return on a file work as usual: the file is
unpacked to a temporary copy first. An open Quick Look does not unpack the files the cursor passes; F3
shows the one it is on, and closes the preview only on a file it already shows (Esc always closes). An archive inside an archive is opened with its default app, not browsed. Space
on a folder shows the size of the files in it. F5 copies files and folders out, to a local or a remote
panel, as a normal transfer in the queue with progress, Pause and Cancel and the usual questions about
existing files; however many entries are marked, the archive is read through once.
Dates inside an archive are known to the minute, or to the day for files more than half a year away.

What an archive holds besides files, folders, symlinks and hard links (devices, pipes) is not listed,
and neither is an entry with a line break or another control character in its name. Of a name that is in
the archive several times the last one counts. Not copied out, and reported with the reason: names that
are not UTF-8 (old zips with umlauts), two names marked together that differ only in upper and lower
case, hard links whose target is missing from the archive, and encrypted files.

A zip archive can be changed; every other archive (tar and its compressed forms, 7z) is read-only.
With the other panel inside a zip, F5 and F6 (and a drop, and ⌘V) put the marked files and folders into
the folder of the archive shown there, from a folder on this Mac, from a remote machine (downloaded
first), out of search results or out of another archive (F5 only). The dialog proposes the path inside
the archive (`/Users/mira/a.zip/docs/`); a relative path typed there stays inside the archive, and a new
name copies a single file under that name. Entries that exist are asked about like existing files:
Overwrite, Overwrite if Newer, Skip, Rename, Cancel, with Apply to all; folders merge. F6 removes the
sources only once the changed archive is in place. Inside a zip, F8 deletes the marked entries, a folder
with everything in it: it asks once, and there is no Trash for them, they are gone from the archive
(the menu item reads Delete Permanently…). F7 creates a folder in the archive (`a/b/c` creates nested
ones). Symbolic links are added as links.

Every such change runs in the transfer queue, with progress, Pause and Cancel. The files to add are
first collected in a hidden folder next to the archive (cloned on the same volume, copied or downloaded
otherwise), then `/usr/bin/zip` writes the changed archive there as a new file, and that file takes the
place of the archive in one step when it is complete. A change that is cancelled or fails leaves the
archive exactly as it was and nothing beside it; so does one whose archive was changed by something else
in the meantime. Only if the app is force-quit or crashes in the middle can the hidden folder
(`.tc-archive-…`) stay behind next to the archive, which is untouched then too; delete it by hand. The
entries that are not replaced or deleted are copied over as they are, not packed again. The new file
gets the permissions of the old one; its owner, access control list, extended attributes (Finder tags)
and creation date are not carried over. An archive that is protected against writing is not changed,
and of a symbolic link to a zip the file it points at is changed, the link stays. When the change is
done, the panel shows the archive again at the same folder inside it, with the cursor on what was added,
or on the neighbour of what was deleted.

Not possible inside a zip either: F4, ⇧F6, ⌃M, moving files out with F6 (copy them out with F5, then
delete them with F8) and ⌥F5. Inside any other archive F6, F7 and F8 are switched off as well, and so
are F5 / F6 when the other panel shows the inside of one; ⌘⌫ and the buttons of the function-key bar say
why instead of acting. Names are taken as they are: `*`, `?`, `[` and a leading `-` mean nothing
special. Refused with a message, and nothing is changed: a name with a line break or another control
character, a path with `..` in it or one that leads through a file of the archive, and replacing or
deleting an entry the archive stores under a name `zip` does not find again (`./a.txt`, `/a.txt`, or a
name that is not UTF-8). Also refused, with the sources kept: two files of one transfer that would
land on the same name in the same folder of the archive, and a folder holding two names that differ
only in upper and lower case (`README.md` and `Readme.md` from a disk that tells them apart, unless the
archive is on such a disk itself): add those one at a time. Overwrite if Newer compares with an entry to the minute, the precision of an
archive's listing. Entries that are not listed (see above) are left in the archive untouched.
Compare Folders (⇧F2) and Synchronize Folders (⌃S) are switched off while a panel
is inside an archive. F9 and the command bar work in the folder the archive is in. Archives are browsed on
this Mac only: Return on an archive on a remote machine asks you to copy it here first.

⌥F5 (Files → Pack…) packs the marked files and folders into a new zip archive. The dialog proposes a
`.zip` in the other panel, named after the single file or after the folder the marked files are in; change
the path or name as you like. A name that does not end in `.zip` gets that ending. Packing runs in the
transfer queue like a copy. The archive appears only when it is complete, so a cancelled or failed pack
leaves nothing behind; if the name is taken by a file you are asked whether to replace it (Pack… always
writes a new archive; to add to an existing zip, open it in the other panel and copy into it), and a folder
of that name is never replaced. Both panels must show folders on this Mac;
otherwise Pack… is switched off.

A file or folder with a line break in its name cannot be copied to or from a remote machine: the copy is
refused with a message. The same goes for a path that is too long for `sftp`, which takes about 2000
bytes per command, for a copy the paths of source and target together. Symbolic links are not sent to a
remote machine, from a folder or out of an archive: SFTP would send the file a link points at instead.
Each is listed when the transfer ends, and the other files are copied. A link that is not sent replaces
nothing at the target, and a move leaves it where it is, in its folder.

Patterns ignore case; `*` stands for any run of characters, `?` for exactly one, and `;` separates
several patterns (`*.jpg;*.png`). Spaces inside a pattern count, so `my file*` needs no quotes; spaces
at its start and end are ignored. Marking
by pattern takes the whole name (files and folders, never `..`). The quick filter also accepts plain
text, which matches anywhere in the name (`rep` finds `Annual Report.pdf`). While a filter is active its
field stays at the bottom of the panel and the status line says how many entries it hides; marking,
the status line, type-to-jump and F5 / F6 / F8 then work on the visible entries only. Marks on hidden
entries are kept, also across a copy, move or delete, and count again once the filter is cleared; only
⌘⇧A removes them too. Esc, or Edit → Clear Filter, removes the filter, and so does changing the folder.

⌥F7 (Commands → Find Files…) opens the find window for the folder of the active panel, everything below
it included. Name takes a pattern as above (`*.txt;report*`) or plain text that may occur anywhere in the
name; left empty, every name counts. Containing takes text the files must contain, upper and lower case
ignored and taken literally (no regular expression); left empty, the name alone decides, and folders are
found too. Names starting with a dot, and what is inside folders so named, are searched only while hidden
files are shown (⌘⇧.). Return in a field, or Search, starts; the list fills while the search runs, and
⌘. or Stop ends it, keeping what was found. Return or a double click on a result closes the window and
shows the file in the active panel, in its folder with the cursor on it; a quick filter there is cleared,
and hidden files are switched on if the file is one. Esc closes the window, which stops the search, and
so does quitting; the results are still there at the next ⌥F7, until you search again. The window is not
modal: click a panel to work there while it is open. While the find window has the keyboard, the panel
commands and their keys (F3 to F8 and the others) are switched off, so they can't act on the panel behind
it; ⌥F7 and ⌘⇧F work, and ⌘. stops the search and nothing else there: a copy or move running behind the
window is not cancelled by it, also when the search has just ended. Inside an archive there is no search.

An umlaut or accent in the name or the text is found whether the file has it as one character or as a
letter with a combining mark (macOS writes names the second way; git, zip files and Linux the first), and
in upper or lower case wherever the machine has a UTF-8 locale. A line break pasted into the text is
dropped.

The search is done by `find`, with `grep` for the text, on this Mac and over `ssh` on a remote machine,
which needs `sh` and those two tools: GNU, BSD (macOS) or BusyBox. With a BusyBox `grep` a text search
asks about each file by itself and is slow; the text goes to it as a regular expression that matches
just that text, because its search for plain text ignores case in ASCII letters only. Symbolic links are not followed. Folders that may not be read
are left out, and the first complaint of `find` or `grep` is shown next to the count. A file with a line
break or another control character in its name is not listed. The list holds up to 100 000 files; a search
that finds more stops there. A search stopped on a remote machine may go on there for a moment: `find` only
notices that nobody listens when it next reports a file.

⌘⇧F (Commands → Feed Results to Panel, or the button in the find window) puts what was found so far into
the active panel in place of a folder: the path line and the tab say `Found in <folder>`, and each file is
listed with its path below that folder. The entries are the files themselves, so marking, the quick filter,
sorting, Space on a folder, Return, F3, F4, F5, F6, ⇧F6 and F8 work as in a folder. Patterns and the quick
filter go by the file's name, not by the folder shown in front of it, and ⇧F6 renames the file where it
is. `..` or Backspace leads back to the folder that was searched. ⌘R, and every command that changes files, looks the files up again: one
that was deleted, moved or renamed is no longer listed, and nothing new is added, as the search is not run
again. On a remote machine, files in a folder whose path is too long for `sftp` (about 2000 bytes) are left
out. Copying or moving several files with the same name from different folders puts them into one target
folder, where they meet the usual questions about existing files. The list is not a folder: F7, ⌃M and
⌥F5 are switched off, and so are F5 / F6 from the other panel, which have no target there, and ⇧F2 and ⌃S;
F9 and the command bar work in the folder that was searched. A locked tab keeps its folder: the
results open in a new tab beside it (a moment later when the tab shows a remote folder or an archive,
which is listed first). Results exist only in the tab they were fed to and are not restored
at launch; such a tab comes back as the folder that was searched.

Folder sizes are calculated on request, in the background: Space on a folder, or ⌥⇧Return (View → Calculate
Folder Sizes) for all folders the panel shows, so with a quick filter only the ones it lets through. Each
panel measures one folder at a time. The Size column shows `…` while a folder waits or is being measured and
then its size instead of `<DIR>`; the status line counts it, and sorting by size (⌘3) orders the folders by
it, the ones not measured counting as the smallest. The size is the space the folder takes up on disk, like
`du`, not the sum of the file lengths; what you may not read and volumes mounted inside the folder are left
out, and a file with several hard links counts once per link on this Mac. A folder that can't be measured
at all stays `<DIR>`; after ⌥⇧Return a message names those folders. ⌘. stops the calculations, and so does
leaving the folder.

A size is as old as its calculation. ⌘R and everything the app itself changes (copy, move, delete, rename,
new folder, a command, showing hidden files) drop the sizes, and folders still waiting are measured afresh.
The automatic refresh when the window gets the keyboard back (from another app, or from one of the app's own
dialogs) keeps the size of every folder whose modification date is unchanged; that date moves when something
is added to or removed from the folder itself, not when something changes deeper inside it, so press ⌘R
before trusting an old size.

Multi-rename (⌃M) builds each new name in three steps and shows old → new names as you type:

1. the name pattern: `[N]` name without extension, `[E]` extension, `[C]` counter (start, step and number
   of digits are set below it; it counts in the panel's sort order), `[D]` the file's modification date
   as `2026-12-06`; everything else is literal. The default `[N].[E]` keeps the name.
2. search & replace on the whole name, as plain text or as a regular expression (`$1` in the replacement
   refers to a group),
3. the case: lowercase or UPPERCASE for the whole name; Title Case capitalises the first letter of every
   word and lowercases the rest, leaving the extension alone (`my HOLIDAY photo.JPG` → `My Holiday Photo.JPG`).

New names that occur twice, already exist in the folder (hidden files count) or are not valid names are
shown in red, and Rename stays disabled until they are gone. Files may swap names or shift along
(a → b, b → c). Names are compared ignoring case, so nothing collides on case-insensitive disks.

No file is overwritten: the folder is checked again right before renaming, and every single rename refuses
a name that has appeared since. (One exception: changing only the case of a name on a remote machine would
replace a file created under that name in that instant.) If anything is in the way or a rename fails,
what was already renamed is put back; should that fail too, the message says which file now has which name.
⌘Z undoes the last multi-rename, in whatever folder it was, until the app quits.

Compare (⇧F2) looks at the two panels' listings, without going into folders, and replaces the marks in
both: in each panel, the entries that the other one doesn't have, that are newer than there, or that
have the same date but another size. Files count as the same when size and modification date agree;
contents are not read. A quick filter doesn't change what is compared (a file it hides is not missing),
but only the rows that are shown get marked.

Synchronize (⌃S) compares the two folders with everything below them (⌘. stops that; a folder that
can't be read stops it with a message, rather than counting as empty) and lists each difference with
what will happen to it: → copy to the right, ← copy to the left, or skip. By default the missing and the
older side get the other one's file, and files that differ in size only are skipped. Direction chooses
Both ways, Left → Right or Right → Left (choosing one starts over from its defaults). In the list,
→ / ← / Space / Backspace (or the buttons) set copy to right / copy to left / skip / delete for the
selected entries. Nothing is changed before you press Synchronize, and nothing is ever deleted unless
you set an entry to delete, which is possible for entries that exist on one side only and is asked
about once more. Deleted local entries go to the Trash; remote ones are gone for good.
A folder that exists on one side only is one entry. Copying it takes all it holds when the copy runs,
including a file added to it after the preview. Deleting it removes what the preview saw: a file added
or changed inside it since stays, with the folders around it, and is listed at the end. A symlink is
deleted as the link it is, never what it points at. Names starting
with a dot are compared only while hidden files are shown (⌘⇧.). The synchronization is one transfer in
the queue, with progress, Pause and Cancel like a copy; a cancel also stops it before anything is
deleted. A file that changed or appeared at a target after the preview is not overwritten or deleted
but listed at the end. Local dates count as equal up to two seconds apart (FAT and exFAT volumes keep
them no finer), dates of remote files are compared to the minute or day (see below). Both commands need
two different folders, neither inside the other, also not by way of a symlink.

The go-to list ranks the folders you visited by how often and how recently you opened them, like
[zoxide](https://github.com/ajeetdsouza/zoxide): the words you type must occur in the path in that order,
the last one in the folder's own name. ↑/↓ pick another match, Return opens it. A typed path that exists
(or starts with `/`, `~`, `.` or `host:`) comes first; one on this Mac that doesn't exist is not listed.

The visited folders live in a plain-text file, `~/Library/Application Support/TotalishCommander/visited-folders.txt`
(one line per folder: visits, last visit, path). Go → Edit Visited Folders… opens it in your text editor;
edit or delete lines and save, the app re-reads it the next time it is needed.

⌘D opens the favorites, a short menu of bookmarked folders at the active panel: ↑/↓ and Return (or a click)
take the panel there, in a new tab when the tab is locked. Add Current Folder and Remove Current Folder at
its end bookmark the active panel's folder or drop it; both are also in the Go menu and so in the command
palette. Remote folders (`host:/path`) can be favorites, the inside of an archive and search results cannot.
A favorite whose folder no longer exists says so and offers to remove it. The favorites live in
`~/Library/Application Support/TotalishCommander/favorites.txt`, one folder per line in the order of the
menu; edit, reorder or delete lines in a text editor, the file is re-read every time it is needed.

The command palette (⌘K) lists everything in the menu bar, so every action and its shortcut can be found
without this table. Matching is fuzzy: the letters you type must occur in that order, in the action's name or
its menu (`mt` → Move to Trash…, `sbs` → Sort by Size, `dark` → Appearance › Dark). ↑/↓ pick another match,
Return runs it, Esc closes. Shortcuts are written with the menu's symbols (⇥ Tab, ↩ Return). Actions that don't
apply right now are greyed out (Rename… on `..` and inside an archive, Close Tab with a single tab,
Cancel Transfer with nothing running) or renamed (Move to Trash… becomes Delete Permanently… on a remote
panel and inside an archive, Lock Tab becomes Unlock Tab on a locked one); of equally good matches the ones that can be run come
first. The palette is switched off while another sheet is open or the find window has the keyboard.

View → Appearance switches between System (follow macOS), Light and Dark; the choice is remembered.

Commands → Terminal App chooses what F9 opens: Terminal, Ghostty, iTerm or kitty (only installed ones can be
picked); the choice is remembered. For a remote panel the terminal runs `ssh -t <host>` and starts the
machine's login shell in the panel's folder. Tested with Terminal and kitty; Ghostty and iTerm are untested.
kitty asks before it runs the ssh script.

The command bar above the function keys runs one line in your login shell (remote panels: in the machine's
shell over `ssh`), in the active panel's folder. Both panels refresh when it finishes; whatever it printed
(up to 1 MB), and a failing exit status, are shown in a dialog. Commands get no terminal and no input, so use
F9 for anything interactive. ⌘. or quitting the app terminates a running command; something a local command
started in the background (`server &`) keeps running after the command line is done. Remote machines need a
POSIX-like shell (sh, bash, zsh, fish). Umlauts and accents in a command reach the shell as you typed them.

## Remote machines (Tailscale)

⌥F1 / ⌥F2 list the machines on your tailnet (`tailscale status`), online ones first. Picking one
opens its home folder over SFTP using the system `ssh`, so your `~/.ssh/config`, keys, agent and
Tailscale SSH apply. Requirement: `ssh <machine>` must work in Terminal **without a prompt**
(key or Tailscale SSH auth, host key already accepted). Works with Linux, macOS (Remote Login on)
and Windows (OpenSSH Server).

- Browse, sort, mark as usual; Enter / F3 download a temporary copy to open / preview it.
- F5 / F6 between any two panels: local ↔ remote and remote ↔ remote (relayed through this Mac).
  Moving within one machine is a rename.
- A paused remote transfer keeps the part of the file that already arrived and continues after it
  (`sftp`'s `reput` / `reget`). The same happens when the connection is lost mid-transfer: the progress
  bar shows Interrupted, and Resume carries on once the machine is reachable again. A file whose
  source changed in the meantime is sent again from the start; so is a remote file that was modified
  within about two minutes of the transfer's start, because an SFTP listing could not show a further change.
- "Overwrite if Newer" compares to the minute with remote files, the precision of an SFTP listing,
  and to the day where the listing shows no time (files older than half a year, or dated ahead of
  this Mac's clock).
- Overwriting a remote file is not done in one step: the old file is gone once the new one is being
  sent, so a transfer cancelled in the middle of that file leaves neither (the incomplete file is
  removed). Out of an archive the old remote file stays until the upload of that very file begins.
- Compare (⇧F2) and Synchronize (⌃S) work local ↔ remote and remote ↔ remote, with dates compared at
  the same precision: a file changed within the same minute, at the same size, is not seen as different.
  For the same reason Synchronize does not overwrite or delete a remote file that was modified within
  about two minutes before the comparison, or later: its listed date could not show a change since.
  Such files are listed at the end; compare again a little later.
- F7, ⇧F6, ⌃M (with its undo) and F8 work remotely. Remote delete is permanent: there is no Trash over SFTP.
- Folder sizes (Space, ⌥⇧Return) come from `du -skx` run on the machine over `ssh`, one folder at a time.
  Needs a POSIX-like shell and `du` there; on a machine without them (Windows) you get a message instead of a size.
- F4 edits a local copy; each save is uploaded within a second or so while the app runs. If the file
  changed on the server since you opened it, you're asked before it is overwritten.
- Find files (⌥F7) runs `find` and `grep` on the machine over `ssh`; feeding the results to a panel lists
  them with one SFTP round trip. Needs `sh` there, so not Windows.
- Remote tabs aren't restored at launch.

Remote integration test (opt-in, works in a scratch folder under `/tmp`):
`TC_REMOTE_TEST_HOST=workserver swift test --filter remoteRoundTrip`
(pause and resume: `--filter remoteTransferResumes`; folder sizes: `--filter remoteFolderSize`;
compare and synchronize: `--filter remoteCompareAndSync`; find files: `--filter remoteFindFiles`)

**Function keys:** on Mac keyboards, F5–F8 need `fn` unless *System Settings → Keyboard → Keyboard
Shortcuts → Function Keys → Use F1, F2, etc. keys as standard function keys* is on.

**Privacy prompts:** macOS asks once per protected folder (Desktop, Documents, Downloads…). To skip
these, grant the app *Full Disk Access* in System Settings → Privacy & Security.
