# CLAUDE.md

Development guide for `claude-profile` — a bash CLI tool for switching between Claude Code configurations.

## CRITICAL: User Data Protection

**This tool manages real user configuration files (`~/.claude/`, `~/.claude.json`). A bug or careless test can destroy a user's MCP servers, settings, agents, skills, and keybindings with NO way to recover.**

### Rules — no exceptions

1. **NEVER run `claude-profile` commands against the real `$HOME`** — not for testing, not for demos, not for "quick checks". Always use an isolated environment.
2. **NEVER run `rm -rf` on `~/.local/share/claude-profile`** or any real user path during development.
3. **ALL testing happens in bats** (which isolates `$HOME` automatically) or in a manually isolated env:
   ```bash
   export HOME=$(mktemp -d)
   unset CLAUDE_CONFIG_DIR
   export CLAUDE_CODE_HOME="$HOME/.claude"
   export CLAUDE_PROFILE_HOME="$HOME/.local/share/claude-profile"
   mkdir -p "$CLAUDE_CODE_HOME"
   git config --global user.name test && git config --global user.email test@test
   # NOW you can safely run claude-profile commands
   ```
4. **If you need to demonstrate the tool to a user**, show the bats test output or use the isolated env pattern above. Do NOT run against their real config.

### Why this matters

During early development, manual testing in the real `$HOME` destroyed a user's MCP server configuration. The backup was also deleted by `rm -rf ~/.claude/__profiles__`. The data was unrecoverable. This must never happen again.

## Architecture

```
claude-profile              # Entrypoint: source modules + dispatch commands
VERSION                     # Single source of truth for the release version
lib/
  config.sh                 # Constants, XDG path resolution, seed defaults
  output.sh                 # Colors, info/ok/warn/err helpers
  profile_safety.sh         # Profile path confinement and symlink repair
  state.sh                  # get_current, set_current, backup, validation helpers
  files.sh                  # Full-directory operations between profiles and live paths
  git.sh                    # Git history: init, commit, resolve ref
  restore.sh                # Filtered restore apply and transactional rollback
commands/
  profile.sh                # new, fork, use, save, deactivate
  info.sh                   # list, current, show, edit, delete
  history.sh                # history, diff, restore
  ui.sh                     # statusline
tests/
  test_helper.bash          # Shared setup: isolated $HOME, run_cli helpers
  <command>.bats            # One test file per command
  isolation.bats            # Cross-cutting isolation tests
completions/
  claude-profile.zsh        # Zsh tab completions
  claude-profile.bash       # Bash tab completions
```

### Key principles

