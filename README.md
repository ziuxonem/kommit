<p align="center"><img src="pics/icon.png" width="128" height="128" alt="Kommit icon: two panes side by side on a blue tile, red removed lines on the left and green added lines on the right, with a green check mark"></p>

<h1 align="center">Kommit</h1>

<p align="center"><em>Kommit</em> is a small, fast git client for macOS: history on the left, the last commit and your new changes side by side, and a button on every hunk.</p>

<p align="center"><img src="pics/window.png" alt="Kommit window: the branch graph and history in the sidebar, a side-by-side diff of a file with Accept and Reject buttons on each hunk"></p>

It is pure Swift/SwiftUI with no third-party dependencies. It runs your own `git` for everything, so it works with any repository, and nothing leaves your Mac.

## Features

### History
- **Branch graph** with straight lanes and a dashed line from your uncommitted changes to the checked-out commit, as in Sublime Merge. Each lane has its own colour.
- **Click a commit** to see what it changed, compared with its parent. ↑ and ↓ move through the history.
- **Branches** from the menu at the top of the sidebar: switch, create, check out remote branches. Right-click a commit to check it out, branch from it or merge it.

### Diff
- **Side by side and aligned.** The left side is the latest commit (or the selected commit's parent), the right side is your working copy (or the selected commit), and matching lines sit on the same row.
- **Word-level highlights** mark exactly what changed inside a line, with line numbers for both sides.
- **One tab per file.** Tabs show whether a file is modified (M), staged (S) or new (?), and the commit message folds to a fixed height above them.
- **Wrap Long Lines** can be turned off in View (⌥Z) or Settings (⌘,) to keep every line on one row.

### Staging
- **Accept Hunk** stages it, **Reject Hunk** discards it, and staged hunks get **Unstage**. Click single lines to act on just those.
- **Whole files:** Accept File, Reject File, and for new files Trash or Ignore (adds the path to `.gitignore`).
- **Commit** with the message box above the diff (⌘↩).

### Fast
- **Git runs in the background,** so clicks never wait on it. Commits near the one you are looking at are loaded ahead of time, and the diff builds only the rows on screen, so even large files and long histories scroll smoothly.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Previous / next commit | ↑ / ↓ |
| Commit | ⌘↩ |
| Refresh | ⌘R |
| Wrap long lines | ⌥Z |
| Hide or show sidebar | ⌃⌘S |
| Settings | ⌘, |

Kommit opens the repository you used last. To open another one, use the folder button in the sidebar, or pass a path: `open -a Kommit --args ~/code/project`.

## Download

Get the latest `Kommit-<version>.zip` from [Releases](../../releases), unzip it and move `Kommit.app` to Applications. Kommit isn't notarized by Apple, so macOS blocks the first launch. To allow it, open System Settings → Privacy & Security and click **Open Anyway**. Or run `xattr -dr com.apple.quarantine /Applications/Kommit.app` once.

## Requirements

- macOS 15 or later
- git (the Xcode Command Line Tools or Homebrew)

## Building

```sh
./build.sh               # build, install to /Applications and launch
scripts/release.sh       # universal build zipped to .build/dist/Kommit-<version>.zip
swift scripts/make_icon.swift   # redraw the icon
```

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md): free for personal and other noncommercial use.
