# furu3

> One command to spin up a dev workspace for any branch — git worktree + Claude session, wired together.

A small macOS CLI that turns "I want to work on branch X" into a single command: it creates a git worktree and opens a new tab in your current terminal (Terminal.app, iTerm2, Ghostty or cmux) with a named Claude session running in it, the tab titled after the branch. Removing worktrees is just as easy — with safety checks so you don't throw away uncommitted or unpushed work.

furu3 is written in Swift. All of the logic lives in the **Furu3Core** library, so a macOS app can be built on the same code later; the `furu3` CLI is a thin layer over it.

## What it does

- **`create`** — fetches `origin`, adds a git worktree, creates (or reuses) a branch, then opens a new terminal tab in the worktree running Claude (resuming a prior session for that branch if one exists).
- **`remove`** — tears down one or more worktrees and deletes their branches, refusing if any work would be lost.
- **`list`** — lists worktrees with their base branch, upstream and creation time (or as JSON).
- **`prune`** — cleans up stale worktree metadata and orphaned branches whose directories no longer exist.

## Requirements

- **macOS 15** or later
- **Xcode 16** or later (to build)
- **Claude CLI** (`claude`) on your `PATH`
- **git** 2.31+

## Install

```bash
git clone git@github.com:M-ZubairAhmed/furu3.git
cd furu3
make install                 # builds a release binary and copies it to ~/.local/bin/furu3
make install PREFIX=/usr/local # or somewhere else (may need sudo)
```

`make uninstall` removes it. You can also open `Furu3.xcodeproj` in Xcode and run the `furu3` scheme.

## Usage

```text
furu3 [-C <repo>] <command> [options]
```

`-C <repo>` points at the git repository to operate on, like `git -C`. Without it, furu3 uses the current directory.

### create

```bash
# New branch from the latest origin/main
furu3 create MM-1234-fix-bug

# New branch from a different base, in another repo
furu3 -C ~/code/myrepo create --base release-9.0 feature/new-widget

# Don't open a terminal tab; just print the command to start Claude
furu3 create existing-branch --terminal none
```

Behavior:
- If the branch exists **locally**, it's checked out into the worktree as-is.
- If it exists only on `origin`, a local tracking branch is created from it.
- Otherwise, a new branch is created from `origin/<base>` (default `main`), fetching first so you start from the latest. Its upstream is set to `origin/<branch>`, so the first `git push` creates it.
- If the worktree already exists (at the usual path or anywhere else), it is reused.

The worktree lives at `<repo-parent>/<repo-name>-<branch-name>`, with `/` in branch names replaced by `-`.

`--terminal auto|cmux|ghostty|iterm|terminal|none` picks the terminal; `auto` (the default) detects the one you're running in.

### remove

```bash
# Safe: refuses if any worktree has work that would be lost
furu3 remove MM-1234-fix-bug

# Several at once — all-or-nothing
furu3 rm MM-1 MM-2 MM-3

# By path (as shown in the LocalPath column of 'list'); works for detached worktrees
furu3 rm --path ../myrepo-experiment

# Force: discards uncommitted / unpushed work
furu3 rm -f MM-1234-fix-bug
```

Without `--force`, every target is checked **before anything is removed**, and nothing is removed unless all of them are safe. A worktree is unsafe when:
- it has uncommitted changes (including untracked files);
- its branch is ahead of its upstream;
- its branch has no upstream (never pushed, or deleted on the remote) and has commits that exist on no other branch or remote — **unless** those changes were squash-merged into the base branch, which furu3 detects locally;
- it's detached and its HEAD isn't on any local or remote branch.

`--force` (`-f`) skips the checks, passes `--force` to `git worktree remove`, and keeps going if one target fails. The main worktree is never removed.

### list

```bash
furu3 list
furu3 ls --json
```

```text
┌──────────────┬────────────┬──────────────────┬────────────────┬───────────────────┐
│ BranchName   │ BaseBranch │ GitOrigin        │ CreatedAt      │ LocalPath         │
├──────────────┼────────────┼──────────────────┼────────────────┼───────────────────┤
│ main         │ -          │ origin/main      │ 01-12-26 09:00 │ .                 │
│ MM-1234-fix  │ main       │ origin/MM-1234-… │ 10-12-26 14:02 │ ../myrepo-MM-1234 │
└──────────────┴────────────┴──────────────────┴────────────────┴───────────────────┘
```

Sorted oldest first. A `!` before a branch means the directory name doesn't match the checked-out branch (e.g. someone ran `git checkout` inside the worktree). Base branch and creation time come from what `create` recorded, falling back to the branch reflog. Worktrees created by the old `mws.sh` keep their metadata.

### prune

```bash
furu3 prune --dry-run
furu3 prune
```

Runs `git worktree prune -v`, then deletes local branches whose worktree directory no longer exists (i.e. someone `rm -rf`'d the folder).

## Notes

- **New tab, not new window.** `create` opens a tab in the terminal you ran it from (detected via `$CMUX_WORKSPACE_ID` and `$TERM_PROGRAM`). Supported: Terminal.app, iTerm2, Ghostty and cmux (new workspace via the `cmux` CLI, no Accessibility permission needed). Anything else (e.g. the VS Code/Cursor integrated terminal) just prints the command to run.
- **Terminal.app and Ghostty need Accessibility permission** (System Settings → Privacy & Security → Accessibility) because the new tab is opened by sending Cmd-T (and, for Ghostty, typing the command).

## Development

```text
Furu3.xcodeproj         CLI target (furu3) + shared scheme
Sources/furu3/          CLI: argument parsing and output
Packages/Furu3Core/     Library: models, git operations, terminal launching, tests
scripts/                CLI smoke test
```

```bash
make test-core   # Swift Testing suite (unit + integration tests against throwaway git repos)
make test-cli    # builds furu3 and runs the end-to-end smoke test
make test        # both
```

Furu3Core's operations (`WorktreeManager.create/list/remove/prune`) are `async`, return `Codable` models and report progress through `Furu3Event` callbacks, so a SwiftUI app can link the package and drive the same code.

## Troubleshooting

- **"not inside a git repository"** — the `-C` path (or current directory) isn't a git repo.
- **"directory already exists"** on `create` — an old folder is in the way. Run `furu3 rm --path <dir>` if it's a worktree, `furu3 prune` if its metadata is stale, or move it aside.
