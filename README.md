# MKV Pipeline

A macOS app for working through a folder of MKV files: compare them in a grid, inspect
one in detail, preview it in a floating player, fix its headers in MKVToolNix, and
archive a finished movie's folder into one of your archive libraries.

## Requirements

- macOS 14 or later
- Swift 6 toolchain — the Xcode Command Line Tools are enough, Xcode itself is not needed
- [Homebrew](https://brew.sh) libraries: `brew install mpv libmediainfo`
- [MKVToolNix](https://mkvtoolnix.download) in `/Applications`, for **Edit MKV headers** and for
  editing segment titles and audio track names (a Homebrew `mkvtoolnix` also works for the latter)

The app links against the Homebrew copies of libmpv and libmediainfo, so the built
bundle runs on the machine it was built on rather than being redistributable.

## Build and run

```sh
Scripts/build-app.sh            # release build → build/MKV Pipeline.app
open "build/MKV Pipeline.app"

Scripts/test.sh                 # unit tests; arguments are passed to `swift test`
```

The tests include one playback test that starts libmpv (muted) for a few seconds.

## Using it

**Top bar**

- **MKV folder** – the folder to list. Type or paste a path and press Return, or use
  the **Change…** button inside the box. The **MKV folder** label is a button: it
  opens a menu of the folder's options, each a switch: **Include subfolders** finds
  files recursively, and **Has trailers** (off by default) lists only the movies that
  have a trailer or trailer candidates. While it is on, the status bar says so.
- **Refresh** – looks for new and removed files and reads every file's media info
  again. (Switching back to the app already picks up changed files.)

  Media details are otherwise read once and kept between launches: a file is read
  again only when its size or modified date has changed, or on Refresh. They are kept
  in `~/Library/Application Support/MKV Pipeline/media-cache.json`, a folder and file
  that only your account can open. It holds file paths, titles and track details, so
  keep that folder out of reach of any tool you do not want reading them; deleting
  the file just means everything is read once more.
- **Archive libraries** – a dropdown listing the libraries that **Archive** can move
  movies to. A library is a folder with a name of your choosing; **Add library…** asks
  for the folder and then the name, and each library's submenu has **Show in Finder**
  and **Remove from list** (which leaves the folder alone). The list is kept between
  launches. A library that sits inside the MKV folder is left out of the listing. The
  single archive folder of earlier versions becomes three libraries (Movies,
  Documentaries, TV Shows) the first time this version runs.
- **Filter** – a case-insensitive regular expression matched against filename, relative
  path and segment title. The star at the right of the box saves the current filter
  (click a filled star to remove it); the magnifying glass lists the saved ones.

The status bar at the bottom shows what is in progress – scanning the folder, reading
media info (with a count and the file just read), archiving – with a progress bar, and
at its right end the **View logs** button.

**Log** – what has been done in this session, one line per operation with the time it
happened: folders read, titles and track names written, trailers chosen (and each file
removed for it), movies archived, files handed to MKVToolNix or an editor, and anything
that went wrong. **View logs**, **View ▸ Show log** or the `L` key shows and hides it.
It opens as a pane that slides up above the status bar; drag the pane's top edge to
make it taller or shorter (the height is remembered). The button at its top right
moves it into a window of its own, or back, and the ✕ beside it hides it. The log is
not kept between launches.

**Grid** – Filename, Trailer, File size, Relative path, Segment title, Video resolution
and Audio tracks. Right-click the header to show or hide columns, drag headers to rearrange them,
click one to sort. Audio tracks lists each language with its number of tracks as a
badge. Double-click a row to preview it; right-click it for Open (in the default
application), Preview, Edit MKV headers, Edit NFO (for a video that has one), Archive…
and Show in Finder.

Shift- or Command-click selects several rows. The status bar then shows how many
files are selected and their total size, the inspector lists them, and the actions,
the context menu and the `O`, `E` and `N` keys apply to all of them. Archive (`A`)
applies to the movies those rows are in; movies archived together are moved one after
another.

Rows can be dragged out of the window as files – onto a player such as IINA, onto
MKVToolNix, or into Finder. Dragging one of several selected rows carries them all.

**tinyMediaManager / Jellyfin folders** – with **Include subfolders** on, folders laid
out by tinyMediaManager are shown as collapsible entries instead of loose files:

- A folder holding a video with an NFO of the same name is a **movie**. Beneath it:
  each video with an NFO (*Movie*, or *Version* when there are several), `trailer.mkv`
  or `<name>-trailer.mkv` (*Trailer*), any other video in the folder or in `trailers/`
  (*Trailer candidate*), and videos in other subfolders, labelled with the subfolder.
- A folder holding `tvshow.nfo` is a **show**, expanding to its season folders and then
  their episodes.
- Folders without NFO files are listed as plain rows, as before.

The **Trailer** column sums up a movie's or show's trailers: *Trailer*, *2 trailers*,
*Trailer · 3 candidates*, *1 candidate*, or *No trailer* for a movie with neither.
Sorting by it puts the movies without a trailer first. The row of a trailer or trailer
candidate shows that video's dimensions there, and a movie's row shows its trailer's
dimensions followed by the number of candidates (*1920×1080 · 3 candidates*). One sign
goes in front of the dimensions: a yellow warning if the video is less than 1000 pixels
wide, otherwise a green checkmark if it is the settled trailer. A candidate of good size
has neither. On a movie's row a warning in front of the candidate count means one of the
candidates is that small.

A movie with a single version is its file: the movie's row shows that file's segment
title, video resolution and audio tracks in the grid (and sorts by them), while a movie
with several versions shows *Multiple versions* there instead. Selecting the row of a
single-version movie shows that file's details in the inspector, and the preview, the actions and the `O`, `E`, `N` and `A`
keys work on it. Any other header row only groups: selecting it lists the videos the
folder holds. `X` expands the selected movie, show or season and collapses it again
(from a video inside, it collapses the entry and selects it); `Shift`-`X` expands
everything, or collapses everything once it is all expanded. Column sorting orders the
top level.

**Inspector** (the pane on the right) – segment title and filename; size, path and created / modified dates;
a Video section (duration, codec, bitrate, dimensions, source) and an Audio tracks
section listing each track's title with its codec, language and channels beneath, both
from MediaInfo. Files are read in
MediaInfo's fastest mode (headers and first packets only), so a large library lists
quickly; frame rate, which that mode cannot always determine, is not shown. The
pencil next to the title edits it: Return writes the new segment title into the file
with `mkvpropedit`, Esc cancels, and an empty title removes it; the row and the
inspector then show the title as read back from the file. The pencil after each audio
track's name renames that track the same way, and the preview window's audio menu
follows. Then the actions:

- **Preview** opens the floating preview window.
- **Select trailer…** is offered for a movie's trailer candidate. See *Choosing a
  trailer* below.
- **Edit MKV headers** opens the file in MKVToolNix's header editor. The list refreshes
  when you switch back.
- **Edit NFO** opens the NFO that sits beside the video (same name, `.nfo`) in the
  application set to open NFO files, or in the default text editor if there is none.
  It is offered only for videos that have one.
- **Archive…** is for movies: it lists the archive libraries and moves the movie's
  whole folder – videos, NFO, trailer, artwork – into the one you choose. Selecting
  the movie's row or any video in it archives that movie; a loose MKV, a show or an
  episode cannot be archived. Nor can a movie whose trailer has not been selected:
  it must hold a video badged *Trailer* (see *Choosing a trailer*). Until then the
  button is disabled, and `A` says what is missing. A library that already holds a folder of the same name
  (in any mix of upper and lower case), or whose folder cannot be found, is shown
  with the reason and cannot be chosen. Nothing is ever overwritten or merged, a
  library's folder is never created (so a drive that is not connected is an error,
  not a new folder on the wrong disk), and a move to another volume is copied in
  full, checked and flushed to disk before the original is removed.

**Choosing a trailer** – a video that belongs to a movie or show carries the same badge
in the inspector as in the grid (*Movie*, *Trailer*, *Trailer candidate*…), with the name
of the movie beside it. For a movie's trailer candidate, **Select trailer…** (also in the
context menu and the MKV menu, and the `T` key) makes it the movie's trailer:

