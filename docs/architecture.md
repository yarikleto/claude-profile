# Architecture

## Overview

`claude-profile` is a bash CLI tool that switches between independent copies of Claude Code's configuration. It works by copying the entire `~/.claude/` directory in and out of profile directories — no symlinks, no daemons, no background processes. Paths in this document show the defaults; `CLAUDE_CONFIG_DIR` relocates the live directory and `.claude.json` as described below.

```
User runs            claude-profile use review
                            │
                            ▼
                ┌───────────────────────┐
                │  Save current profile │  ← auto-save before switch
                │  (full directory)     │
                └───────────┬───────────┘
                            │
                            ▼
                ┌───────────────────────┐
                │  Load new profile     │  ← restore from profile dir
                │  (full directory)     │
                └───────────┬───────────┘
                            │
                            ▼
                ┌───────────────────────┐
                │  Update .current      │
                └───────────────────────┘
```

## Source layout

```
claude-profile              # Entrypoint: sources modules, dispatches commands
lib/
  config.sh                 # Constants, XDG path resolution, SEED defaults
  output.sh                 # Colors, info/ok/warn/err helpers
  profile_safety.sh         # Profile path confinement and symlink repair
  state.sh                  # get_current, set_current, backup, validation, seed
  files.sh                  # Snapshot/load operations between profiles and live paths
  git.sh                    # Git history: init, commit, resolve ref
  restore.sh                # Filtered restore apply and transactional rollback
commands/
  profile.sh                # new, fork, use, save, deactivate
  info.sh                   # list, current, show, edit, delete
  history.sh                # history, diff, restore
  ui.sh                     # statusline install/uninstall
tests/
  test_helper.bash          # Shared setup: isolated $HOME, run_cli helpers
  *.bats                    # One test file per command + isolation + security
completions/
  claude-profile.zsh        # Zsh tab completions
  claude-profile.bash       # Bash tab completions
install.sh                  # Install binary, modules, completions, seed, statusline
uninstall.sh                # Remove binary, modules, completions
```

## Disk layout

Profiles are stored in an XDG-compliant location, separate from `~/.claude/`:

```
~/.claude/                                  ← "live" location, what Claude Code reads
├── settings.json                           ← from active profile
├── CLAUDE.md                               ← from active profile
├── agents/                                 ← from active profile
├── projects/                               ← from active profile
├── plugins/                                ← from active profile
├── history.jsonl                           ← from active profile
└── ...

~/.local/share/claude-profile/              ← everything claude-profile owns
├── .current                                # one line: name of active profile
├── .seed/                                  # templates for `new` (user-editable)
│   ├── settings.json
│   └── .claude.json                        # template for ~/.claude.json
├── .pre-profiles-backup/                   # original state backup
│   ├── settings.json
│   ├── CLAUDE.md
│   ├── projects/
│   ├── .claude-profile-home.json           # stored copy of ~/.claude.json
│   └── ...
├── statusline.sh                           # statusline script for Claude Code
├── default/                                # a profile
│   ├── .git/                               #   version history
│   ├── .gitignore                          #   describes the history policy
│   ├── settings.json
│   ├── CLAUDE.md
│   ├── agents/
│   ├── projects/
│   ├── plugins/
│   ├── history.jsonl
│   ├── .claude-profile-home.json           #   stored copy of ~/.claude.json
│   └── ...
└── code-review/                            # another profile
    └── ...
```

### Storage location resolution

Priority: `CLAUDE_PROFILE_HOME` > `XDG_DATA_HOME/claude-profile` > `$HOME/.local/share/claude-profile`

### Live configuration resolution

A non-empty `CLAUDE_CONFIG_DIR` selects both the live directory and its nested
`.claude.json`. Otherwise, the legacy `CLAUDE_CODE_HOME` override selects the live
directory, defaulting to `$HOME/.claude`, and the home file stays at
`$HOME/.claude.json`. Empty values are treated as unset. When both variables are
non-empty, startup requires them to resolve to the same directory before any
write; conflicts advise unsetting `CLAUDE_CODE_HOME`.

