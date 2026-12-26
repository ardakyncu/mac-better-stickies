A scratchpad that lives on your Mac's desktop. For Apple silicon and Intel Macs running macOS 15 or later.

### Install

1. Download `DesktopPad-VERSION.zip` below and unzip it.
2. Move `DesktopPad.app` to your Applications folder and open it.

DesktopPad is not notarized by Apple, so macOS blocks it the first time you open it. To allow it, go to **System Settings → Privacy & Security** and click **Open Anyway**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/DesktopPad.app
```

Then press ⌃⌥N to start a note.
