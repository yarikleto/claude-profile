# Switch confirmation implementation plan

> **For agentic workers:** Use superpowers:executing-plans for this single task.

**Goal:** Review pending changes and require consent before switching.

**Architecture:** Share the active diff with the switch commands. Keep the
decision before any auto-save or switch marker under the existing lock.

**Tech Stack:** Bash, Git, bats-core

**Spec:** [Switch confirmation](../specs/2026-12-17-switch-confirmation-design.md)

## Global constraints

Use isolated Bats homes. Keep copy and move operations in lib/files.sh.

## Review focus

- Declining must preserve both profiles and pending edits.
- Missing input must cancel even with --force.
- Excluded data alone must switch without prompting.
- A failed inspection must stop the switch.
- Empty live state during recovery must never look like mass deletion.

## Task 1 — Confirm pending changes

- [x] Add cases in tests/use.bats for all four commands. Check cancellation
  with `[ "$status" -ne 0 ]`, an unchanged HEAD, current name, live files and
  absent marker. Check explicit approval saves the outgoing skill.
- [x] Run `bats tests/use.bats` and verify the missing prompt fails.
- [x] Share active status from commands/history.sh. Avoid copying transcripts
  and caches. Add `_confirm_switch_save current target` to commands/profile.sh,
  returning success only for a clean state or consent.
- [x] Supply affirmative input for existing switch fixtures with edits.
  Update README.md, docs/architecture.md and claude-profile help.
- [x] Run Bash syntax checks, focused tests and `bats tests/`. Require all
  tests to pass, including recovery and history policy.

## Verification

All 451 tests passed. An isolated Bash 3.2 terminal check verified the
colored preview, cancellation on Enter and approval with `yes`. Review
also covered preserving destination symlinks on cancellation and ignoring
unreadable files in `skills/.trash` and `feedback/drafts`.
