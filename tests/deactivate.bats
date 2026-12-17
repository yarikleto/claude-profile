#!/usr/bin/env bats
load test_helper

@test "restores original state" {
  run_cli_ok fork default
  run_cli_ok use default
  echo '{"modified": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok deactivate

  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
  ! grep -q '"modified"' "$CLAUDE_CODE_HOME/settings.json"
}

@test "auto-saves before restoring" {
  run_cli_ok fork default
  run_cli_ok use default
  echo '{"saved_before_deactivate": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok deactivate

  local dir="$(profile_dir default)"
  grep -q '"saved_before_deactivate"' "$dir/settings.json"
}

@test "clears current marker" {
  run_cli_ok fork default
  run_cli_ok use default
  run_cli_ok deactivate

  [ ! -f "$CLAUDE_PROFILE_HOME/.current" ]
}

@test "deactivate: errors if backup directory is missing instead of destroying files" {
  run_cli_ok fork default
  run_cli_ok use default
  rm -rf "$(backup_dir)"

  run_cli deactivate
  [ "$status" -ne 0 ]
  [[ "$output" == *"backup"* ]] || [[ "$output" == *"not found"* ]]
  [ -f "$CLAUDE_CODE_HOME/settings.json" ]
}

@test "no-op when no profile active" {
  run_cli deactivate
  [ "$status" -eq 0 ]
  [[ "$output" == *"No profile is active"* ]]
}

@test "deactivate: detached with missing backup reports it instead of claiming no profile" {
  run_cli_ok fork default
  run_cli_ok deactivate --keep
  rm -rf "$(backup_dir)"

  run_cli deactivate
  [ "$status" -ne 0 ]
  [[ "$output" == *"backup"* ]]
  [[ "$output" != *"No profile is active"* ]]
  # Live files untouched
  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
}

