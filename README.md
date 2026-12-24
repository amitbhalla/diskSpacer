# diskSpacer

A native macOS app that maps what fills a folder and points out what you can clear and get back later.

It runs entirely on your Mac. The only network use is what you ask for: checking a Python requirements file against the package index, or fetching from your own git remote when you trim a repository.

## What it does

- **Map.** Every folder is a parcel sized by the space it takes, coloured by kind of file. Diagonal hatching marks what is safe to clear. The map and the numbers fill in while the scan runs.
- **Files.** A sortable list with size, dates and kind, hidden files included. Select several and move them to the Trash together.
- **Clean up.** Two lists. *Safe to remove* holds items that passed every check. *Your call* holds items where at least one check raised a question. Click an item to see each check and the command that brings it back.
- **Largest files.** The biggest files anywhere below the folder.
- **Removed.** Everything the app moved to the Trash, with Put Back.

## What counts as safe

An item is offered as safe only if all of its checks pass. Some examples:

| Item | Has to be true |
|---|---|
| `node_modules` | npm's or pnpm's record matches the lockfile, version by version, every package comes from a public registry or GitHub, nothing else sits in the folder, and no file was changed, added or moved in after the install |
| Python environment | A requirements or lock file pins every installed package at its installed version, every file belongs to a package, and every file still has the checksum it was installed with |
| Rust `target` | Only cargo's profile folders are offered, every file in them follows cargo's naming, and the source code is there. Everything else in `target` stays |
| Download caches (npm, npx, pip, Homebrew, pnpm, Playwright, node-gyp, cargo, Chrome) and Xcode's shared module caches | Every file follows the tool's own naming, or is unchanged since the download finished |
| Any of them | No program has it open, it is not tracked by git, and no background job, shell file or command link points into it |

The lists say what is allowed, not what looks wrong. Anything diskSpacer does not recognise moves the item to *Your call*.

Two limits to know about. A change made to a Node package within a minute of its download can be missed if you install something else afterwards, and so can a whole package folder that you replaced with your own copy. A requirements file you wrote yourself is not checked online, so diskSpacer cannot know whether a package has been withdrawn since.

Some things are always *Your call*, because they can hold copies of any kind of file and no check can tell those from your own: Swift, Xcode and web build folders, video previews, simulator data, and caches of tools not listed above. They are usually fine to remove. Look inside first.

The checks run again right before removal. If anything changed, the item is skipped.

"Frees" is what you really get back. APFS clones and hard links share space with other copies, so this can be much less than the size on disk.

## Safety limits

- Removing means moving to the Trash. The app can only erase items it put there itself, and it identifies them by file ID, not by name.
- Put Back never overwrites anything. After a git trim it refuses if you have new branches, commits, stashes or staged files.
- System folders, your home folder and its main folders, keys, mail, photo libraries, data of macOS apps and synced data are blocked, also through links and different capitalisation.
- Removing something by hand shows a warning if it has work that is not committed or pushed, `.env` files or databases.

Still, keep a backup. No check can know what matters to you.

## Python environments without a requirements file

**Create requirements.txt** records the exact installed versions next to the environment. An existing file is never overwritten. If [uv](https://github.com/astral-sh/uv) is installed, the app also checks that every version can still be downloaded.

## Git repositories

- **Pack** compresses loose objects. It deletes nothing, not even unreachable commits.
- **Trim** keeps the current version and leaves older ones on the server. It asks the server first, and is refused if any commit, tag, stash or other reference exists only on your Mac. The old history goes to the Trash.

## Build

Needs macOS 26 or later and Xcode 26.4 or later.

```sh
scripts/build_app.sh            # builds dist/diskSpacer.app
scripts/build_app.sh install    # also copies it to /Applications
swift test                      # uses temporary folders only
```

To scan protected places such as Mail or other apps' data, allow diskSpacer under System Settings, Privacy & Security, Full Disk Access.

There is also a command-line version, `dscli`. Run it without arguments for its commands.