The store location is independent of the live directory. Each store needs one
stable live directory: independent configurations need separate
`CLAUDE_PROFILE_HOME` values even when used sequentially, because the active
marker and original backup belong to the store. `.live-paths` atomically records
the canonical directory and JSON location before storing configuration, using two
NUL-separated paths. Writers check it before locking and again under the lock,
before migrations. Live `show` and `diff` also require a match; a mismatched
read-only command does not run migrations. The JSON parent is canonicalized
without following the final file symlink, which saves may materialize. Old
unbound stores with saved state refuse a relocated JSON: released versions always
managed `$HOME/.claude.json`. Default-JSON upgrades can adopt the selected
directory when storing configuration; invalid commands do not bind a store.
Path overrides do not migrate
existing live files or stores or replace the original backup; upgrades from a
release that ignored `CLAUDE_CONFIG_DIR` should capture that custom configuration
with `fork` in a fresh store before switching.

By default, the home-level `~/.claude.json` file lives in `$HOME`, outside `~/.claude/`.
Alongside MCP server configuration it holds the signed-in account record,
per-project state such as trust decisions and MCP server approvals, and the
global config keys `/config` writes — so seeding it as `{}` in a new profile
resets onboarding and folder trust, not just MCP. It is stored as
`.claude-profile-home.json` inside each profile directory and copied to/from
the resolved `.claude.json` location on switch. When `CLAUDE_CONFIG_DIR` is set,
its `.claude.json` is excluded from ordinary directory payload operations so it
is stored and restored only through that reserved name. With default paths,
this reserved name is disjoint from a live
payload file literally named `~/.claude/.claude.json`, which is stored at the
profile root as `.claude.json`. Before format 2, the home-level file used that
root `.claude.json` path; startup migration moves legacy stores to the reserved
name.