- **One file = one responsibility**. Commands are in `commands/`, shared logic in `lib/`.
- **Profile path confinement and stored symlink repair live in `lib/profile_safety.sh`**. It is a lower-level dependency of both `lib/git.sh` and `lib/files.sh`; it must not call into either module.
- **Persistent profile/live snapshot mutations go through `lib/files.sh`**. Never change live payload directly in command files — use `_snapshot_current`, `_save_current_to`, `_load_profile_to_live`, `_restore_from_backup`, `_seed_profile`. Read-only diff snapshots may use a scratch directory.
- **Shared Git safety, history policy, status, and commit transactions live in `lib/git.sh`**. Restore-specific tree filtering, worktree application, and rollback live in `lib/restore.sh`; command files handle validation, read-only queries, messaging, and orchestration.
- **Profiles are independent copies, not symlinks**. Switching copies/moves the entire `~/.claude/` directory.
- **The original backup (`.pre-profiles-backup/`) is never overwritten or deleted by normal profile operations** after creation. It's the safety net.
- **Profiles are stored in XDG-compliant location** (`~/.local/share/claude-profile/`), separate from `~/.claude/`. Startup refuses a store nested inside `~/.claude/` (or the reverse) — the switch loops would destroy the store.
- **Mutating commands take an exclusive lock** (`$PROFILES_DIR/.lock`, with stale-lock takeover) so concurrent invocations can't interleave rm/mv on the same live files.
- **The destructive phase of `use`/`new`/`restore`/`deactivate` is bracketed by an `.op-in-progress` marker.** After a crash mid-switch, `use` sweeps the partially moved files back into the marker's target profile before anything can auto-save them into the wrong profile; other mutating commands refuse to run until recovered. `deactivate` completes its own interrupted restore.
- **Auto-saves are exact snapshots**: entries (and `~/.claude.json`) deleted from the live state are also removed from the profile copy, so deletions don't resurrect on the next switch. An entirely empty live state is never saved.
- **Live paths honor `CLAUDE_CONFIG_DIR`**: when non-empty, it selects both the directory and its nested `.claude.json`. Otherwise `CLAUDE_CODE_HOME` overrides the directory only, defaulting to `$HOME/.claude`, and the home file stays at `$HOME/.claude.json`. Empty values are unset. Both overrides, if non-empty, must canonically resolve to the same directory or startup fails before writes. Keep one stable live directory per store; independent configurations need separate stores even when used sequentially, because the active marker and original backup are shared within a store.
- **The resolved `.claude.json`** is stored under the reserved profile name `.claude-profile-home.json`. With `CLAUDE_CONFIG_DIR`, exclude its nested `.claude.json` from ordinary payload operations to prevent duplicate copies. With default paths, a live file literally named `~/.claude/.claude.json` remains the payload entry `.claude.json`, separate from `$HOME/.claude.json`. A startup migration (`.format` stamp) moves profiles written under the older flat layout; changing path overrides does not migrate configurations or stores.
- **The top-level `VERSION` file is the version source of truth**. `lib/config.sh` reads it at runtime; installers and Homebrew formulas must ship it with the runtime files.
- **Stores bind to their live paths** via `.live-paths`, written atomically under the lock before storing configuration, not on invalid commands. Compare the canonical live directory and JSON parent plus filename before writes or migration; do not bind to the target of a JSON symlink. Old unbound stores with saved state refuse relocated JSON because released versions always managed `$HOME/.claude.json`; default-JSON upgrades may adopt the selected directory. `CLAUDE_CONFIG_DIR` must be absolute, and live directories cannot be `$HOME`, `/`, or an ancestor of `$HOME`.
- **A dangling managed JSON symlink is not a nonempty live state for crash recovery**. Copy-mode saves validate broken links before the emptiness check; otherwise a dangling link could cause an empty live tree to erase a recovered profile.

### Full-directory snapshots

Profiles snapshot the **entire** resolved live directory plus the resolved `.claude.json` (by default `~/.claude/` and `~/.claude.json`). There is no item-level tracking for switching — every file is captured, with the resolved `.claude.json` stored separately under its reserved name. Git history selectively versions configuration plus durable memory (`agent-memory/**` and `projects/*/memory/**`), while project transcripts and the other listed bulk paths remain untracked. The managed `.gitignore` and explicit staging policy must stay in sync.

During `use` (switch), pass `--move` to `_save_current_to` and `_load_profile_to_live` for speed. During `save`/`fork`, don't — let them copy.

### Storage location resolution

Priority: `CLAUDE_PROFILE_HOME` > `XDG_DATA_HOME/claude-profile` > `$HOME/.local/share/claude-profile`

### Seed templates

`new` creates profiles seeded from `.seed/` (user-editable). Falls back to built-in defaults in `SEED_NAMES`/`SEED_CONTENTS` (config.sh) if `.seed/` doesn't exist. `install.sh` creates `.seed/` with defaults.

### deactivate / deactivate --keep

`deactivate --keep` detaches from profiles without restoring the backup — the user's current config stays as-is. This is the migration path for when native profiles arrive. Regular `deactivate` restores from `.pre-profiles-backup/`; it also works while detached (after `--keep`) — if the live config is non-empty, differs from the backup, and isn't saved in any profile, it is first preserved as a generated `detached-<timestamp>` profile. While detached, `use`/`new` refuse to overwrite a live config that isn't saved in any profile — `fork` preserves it, `--force` discards it.