- The candidate is moved to `trailer.mkv` in the movie's folder and is from then on
  badged *Trailer*.
- The movie's other trailer candidates, and any trailer it already had, are removed:
  to the Trash, or deleted permanently only if the volume has no Trash.
- A `trailers` folder left empty is removed. Dotfiles (`.DS_Store`, `._name`…) do not
  count: a folder holding nothing else is removed along with them. Any visible file,
  or a hidden folder, keeps it.

When that removes any file, a dialog first lists every file that will be removed, and
nothing happens until it is confirmed. When the candidate is the only one and the movie
has no trailer yet, nothing is removed and it is simply moved, without a dialog. Only `.mkv` files directly in the movie's folder or in its `trailers` folder
are ever removed, and never one with an NFO of the same name beside it, so never a
version of the movie. Other movies, other subfolders (`extras`…) and all other files are
left alone. The list is taken from the folder as it is on disk at that moment, so the
filter does not hide anything from it.

**Preview window** – a resizable floating panel that stays open and follows the
selection in the grid. The newly selected file carries on as the preview was: if a
video was playing, it plays; otherwise it loads paused on its first frame. An explicit
Preview (the inspector's button, a double-click, the context menu or `P`) always plays
it. Its size and position are remembered. Play / pause, rewind and
fast-forward at 2×, 3× and 4×, a seekable timeline, audio and subtitle track menus,
volume, and the segment title, filename and duration. The folder button beside the
filename shows the file in Finder. Click the picture to play or
pause; drag it to move the panel. Audio is silent while rewinding.

**Keyboard shortcuts** – active in the main window and the preview, except while
typing in a text field. Press `?` to see them on screen. The playback keys need the
preview open; `O`, `E`, `N` and `T` act on the selected files, `A` and `X` on the movie
they are in.

| Key | Action |
| --- | --- |
| `Space` | Play / pause |
| `[` / `]` | Slower, then reverse / faster: −4× −3× −2× 1× 2× 3× 4× |
| `←` / `→` | Back / forward one minute |
| `-` / `+` | Volume down / up |
| `F` | Full screen (`Esc` leaves it) |
| `P` | Open or close the preview |
| `O` | Open in the default application |
| `E` | Edit MKV headers |
| `N` | Edit NFO |
| `T` | Select trailer… (for a selected trailer candidate; asks first if any file would be removed) |
| `A` | Archive… (the movie the selection is in) |
| `X` | Expand or collapse the selected movie, show or season |
| `Shift`-`X` | Expand or collapse all |
| `L` | Show or hide the log |
| `?` | Show or hide the shortcut list |

## Layout

| Path | Contents |
| --- | --- |
| `Sources/MKVPipelineCore` | Folder scanning, MediaInfo reading and parsing, search filter, grouping, archive libraries and folder moves, trailer selection |
| `Sources/MKVPipeline` | The SwiftUI app, and the libmpv-based player in `Player/` |
| `Sources/CMPV`, `Sources/CMediaInfo` | Module maps for the two C libraries |
| `Tests/MKVPipelineTests` | Unit tests and their small MKV fixtures |
| `Resources/`, `Scripts/` | App bundle metadata and icon, build and test scripts |

The icon is drawn in code: `swift Scripts/make-icon.swift` regenerates `Resources/AppIcon.icns`.