Loading a default-layout profile into `CLAUDE_CONFIG_DIR` refuses a payload
`.claude.json`: it would collide with the resolved home file. The profile remains
untouched. The same check applies before saves and history restore, including
inactive profiles. The two JSON sources must be preserved and explicitly
converted in a copy; older custom-directory stores may have their real account
in the payload file. See [migration guidance](configuration.md#migrating-stores-with-two-json-files).

## Full-directory snapshots

Profiles snapshot the **entire** `~/.claude/` directory. There is no distinction
between "managed items" and "bulk items" for copying or moving. A managed
`.gitignore` describes which paths participate in profile history; staging also
enforces the same boundary explicitly so nested ignore files cannot hide memory
or re-include runtime data and credential files.

Lines outside the managed block remain in the file for ordinary paths, but
they cannot override this boundary. Durable memory and disposable session data
therefore have the same history behavior regardless of custom, nested, or
global ignore rules.

Git-tracked (configuration and durable memory):
- Everything not in `.gitignore`.
- Explicitly, both `agent-memory/**` and `projects/*/memory/**`.

Git-ignored (runtime data and credentials, still copied/moved):
- Everything under `projects/` except each project's `memory/` subtree.
- `plans/`, `tasks/`, `plugins/`, `history.jsonl`, `file-history/`, `shell-snapshots/`,
  `sessions/`, `session-env/`, `paste-cache/`, `image-cache/`, `uploads/`,
  `usage-data/`, `debug/`, `backups/`, `cache/`, `downloads/`, `chrome/`,
  `feedback-bundles/`, `feedback/drafts/`, `skills/.trash/`, `jobs/`, and `daemon/`.
- `stats-cache.json`, `remote-settings.json`, `policy-limits.json`,
  `policy-limits.json.stamp.json`, `.last-cleanup`, `.last-update-result.json`,
  `settings.json.bak`, `settings.json.bak.*`, `.credentials.json`, and
  `.credentials.json.*`.
- Legacy `todos/`, `statsig/`, and `logs/`; removing their exclusions would start
  versioning leftover session data on upgrade.

`HISTORY_EXCLUDED_PATHS` in `lib/config.sh` defines these root-relative paths and
patterns once. It generates the managed ignore rules and supplies Git staging,
read-only diffs, and restore filtering. Exclusions also cover descendants when
a listed file path is a directory. Ordinary nested names such as
`skills/example/cache/` remain eligible for history. Memory staging remains an
explicit inclusion independent of ignore rules.

History policy 3 refreshes the managed block during each profile save/init,
including automatic saves, without changing store format 3. The next successful
save removes excluded paths from its private index and publishes a commit;
snapshot files are preserved. Older commits and objects are not rewritten or
pruned. Diff filters excluded paths even against legacy history, and restore
preserves current credentials and checkpoint files even if its target tracked
them. This does not redact secrets embedded in configuration or memory.

Store format 3 refreshes the tool-managed ignore block in existing profile
repositories without staging or committing. Startup must not commit during this
migration: the active profile can be moved-thin, with its tracked payload living
in `~/.claude/`, so `git add -A` would record false deletions. The next normal
save repopulates the profile before committing its first memory baseline.
Mutating commands migrate while holding the normal exclusive lock. Read-only
commands make one non-blocking migration attempt and skip it during contention,
then release any optional lock before running a log, pager, or diff.

The generated policy carries a history marker. Restore points with that marker
have exact memory semantics, including deletions. For an older restore point,
memory absence is unknowable because those paths were ignored, so restore
preserves current memory and warns. The root `.gitignore` itself is never rolled
back. Restore also filters excluded paths from historical trees, even if an
older bug or manual force-add tracked them, so current transcripts and caches
remain untouched. A target-only path that collides with current untracked,
custom-ignored content causes restore to stop before changing the worktree.
Embedded Git repositories in allowed paths also stop restore because an outer
gitlink does not contain their worktree data. After applying a target, restore
verifies its final history commit; if that commit cannot be recorded, it rolls
the profile back to the complete safety tree instead of reporting success.

## Command flows

### `fork <name>`

Creates a new profile from the current live state.

```
1. _ensure_original_backup()     ← one-time backup + seed creation
2. Auto-save current profile     ← if one is active (cp)
3. mkdir profile dir
4. _snapshot_current()           ← cp ~/.claude/ + ~/.claude.json as .claude-profile-home.json
5. _git_init()                   ← init Git with managed history policy
6. set_current()
```

### `new <name>`

Creates a clean empty profile.

```
1. _ensure_original_backup()
2. _guard_detached_live_state()  ← refuse if the live state isn't saved anywhere
3. Auto-save current profile     ← --move (since we're switching away)
4. mkdir profile dir
5. _seed_profile()               ← copy from .seed/ or built-in defaults
6. _git_init()
7. _load_profile_to_live()       ← cp from profile to live
8. set_current()
```

### `use <name>` (switch)

The core operation. Uses `--move` for speed.

```
1. _guard_detached_live_state()         ← refuse if the live state isn't saved anywhere
2. _validate_profile_for_load(target)   ← pre-check before destructive ops
3. _save_current_to(current, --move)
   ├── mv all items: ~/.claude/ → current profile dir
   ├── cp ~/.claude.json → current/.claude-profile-home.json
   └── git commit
4. _load_profile_to_live(new, --move)
   ├── clear ~/.claude/
   ├── mv items: new profile dir → ~/.claude/
   ├── cp new/.claude-profile-home.json → ~/.claude.json
5. set_current(new)
```

### `save [-m msg]`

Explicit save. Uses `cp` (user continues working).

```
1. _save_current_to(current)
   ├── cp all items: ~/.claude/ → profile dir
   ├── cp ~/.claude.json → current/.claude-profile-home.json
   └── git commit
```

### `deactivate`

Restores original state from backup.

```
1. Verify backup exists
2. If a profile is active:
   └── _save_current_to(current, --move)       ← save profile one last time
3. If detached live state is non-empty, differs from the backup,
   and isn't saved in any profile:
   └── _snapshot_current(detached-...) + _git_init(detached-...)
4. _restore_from_backup()                      ← cp from .pre-profiles-backup to live
5. clear_current()
```

### `deactivate --keep`

Detaches without restoring backup. Migration path for native profiles.

```
1. _save_current_to(current)    ← save (cp) to profile dir
2. clear_current()
```

After this: live files are untouched, `.current` is gone. Claude Code sees normal config. Re-entering later with `use`/`new` is guarded — see "Auto-save before switch" under Safety design.

## Key modules

### `lib/config.sh`

Defines constants and path resolution:

- `VERSION` — read from the top-level `VERSION` file
- `PROFILES_DIR` — resolved via `CLAUDE_PROFILE_HOME` > `XDG_DATA_HOME` > default
- `CLAUDE_DIR` — non-empty `CLAUDE_CONFIG_DIR`, then `CLAUDE_CODE_HOME`, then `$HOME/.claude`
- Live `.claude.json` — inside non-empty `CLAUDE_CONFIG_DIR`, otherwise `$HOME/.claude.json`
- `SEED_NAMES` / `SEED_CONTENTS` — fallback seed templates
- `HISTORY_EXCLUDED_PATHS` — root-relative runtime and credential paths kept out of history
- `GITIGNORE_CONTENT` — managed policy for durable memory vs session data, generated from `HISTORY_EXCLUDED_PATHS`

### `lib/profile_safety.sh`

Lower-level safety primitives shared by file and Git operations:

- `_assert_profile_path_safe` — reject symlinked roots and paths outside the store
- `_materialize_profile_symlink` — safely replace one link with an independent copy
- `_repair_profile_symlinks` — find and materialize links in stored payloads

This module depends only on output and configuration helpers. Both `lib/git.sh`
and `lib/files.sh` depend on it; `lib/git.sh` no longer calls into
`lib/files.sh`.

### `lib/files.sh`

Persistent profile/live snapshot and load operations. **Commands never mutate
live payload directly.** Read-only diff snapshots use an isolated scratch
repository.

| Function | Used by | Behavior |
|----------|---------|----------|
| `_seed_profile` | `new` | Copy .seed/ or defaults to profile |
| `_snapshot_current` | `fork`, `deactivate`, backup | cp ~/.claude/ + ~/.claude.json to dst |
| `_save_current_to` | `use`, `save`, `deactivate` | cp/mv ~/.claude/ to dst + git commit |
| `_live_state_nonempty` | `use`, `new` (guard), `deactivate` | Anything unsaved to lose in the live state? |
| `_live_state_equals_dir` | `use`, `new` (guard), `deactivate` | Byte-compare live state to a profile-shaped dir |
| `_validate_profile_for_load` | `use` | Pre-check safety before destructive ops |
| `_load_profile_to_live` | `use`, `new`, `restore` | cp/mv profile to ~/.claude/ |
| `_restore_from_backup` | `deactivate` | Load from .pre-profiles-backup |
| `_show_summary` | `fork`, `use` | Display profile contents |

### `lib/state.sh`

Profile state management:

- `get_current` / `set_current` / `clear_current` — read/write `.current` file
- `_ensure_original_backup` — one-time backup + seed dir creation
- `_validate_profile_name` — prevents path traversal, flag injection

### `lib/git.sh`

Git operations for version history:

- `_git_init` — init repo, write managed `.gitignore`, enforce policy, initial commit
- `_git_commit` — enforce policy + transactionally commit (no-op if unchanged)
- `_git_resolve_ref` — resolve commit hash or date string to a commit
- `_git_history_path_is_excluded` — match a root-relative path against `HISTORY_EXCLUDED_PATHS`
- `_git_diff_history` — `git diff` with excluded paths filtered, so legacy commits never display them

Commit staging uses a private index. The commit object is prepared first, the
complete index is atomically published, and only then is `HEAD` advanced with a
compare-and-swap ref update. Staging failures leave the real index untouched;
an interruption cannot leave a new `HEAD` paired with a stale index. Inactive
`diff` additionally uses a private object directory, so read-only inspection
does not leave unreachable blobs in the profile repository.

Before any profile Git operation, `.git` must be a real in-profile directory
with no symlinked metadata or external worktree redirect. This prevents a
corrupt or planted Git directory from redirecting saves into another
repository.

### `lib/restore.sh`

Transactional restore primitives:

- build a filtered target tree containing configuration and durable memory
- reject untracked-path and embedded-repository collisions before applying it
- apply and clean literal paths in bounded batches
- restore `HEAD` with compare-and-swap and rematerialize the safety tree after
  failure

Restore deliberately spans Git refs, the index, and profile files, so these
operations stay together here. `commands/history.sh` handles validation,
read-only history queries, messaging, and orchestration.

### `commands/profile.sh`

Core operations: `new`, `fork`, `use`, `save`, `deactivate`. All follow the same pattern:
1. Validate input
2. Ensure backup exists
3. Guard: refuse if the live state isn't saved anywhere (`use`/`new`)
4. Auto-save current profile if needed
5. Perform the operation
6. Update `.current`

### `commands/ui.sh`

Statusline integration. Creates `statusline.sh` which reads JSON from stdin (Claude Code provides session data) and outputs model name + active profile. Uses the same 3-tier path resolution to find `.current`.

## Safety design

### Original backup

Created once by `_backup_raw_state()` on first `fork` or `new`. Normal profile operations do not overwrite or delete it. Contains the full snapshot of `~/.claude/` + `~/.claude.json`. This is the "factory reset" — `deactivate` restores from here.

### Auto-save before switch

Before saving the outgoing profile, `use` (also `switch`), `new` and `fork`
call `_confirm_switch_save` under the lock. They share the active `diff`
comparison against the last commit. A scratch worktree holds live configuration
and project memory, with a private Git index and object directory. The preview
works even when a previous switch moved the profile's files into live storage.

The scratch copy uses the same refreshed ignore rules as the save. If a
profile has no repository, the preview compares against an empty history.
After an affirmative answer, the command repeats the comparison and checks
the staged Git tree ID as well as the path list. This detects edits to an
already listed file while the user was reading the prompt. The store lock
only coordinates claude-profile commands, so quit external writers before
switching.

Cancellation happens before the switch marker, payload moves or destination
creation. Recovery skips the preview when live state is empty, matching the
empty-save guard. `deactivate` keeps its existing automatic save.

When nothing would auto-save the live state — no profile is current (detached after `deactivate`), or `.current` names a profile dir that no longer exists — `use` and `new` refuse to proceed (`_guard_detached_live_state` in `commands/profile.sh`). They go ahead only with `--force`, when the live state is empty, when it is byte-identical to the original backup, or when the backup was created by that very command (first run — the fresh backup captures the live state). `fork <name>` preserves a detached live state as a profile and re-attaches. Plain `deactivate` preserves detached live state automatically as a generated `detached-...` profile before restoring the original backup.

### Pre-validation before destructive switch

`cmd_use` calls `_validate_profile_for_load` BEFORE saving the current profile.
Valid symlinks in the target are materialized as independent copies. If that
repair fails, or the target contains unreadable entries or broken symlinks, the
switch is aborted before any live files are moved.

### Symlink protection

- `_validate_profile_for_load` materializes valid profile symlinks and rejects
  broken links before destructive operations
- `_load_profile_to_live` accepts only non-symlink entries after validation
- `_snapshot_current` follows symlinks at the source (user's live files are trusted) via `cp -RL`
- Profile name validation rejects `..`, `/`, leading `.` or `-`

## Testing

All tests use [bats-core](https://github.com/bats-core/bats-core) with full filesystem isolation. Each test gets its own `$HOME` in a temp directory — the real `~/.claude/` is never touched.

Test files map to source structure:

| Test file | Tests for |
|-----------|-----------|
| `bulk.bats` | Large data dir isolation (projects, plugins, history, etc.) |
| `fork.bats` | `fork` command |
| `new.bats` | `new` command + seed templates |
| `use.bats` | `use` (switch) command |
| `save.bats` | `save` command |
| `deactivate.bats` | `deactivate` + `--keep` |
| `history.bats` | `history`, `diff`, `restore` |
| `isolation.bats` | Cross-cutting isolation guarantees |
| `security.bats` | Path traversal, symlink attacks |
| `data_safety.bats` | Data integrity through operations |
| `install.bats` | `install.sh` |
| `uninstall.bats` | `uninstall.sh` |

## Releasing

1. Update `VERSION`
2. Commit
3. `git tag vX.Y.Z`
4. `git push origin main --tags`
5. Update homebrew formula SHA in `yarikleto/homebrew-claude-profile`

The VERSION file and git tag must always match.