@test "deactivate: rejects unknown options" {
  run_cli deactivate --restore
  [ "$status" -ne 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "deactivate: restores original after keep and saves detached changes" {
  run_cli_ok fork default
  run_cli_ok deactivate --keep

  echo '{"detached": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok deactivate

  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
  ! grep -q '"detached"' "$CLAUDE_CODE_HOME/settings.json"
  [ ! -f "$CLAUDE_PROFILE_HOME/.current" ]

  local saved
  saved="$(find "$CLAUDE_PROFILE_HOME" -mindepth 1 -maxdepth 1 -type d -name 'detached-*' | head -1)"
  [ -n "$saved" ]
  grep -q '"detached"' "$saved/settings.json"
}

@test "deactivate: after keep does not duplicate unchanged saved profile" {
  run_cli_ok fork default
  echo '{"saved": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok deactivate --keep

  run_cli_ok deactivate

  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
  [ ! -f "$CLAUDE_PROFILE_HOME/.current" ]
  [ -z "$(find "$CLAUDE_PROFILE_HOME" -mindepth 1 -maxdepth 1 -type d -name 'detached-*')" ]
}

@test "deactivate: unreadable file nested in backup aborts before live state is touched" {
  run_cli_ok fork default
  mkdir -p "$(backup_dir)/skills/deep"
  echo '{}' > "$(backup_dir)/skills/deep/locked.json"
  chmod 000 "$(backup_dir)/skills/deep/locked.json"
  echo '{"live_marker": true}' > "$CLAUDE_CODE_HOME/settings.json"

  run_cli deactivate
  local st="$status"
  chmod 644 "$(backup_dir)/skills/deep/locked.json"

  [ "$st" -ne 0 ]
  # live state untouched
  grep -q '"live_marker"' "$CLAUDE_CODE_HOME/settings.json"
  [ -f "$HOME/.claude.json" ]
}

@test "deactivate: completes an interrupted restore without corrupting the profile" {
  run_cli_ok fork default
  echo '{"v2": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok save -m v2

  # Simulate deactivate dying after its auto-save, mid-restore:
  # live already moved out, backup partially copied back in
  find "$CLAUDE_CODE_HOME" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  rm -f "$HOME/.claude.json"
  cp "$(backup_dir)/settings.json" "$CLAUDE_CODE_HOME/settings.json"
  echo "deactivate" > "$CLAUDE_PROFILE_HOME/.op-in-progress"

  run_cli deactivate
  [ "$status" -eq 0 ]
  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
  [ -f "$HOME/.claude.json" ]
  [ ! -f "$CLAUDE_PROFILE_HOME/.current" ]
  # profile kept its own content — not polluted by the partial restore
  grep -q '"v2"' "$(profile_dir default)/settings.json"
}

@test "deactivate: recovers a deactivate interrupted during its outgoing save" {
  echo '{"who":"ORIGINAL"}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok fork base       # first command captures the backup = ORIGINAL
  echo '{"who":"P"}' > "$CLAUDE_CODE_HOME/settings.json"
  mkdir -p "$CLAUDE_CODE_HOME/agents"
  echo 'AGENT-P' > "$CLAUDE_CODE_HOME/agents/a.md"
  run_cli_ok fork P <<< y          # P active with {who:P}

  # Simulate deactivate dying mid outgoing-save of P: settings.json already
  # moved into P's profile and gone from live, agents/ not yet moved. The
  # saving-phase marker was written before the first destructive move.
  mv "$CLAUDE_CODE_HOME/settings.json" "$(profile_dir P)/settings.json"
  printf 'op=deactivate\nphase=saving\nsource=P\ntarget=\n' > "$CLAUDE_PROFILE_HOME/.op-in-progress"

  run_cli deactivate
  [ "$status" -eq 0 ]
  # P kept its sole copy — not exact-sync-deleted
  grep -q '"who":"P"' "$(profile_dir P)/settings.json"
  grep -q 'AGENT-P' "$(profile_dir P)/agents/a.md"
  # Original state restored and detached
  grep -q '"who":"ORIGINAL"' "$CLAUDE_CODE_HOME/settings.json"
  [ ! -f "$CLAUDE_PROFILE_HOME/.current" ]
}

@test "deactivate: refuses while a switch is interrupted" {
  run_cli_ok fork default
  echo "use default" > "$CLAUDE_PROFILE_HOME/.op-in-progress"

  run_cli deactivate
  [ "$status" -ne 0 ]
  [[ "$output" == *"interrupted"* ]]
}

@test "restores MCP config" {
  run_cli_ok fork default
  run_cli_ok new nomcp
  run_cli_ok use nomcp
  # New profile has minimal seeded .claude.json (no MCP servers)
  [[ "$(cat "$HOME/.claude.json")" == "{}" ]]

  run_cli_ok deactivate
  [ -f "$HOME/.claude.json" ]
  grep -q '"mcpServers"' "$HOME/.claude.json"
}

@test "deactivate: clears .claude.json when original backup had none" {
  # Remove the MCP config that test_helper sets up — simulate original state with no .claude.json
  rm -f "$HOME/.claude.json"

  run_cli_ok fork default
  # Now add an MCP config while profile is active
  echo '{"mcpServers": {"new": {"type": "http"}}}' > "$HOME/.claude.json"
  run_cli_ok save

  run_cli_ok deactivate

  # Original state had no .claude.json — it should be gone after restore
  [ ! -f "$HOME/.claude.json" ]
}

@test "--keep: keeps current config instead of restoring backup" {
  run_cli_ok fork default
  run_cli_ok use default
  echo '{"custom": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok deactivate --keep

  # Current config should be kept, not restored from backup
  grep -q '"custom"' "$CLAUDE_CODE_HOME/settings.json"
  ! grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
  # Profile marker should be cleared
  [ ! -f "$CLAUDE_PROFILE_HOME/.current" ]
}

@test "--keep: bulk items in both live AND profile after detach" {
  mkdir -p "$CLAUDE_CODE_HOME/projects/myproject"
  echo "important data" > "$CLAUDE_CODE_HOME/projects/myproject/file.txt"
  mkdir -p "$CLAUDE_CODE_HOME/todos"
  echo '{"task": 1}' > "$CLAUDE_CODE_HOME/todos/task1.json"

  run_cli_ok fork default
  run_cli_ok use default
  run_cli_ok deactivate --keep

  [ -f "$CLAUDE_CODE_HOME/projects/myproject/file.txt" ]
  [ -f "$CLAUDE_CODE_HOME/todos/task1.json" ]
  [ -f "$(profile_dir default)/projects/myproject/file.txt" ]
  [ -f "$(profile_dir default)/todos/task1.json" ]
}

@test "--keep: bulk items are restored to live" {
  mkdir -p "$CLAUDE_CODE_HOME/projects/myproject"
  echo "data" > "$CLAUDE_CODE_HOME/projects/myproject/file.txt"
  run_cli_ok fork default
  run_cli_ok use default
  run_cli_ok deactivate --keep

  # Bulk items should be back in live location
  [ -f "$CLAUDE_CODE_HOME/projects/myproject/file.txt" ]
}

@test "--keep: profile is saved before detaching" {
  run_cli_ok fork default
  run_cli_ok use default
  echo '{"keep_saved": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok deactivate --keep

  # Profile should have the latest state saved
  grep -q '"keep_saved"' "$(profile_dir default)/settings.json"
}