## Development workflow — TDD

**All changes must follow TDD: write the test first, then implement.**

### Adding a new feature

1. **Write the failing test first**

   Create or edit `tests/<command>.bats`:

   ```bash
   #!/usr/bin/env bats
   load test_helper

   @test "rename: changes profile name" {
     run_cli_ok fork original
     run_cli_ok rename original new-name

     [ ! -d "$(profile_dir original)" ]
     [ -d "$(profile_dir new-name)" ]
   }

   @test "rename: fails on nonexistent" {
     run_cli rename nope other
     [ "$status" -ne 0 ]
     [[ "$output" == *"not found"* ]]
   }

   @test "rename: refuses to rename active profile" {
     run_cli_ok fork active
     run_cli_ok use active
     run_cli rename active other
     [ "$status" -ne 0 ]
   }
   ```

2. **Run the test — confirm it fails**

   ```bash
   bats tests/rename.bats
   ```

3. **Implement the feature**

   - Add command function in the appropriate `commands/*.sh` file (or create a new one)
   - Add shared logic to `lib/*.sh` if needed
   - Add the command to the dispatch `case` in `claude-profile`
   - Add to completions in `completions/`

4. **Run the test — confirm it passes**

   ```bash
   bats tests/rename.bats
   ```

5. **Run the full suite — confirm nothing broke**

   ```bash
   bats tests/
   ```

6. **NEVER verify manually against real `$HOME`** — if bats tests pass, the feature works. If you need additional confidence, use the isolated env pattern from the top of this file.

### Writing tests

