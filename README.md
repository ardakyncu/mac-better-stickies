<p align="center">
  <img src="assets/icon.png" width="128" alt="DesktopPad icon: a yellow note with one line ticked">
</p>

<h1 align="center">DesktopPad</h1>

<p align="center">
  A scratchpad that lives on your Mac's desktop.<br>
  Press a key, write it down, press Esc. It is not another notes app.
</p>

<p align="center">
  <a href="https://github.com/ardakyncu/mac-better-stickies/releases/latest"><img src="https://img.shields.io/github/v/release/ardakyncu/mac-better-stickies" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-blue" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/price-free-brightgreen" alt="Free">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="MIT License"></a>
</p>

<p align="center">
  <img src="assets/demo.gif" width="570" alt="Writing a checklist on the pad, collapsing it to a small pill, and changing its theme">
</p>

## Why

Apple's Stickies has the right idea and an old look. Every note is a separate window, and they soon cover the screen or get lost behind other windows. So small notes end up in a big notes app, between folders and documents.

DesktopPad keeps them in one place. The pad sits on your desktop behind your windows, comes to the front when you press ⌃⌥N, and goes back when you press Esc.

## Features

- **One key away.** ⌃⌥N opens the pad over any app, with the cursor in a new note. You can choose another shortcut.
- **Saved as you type.** There is no save button and nothing to name.
- **Checklists, tables, code and images.** Tables add up their numbers. Markdown works as you type it.
- **Search everything**, archived notes included.
- **Small when you want.** Click the top to collapse the pad to a pill. Pull a note out to keep it in its own window.
- **Tidies itself.** Notes you have not touched for 14 days move to the archive. You can change this or turn it off.
- **Plain by default, yours if you like.** Six themes, any font, any paper colour, and a colour for each note.
- **Works without a mouse**, and with VoiceOver.
- **Private and free.** No account, no ads, no data collection, nothing to buy.

## Requirements

macOS 15 Sequoia or later, on Apple silicon or Intel.

## Installation

### Download

1. Download `DesktopPad-x.y.z.zip` from the [latest release](https://github.com/ardakyncu/mac-better-stickies/releases/latest).
2. Unzip it and move `DesktopPad.app` to your Applications folder.
3. Open DesktopPad. The pad appears on your desktop, and its icon in the menu bar.

DesktopPad is open source but not notarized by Apple, so macOS blocks it the first time you open it. To allow it, go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run:

```bash
xattr -dr com.apple.quarantine /Applications/DesktopPad.app
```

To update, quit DesktopPad and replace the app with the new one. Your notes and settings stay.

### Build from source

This needs Swift 6, which comes with Xcode 16 or later and with its Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/ardakyncu/mac-better-stickies.git
cd mac-better-stickies
./build.sh
open build/DesktopPad.app
```

To keep it, move `build/DesktopPad.app` to your Applications folder. Apps you build yourself are not blocked by macOS.

## Usage

The first time, a small window shows you three things to try. Everything else is in the menu bar icon and in the icons that appear when you point at a note.

| Keys | Result |
| --- | --- |
| ⌃⌥N | Bring the pad to the front, or send it back |
| Esc | Send the pad back to the desktop |
| ⌘K | Show everything you can do with this note |
| ⌘N, ⌘F | New note, search |
| ⌘Return | Tick or untick the box on this line |
| ⌘P, ⌘O | Pin the note to the top, pull it out |
| ⌃⌘↑, ⌃⌘↓ | Move the note up or down |
| ⌃⌘A, ⇧⌘⌫ | Archive the note, delete it |
| ⇧⌘A | Open the archive |
| ⌘, | Change how the pad looks |

Type `[] ` for a checklist, `- ` for a list, `**bold**` for bold, or `| Item | Cost |` and Return for a table.

## Your notes

Notes are stored on your Mac in `~/Library/Application Support/DesktopPad`. Nothing leaves your Mac unless you turn on sync.

- **Sync.** Turn on **Sync with iCloud Drive** in the menu to share notes between your Macs. They are saved as text files in a folder named Desktop Pad in your own iCloud Drive. If you edit a note on two Macs at once, both versions are kept.
- **Export.** **Export All Notes…** saves every note as a Markdown file with its images, so you can always leave.

## Uninstall

Turn off **Open at Login** if you turned it on, quit DesktopPad from its menu and delete the app. To delete your notes as well, remove `~/Library/Application Support/DesktopPad`.

## Alternatives

- **Stickies** comes with every Mac. It is a good choice if you want many separate notes spread over the screen.
- **Apple Notes** is better for long notes, folders, sharing, and notes on your iPhone.

## License

DesktopPad is released under the [MIT License](LICENSE).