Tests use [bats-core](https://github.com/bats-core/bats-core). Each test gets a fully isolated `$HOME` in a temp directory — the real `~/.claude/` is never touched.

**The isolated environment provides:**
- `$HOME` → `/tmp/.../home/` (unique per test, auto-cleaned)
- Inherited `$CLAUDE_CONFIG_DIR` is cleared; tests that exercise it set an isolated path
- `$CLAUDE_CODE_HOME` → `$HOME/.claude/`
- `$CLAUDE_PROFILE_HOME` → `$HOME/.local/share/claude-profile/`
- `~/.claude/settings.json` with realistic content
- `~/.claude/skills/my-skill/SKILL.md`
- `~/.claude/agents/` (empty directory)
- `~/.claude.json` with MCP server config
- Git identity configured (`user.name`, `user.email`)

**Test helpers** (defined in `test_helper.bash`):

| Helper | Purpose |
|--------|---------|
| `run_cli <args>` | Run claude-profile, populates `$status` and `$output` |
| `run_cli_ok <args>` | Run and assert exit 0 (prints debug info on failure) |
| `profile_dir <name>` | Returns profile directory path |
| `backup_dir` | Returns `.pre-profiles-backup` path |

**Test conventions:**

- One `.bats` file per command (matches `commands/*.sh` structure)
- Test names describe behavior, not implementation: `"auto-saves before switching"` not `"calls _save_current_to"`
- Each test is independent — no shared state between tests
- Test both the happy path AND error cases (missing args, nonexistent profiles, duplicates)
- For git history tests, make a change before `save` — git skips commits with no diff

**Example patterns:**

```bash
# Testing a command succeeds and produces correct state
@test "creates profile with expected files" {
  run_cli_ok fork myprofile
  [ -f "$(profile_dir myprofile)/settings.json" ]
}

# Testing error handling
@test "fails with helpful message on bad input" {
  run_cli some-command
  [ "$status" -ne 0 ]
  [[ "$output" == *"Usage"* ]]
}

# Testing isolation between profiles
@test "changing one profile doesn't affect another" {
  run_cli_ok fork alpha
  run_cli_ok fork beta
  run_cli_ok use alpha
  echo '{"only_alpha": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok use beta
  ! grep -q '"only_alpha"' "$CLAUDE_CODE_HOME/settings.json"
}

# Testing git history
@test "save creates a commit with the message" {
  run_cli_ok fork default
  run_cli_ok use default
  echo '{"changed": true}' > "$CLAUDE_CODE_HOME/settings.json"   # Must change something!
  run_cli_ok save -m "My change"
  local log
  log="$(git -C "$(profile_dir default)" log --oneline)"
  [[ "$log" == *"My change"* ]]
}
```

## Commands reference

```bash
bats tests/             # Run all tests
bats tests/fork.bats    # Run tests for one command
bats tests/ --tap       # TAP output for CI
```

## Git hooks

The repo ships a version-controlled `pre-push` hook (`hooks/pre-push`) that runs
the full bats suite and **blocks the push if any test fails**. Activate it once
per clone:

```bash
./scripts/setup-hooks.sh    # sets core.hooksPath=hooks
```

Bypass in an emergency with `git push --no-verify`. The hook errors out if `bats`
isn't installed rather than silently letting an unverified push through.

## Releasing

Version is defined in the top-level `VERSION` file. This is the best-fit convention for this Bash CLI: it avoids hard-coding the release in shell source and avoids implying a Node/npm package with `package.json`. `lib/config.sh` reads `VERSION` at runtime. When creating a new release, **always keep the file version, git tag, and Homebrew formula in sync**:

1. Update `VERSION`
2. Commit the change
3. Tag with the matching version: `git tag vX.Y.Z`
4. Push both: `git push origin main --tags`
5. Get the new tarball SHA256:
   ```bash
   curl -sL https://github.com/yarikleto/claude-profile/archive/refs/tags/vX.Y.Z.tar.gz | shasum -a 256
   ```
6. Update the Homebrew tap formula (`url` and `sha256`) in `yarikleto/homebrew-claude-profile`:
   ```bash
   cd "$(brew --repository)/Library/Taps/yarikleto/homebrew-claude-profile"
   # Edit Formula/claude-profile.rb — update url and sha256.
   # Keep: libexec.install "lib", "commands", "VERSION"
   git add Formula/claude-profile.rb && git commit -m "Update to vX.Y.Z" && git push
   ```

Never create a git tag without updating `VERSION` first — `claude-profile version` must match the tag. See `docs/homebrew-tap-setup.md` for full details.

## Code style

Write for the next reader: someone debugging a data-loss report with no context on why the
code is shaped this way.

### Comments

The code already says *what*. A comment earns its place only by saying *why*, and only when
the reader cannot recover that from the code itself.

**Delete on sight:**

- A comment that paraphrases the line under it — `# Copy everything from CLAUDE_DIR` above a `cp` loop.
- A function header that restates the function name — `# Require a profile name` above `_require_name`.
- Step labels inside a function: `# Pre-validate`, `# Clear the directory`, `# Auto-save before switching`.
- Decorative banners (`# ─── Dispatch ───`) in source. Module boundaries are files, not
  ASCII rules. Exception: in a long flat `.bats` file a banner that names an invariant
  (`# ─── Original backup is never modified ───`) is the only grouping `@test` blocks
  get — keep those.
- Commented-out code. Git remembers it.

**Keep — this is what comments are for:**

- Safety and ordering invariants: why deletion propagation runs *before* the move loop; why the
  phase marker is written *before* the first destructive `mv`.
- Crash-recovery reasoning: what an interrupted operation leaves on disk, and which command repairs it.
- Portability workarounds: why `_canonical_path` exists instead of `realpath`.
- Why the obvious simpler approach is wrong: why canonical paths are compared instead of raw
  strings; why `commit-tree` + `update-ref` instead of `git commit`.
- Non-obvious bash/git semantics: `[{]` avoiding the interval-expression meaning of `\{`; a
  linked-worktree `commondir` being a text redirect rather than a symlink.

**Keep them short.** One or two sentences. If the reasoning needs a paragraph it belongs in
`docs/architecture.md` — leave a pointer, not the derivation. State an invariant once at its
definition, not again at every call site.

**`#` is not always a comment.** These are load-bearing *data*, and tests assert on them
byte-for-byte:

- `lib/config.sh` — `GITIGNORE_CONTENT`, `LEGACY_GITIGNORE_CONTENT`, and the
  `# BEGIN claude-profile managed:` / `# claude-profile-history:` markers
- `install.sh` / `uninstall.sh` — the `# >>> claude-profile completions >>>` rc-file markers
- Any `#` inside a quoted string or heredoc, plus `#!` shebangs and `# shellcheck` directives

Never bulk-edit comments with a regex over `^\s*#`. Change one reviewed block at a time, then
confirm nothing but comments moved:

```bash
git diff -U0 -- claude-profile lib commands install.sh | grep -E '^[-+]' | grep -vE '^(\+\+\+|---)|^[-+][[:space:]]*(#|$)'
```

Empty output means no code changed. Follow it with `bash -n` on every touched file — deleting
a comment can leave an `if`/`else` branch empty, which is a syntax error that `bats` reports
far less clearly.

### Readable Bash

Let naming carry the meaning so the comment doesn't have to:

- `cmd_<name>()` — a user-facing command, one per dispatch entry.
- `_<verb>_<noun>()` — an internal helper; the leading `_` means "not part of the CLI surface".
- `_assert_*` fails on violation; `_ensure_*` makes it so and is idempotent; `_require_*`
  validates an argument; `_is_*` / `_*_nonempty` return a status and print nothing. Pick the
  prefix that matches the behavior and the function needs no header comment.
- Declare every function-local with `local`. Modules are sourced into one shell, so an
  unlocalized variable is a global shared by every command.

Keep functions small enough to hold in your head. Past ~60 lines, look for the seam — usually
validation, destructive phase, reporting. `cmd_restore` reads as orchestration precisely
because `_restore_apply_tree` and `_restore_profile_after_failure` live in `lib/restore.sh`.

Respect the module boundaries in Architecture: `lib/profile_safety.sh` never calls into
`lib/git.sh` or `lib/files.sh`, and command files never mutate live payload directly.

Quote every expansion (`"$dir"`, `"${dst:?}/$base"`). The `:?` guard on a path passed to
`rm -rf` is not optional — an empty variable there deletes the wrong tree.

Validate before the destructive step, never after: a check that runs once the live files are
cleared cannot save anything. Report failures through `err` plus a non-zero return. Reach for
`|| true` only where failure is genuinely expected, and say which case in a short comment.

Prefer one obvious way over a clever one. A reader who has to re-derive a pipeline before they
can judge whether it is safe will not notice that it isn't.

## Common pitfalls

- **`set -euo pipefail`**: Don't use `[[ cond ]] && action` — if the condition is false, the script exits. Use `if/then/fi`.
- **Git in tests**: The isolated `$HOME` has no git config by default — `test_helper.bash` sets `user.name` and `user.email`. If you add new test files, always `load test_helper`.
- **Testing against real `$HOME`**: NEVER. See the top of this file. Use bats or the isolated env pattern. There is no exception to this rule.

<!-- CODEGRAPH_START -->
## CodeGraph

In repositories indexed by CodeGraph (a `.codegraph/` directory exists at the repo root), reach for it BEFORE grep/find or reading files when you need to understand or locate code:

- **MCP tool** (when available): `codegraph_codegraph_explore` answers most code questions in one call — the relevant symbols' verbatim source plus the call paths between them, including dynamic-dispatch hops grep can't follow. Name a file or symbol in the query to read its current line-numbered source. If it's listed but deferred, load it by name via tool search.
- **Shell** (always works): `codegraph explore "<symbol names or question>"` prints the same output.

If there is no `.codegraph/` directory, skip CodeGraph entirely — indexing is the user's decision.

OpenCode puts the MCP server's key in front of each tool's name, so it lists this tool as `codegraph_codegraph_explore` where other agents list `codegraph_explore`; if the server is registered under another key, that key replaces the first `codegraph_`.
<!-- CODEGRAPH_END -->
