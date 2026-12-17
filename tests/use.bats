#!/usr/bin/env bats
load test_helper

@test "copies profile files into live location" {
  run_cli_ok fork default
  run_cli_ok new clean
  run_cli_ok use clean

  # New profile has minimal seeded config
  [ -f "$CLAUDE_CODE_HOME/settings.json" ]
  [ -f "$HOME/.claude.json" ]
  [[ "$(cat "$HOME/.claude.json")" == "{}" ]]
}

@test "switches back restores files" {
  run_cli_ok fork default
  run_cli_ok new clean
  run_cli_ok use clean
  run_cli_ok use default

  [ -f "$CLAUDE_CODE_HOME/settings.json" ]
  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
}

@test "auto-saves current profile before switching" {
  run_cli_ok fork default
  # fork auto-activates default
  echo '{"changed_while_active": true}' > "$CLAUDE_CODE_HOME/settings.json"
  run_cli_ok new other <<< y
  # new auto-saves default before activating other

  local dir="$(profile_dir default)"
  grep -q '"changed_while_active"' "$dir/settings.json"
}

@test "sets current profile marker" {
  run_cli_ok fork default
  run_cli_ok use default

  [ -f "$CLAUDE_PROFILE_HOME/.current" ]
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = "default" ]
}

@test "no-op when already active" {
  run_cli_ok fork default
  run_cli_ok use default
  run_cli use default
  [ "$status" -eq 0 ]
  [[ "$output" == *"already active"* ]]
}

@test "fails on nonexistent profile" {
  run_cli use nonexistent
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found"* ]]
}

@test "use: clears .claude.json when target profile has none" {
  run_cli_ok fork with-mcp
  run_cli_ok new no-mcp
  # Switch away so auto-save of no-mcp is done
  run_cli_ok use with-mcp
  [ -f "$HOME/.claude.json" ]

  # Remove the stored home file from no-mcp AFTER auto-save has run
  rm -f "$(profile_dir no-mcp)/.claude-profile-home.json"

  run_cli_ok use no-mcp
  # .claude.json should be gone since no-mcp profile doesn't have it
  [ ! -f "$HOME/.claude.json" ]
}

@test "MCP config switches correctly" {
  run_cli_ok fork default
  run_cli_ok new nomcp
  run_cli_ok use nomcp
  # New profile has minimal seeded .claude.json (no MCP servers)
  [[ "$(cat "$HOME/.claude.json")" == "{}" ]]

  run_cli_ok use default
  [ -f "$HOME/.claude.json" ]
  grep -q '"mcpServers"' "$HOME/.claude.json"
}

@test "use: reloads active profile when live config was lost" {
  run_cli_ok fork default

  # Simulate an interrupted switch: live state gone, .current still set
  rm -rf "$CLAUDE_CODE_HOME"
  mkdir -p "$CLAUDE_CODE_HOME"
  rm -f "$HOME/.claude.json"

  run_cli use default
  [ "$status" -eq 0 ]
  [ -f "$CLAUDE_CODE_HOME/settings.json" ]
  grep -q '"effortLevel"' "$CLAUDE_CODE_HOME/settings.json"
  [ -f "$HOME/.claude.json" ]
}

@test "use: recovers an interrupted switch without corrupting the previous profile" {
  # Two profiles with distinct content, work active
  echo '{"who": "home"}' > "$CLAUDE_CODE_HOME/settings.json"
  mkdir -p "$CLAUDE_CODE_HOME/todos"
  echo "home todo" > "$CLAUDE_CODE_HOME/todos/t.md"
  run_cli_ok fork home
  run_cli_ok new work
  echo '{"who": "work"}' > "$CLAUDE_CODE_HOME/settings.json"
  mkdir -p "$CLAUDE_CODE_HOME/todos"
  echo "work todo" > "$CLAUDE_CODE_HOME/todos/t.md"

  # Simulate `use home` dying mid-load: auto-save of work completed...
  mv "$CLAUDE_CODE_HOME/settings.json" "$(profile_dir work)/settings.json"
  rm -rf "$(profile_dir work)/todos"
  mv "$CLAUDE_CODE_HOME/todos" "$(profile_dir work)/todos"
  cp "$HOME/.claude.json" "$(profile_dir work)/.claude.json"
  # ...then home's load moved only settings.json before the crash
  rm -f "$HOME/.claude.json"
  mv "$(profile_dir home)/settings.json" "$CLAUDE_CODE_HOME/settings.json"
  echo "use home" > "$CLAUDE_PROFILE_HOME/.op-in-progress"

  run_cli use home
  [ "$status" -eq 0 ]
  [[ "$output" == *"interrupted"* ]]

  # home fully live
  grep -q '"who": "home"' "$CLAUDE_CODE_HOME/settings.json"
  grep -q "home todo" "$CLAUDE_CODE_HOME/todos/t.md"
  [ -f "$HOME/.claude.json" ]
  # work profile intact — not polluted by home's partial files
  grep -q '"who": "work"' "$(profile_dir work)/settings.json"
  grep -q "work todo" "$(profile_dir work)/todos/t.md"
}

@test "use: deleted ~/.claude.json does not resurrect after a switch round-trip" {
  run_cli_ok fork alpha
  run_cli_ok fork beta
  run_cli_ok use alpha

  rm -f "$HOME/.claude.json"
  run_cli_ok use beta <<< y
  run_cli_ok use alpha

  [ ! -f "$HOME/.claude.json" ]
}

@test "use: rejects unexpected extra argument" {
  run_cli_ok fork alpha
  run_cli_ok fork beta

  run_cli use alpha beta
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unexpected argument"* ]]
}

@test "use: recovers a switch interrupted during the outgoing save without deleting the source's data" {
  echo '{"who":"A"}' > "$CLAUDE_CODE_HOME/settings.json"
  mkdir -p "$CLAUDE_CODE_HOME/agents"
  echo 'AGENT-A' > "$CLAUDE_CODE_HOME/agents/a.md"
  run_cli_ok fork A
  run_cli_ok new B
  run_cli_ok use A

  # Simulate `use B` dying mid outgoing-save of A: settings.json already moved
  # into A's profile dir and gone from live, agents/ not yet moved. The
  # saving-phase marker is written BEFORE the first destructive move.
  mv "$CLAUDE_CODE_HOME/settings.json" "$(profile_dir A)/settings.json"
  printf 'op=use\nphase=saving\nsource=A\ntarget=B\n' > "$CLAUDE_PROFILE_HOME/.op-in-progress"

  run_cli use B
  [ "$status" -eq 0 ]
  [[ "$output" == *"interrupted"* ]]

  # A's sole copy of settings.json survived — not deleted by an exact-sync save
  grep -q '"who":"A"' "$(profile_dir A)/settings.json"
  grep -q 'AGENT-A' "$(profile_dir A)/agents/a.md"
  # The switch to B completed
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = "B" ]
}

@test "use: recovery at the save/load boundary keeps the target profile's .claude.json intact" {
  echo '{"mcp":"SRC"}' > "$HOME/.claude.json"
  run_cli_ok fork src
  run_cli_ok new dst
  echo '{"mcp":"DST"}' > "$HOME/.claude.json"
  run_cli_ok save dst
  run_cli_ok use src        # dst locked with DST config, src active with SRC

  # Simulate `use dst` interrupted at the save->load boundary. The fix leaves
  # live fully empty at that point (the outgoing --move clears ~/.claude.json
  # too), so recovery has nothing of src's to leak into dst.
  find "$CLAUDE_CODE_HOME" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  rm -f "$HOME/.claude.json"
  printf 'op=use\nphase=loading\nsource=src\ntarget=dst\n' > "$CLAUDE_PROFILE_HOME/.op-in-progress"

  run_cli use dst
  [ "$status" -eq 0 ]
  # dst's stored MCP config was never overwritten by src's
  grep -q '"mcp":"DST"' "$(profile_dir dst)/.claude-profile-home.json"
  grep -q '"mcp":"DST"' "$HOME/.claude.json"
}

@test "use: summary shows live contents after target profile is moved thin" {
  run_cli_ok fork alpha
  run_cli_ok fork beta

  run_cli use alpha
  [[ "$status" -eq 0 \
    && "$output" == *"Active profile: alpha"* \
    && "$output" == *"settings.json"* \
    && "$output" == *"skills"* \
    && "$output" == *".claude.json"* ]]
}

@test "switch review: lists changes before saving and leaves both profiles alone on refusal" {
  run_cli_ok fork home
  run_cli_ok new work
  run_cli_ok use home
  local before
  before="$(git -C "$(profile_dir home)" rev-parse HEAD)"
  ln -s "$HOME/.claude.json" "$(profile_dir work)/linked.json"
  mkdir -p "$CLAUDE_CODE_HOME/skills/code review ✓"
  echo private > "$CLAUDE_CODE_HOME/skills/code review ✓/SKILL.md"
  echo secret > "$CLAUDE_CODE_HOME/settings.json"
  rm "$CLAUDE_CODE_HOME/skills/my-skill/SKILL.md"

  run_cli use work <<< n

  [ "$status" -ne 0 ]
  [[ "$output" == *"Added"*"skills/code review ✓/SKILL.md"* ]]
  [[ "$output" == *"Modified"*"settings.json"* ]]
  [[ "$output" == *"Deleted"*"skills/my-skill/SKILL.md"* ]]
  [[ "$output" == *"Save changes to home and switch to work? [y/N]"*"ancelled"* ]]
  [[ "$output" != *private* && "$output" != *secret* ]]
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = home ]
  [ "$(git -C "$(profile_dir home)" rev-parse HEAD)" = "$before" ]
  [ ! -e "$(profile_dir home)/settings.json" ]
  [ -L "$(profile_dir work)/linked.json" ]
  [ -f "$(profile_dir work)/settings.json" ]
  [ "$(cat "$CLAUDE_CODE_HOME/settings.json")" = secret ]
  [ -f "$CLAUDE_CODE_HOME/skills/code review ✓/SKILL.md" ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.lock" ]
}

@test "switch review: only explicit consent saves an added skill, even with --force" {
  run_cli_ok fork home
  run_cli_ok fork work
  mkdir -p "$CLAUDE_CODE_HOME/skills/review"
  echo review > "$CLAUDE_CODE_HOME/skills/review/SKILL.md"
  run_cli switch home --force </dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"[y/N]"* ]]
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = work ]

  run_cli switch home <<< Yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"skills/review/SKILL.md"*"[y/N]"*"Active profile: home"* ]]
  [ "$(git -C "$(profile_dir work)" show HEAD:skills/review/SKILL.md)" = review ]
  [ ! -e "$CLAUDE_CODE_HOME/skills/review" ]
}

@test "switch review: new and fork cancel before creating a destination on Enter" {
  run_cli_ok fork work
  echo changed > "$HOME/.claude.json"
  local command
  for command in new fork; do
    run_cli "$command" other <<< ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"Modified"*".claude.json"*"[y/N]"* ]]
    [ ! -e "$(profile_dir other)" ]
    [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = work ]
    [ "$(cat "$HOME/.claude.json")" = changed ]
    grep -q mcpServers "$(profile_dir work)/.claude-profile-home.json"
    [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
  done
}

@test "switch review: runtime changes need no consent or temporary transcript copies" {
  run_cli_ok fork home
  run_cli_ok fork work
  local path
  for path in projects/foo/chat.jsonl cache/item skills/.trash/old feedback/drafts/draft; do
    mkdir -p "$CLAUDE_CODE_HOME/${path%/*}"
    touch "$CLAUDE_CODE_HOME/$path"
    chmod 000 "$CLAUDE_CODE_HOME/$path"
  done
  run_cli use home </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"[y/N]"* ]]
  [ -f "$(profile_dir work)/projects/foo/chat.jsonl" ]
}

@test "switch review: inspection failure stops before the save marker" {
  run_cli_ok fork home
  run_cli_ok fork work
  chmod 000 "$CLAUDE_CODE_HOME/settings.json"
  run_cli use home <<< y
  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not inspect unsaved changes"* ]]
  [ -f "$CLAUDE_CODE_HOME/settings.json" ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = work ]
}

@test "switch review: a profile with no initial commit still requires consent" {
  run_cli_ok fork home
  git config --global commit.gpgsign true
  git config --global gpg.program "$HOME/no-signer"
  run_cli_ok fork work
  [[ "$output" == *"history skipped"* ]]
  run_cli use home </dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"Added"*"settings.json"*"[y/N]"* ]]
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = work ]
}

@test "switch review: a broken skill link beside trash stops before moving live files" {
  run_cli_ok fork work
  mkdir "$CLAUDE_CODE_HOME/skills/.trash"
  ln -s "$HOME/missing" "$CLAUDE_CODE_HOME/skills/broken"

  run_cli new home <<< y
  [ "$status" -ne 0 ]
  [ -f "$CLAUDE_CODE_HOME/settings.json" ]
  [ -L "$CLAUDE_CODE_HOME/skills/broken" ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
}

@test "switch review: inaccessible project memory is not treated as a deletion" {
  local project="$CLAUDE_CODE_HOME/projects/repo"
  mkdir -p "$project/memory"
  echo durable > "$project/memory/MEMORY.md"
  run_cli_ok fork work
  chmod 000 "$project"
  run_cli new home <<< y
  chmod 700 "$project"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not inspect"* ]]
  [ -f "$project/memory/MEMORY.md" ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
}

@test "switch review: applies refreshed ignore rules without changing the stored policy" {
  run_cli_ok fork work
  local policy="$(profile_dir work)/.gitignore"
  cat > "$policy" <<'POLICY'
/custom
# BEGIN claude-profile managed: history-policy=1
/obsolete
# END claude-profile managed
POLICY
  echo private > "$CLAUDE_CODE_HOME/custom"
  echo pending > "$CLAUDE_CODE_HOME/obsolete"

  run_cli new home </dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"Added"*"obsolete"* && "$output" != *"custom"* ]]
  grep -Fxq /obsolete "$policy"
  [ ! -e "$(profile_dir home)" ]
}

@test "switch review: editing an already listed file while the prompt is open invalidates consent" {
  run_cli_ok fork work
  local log="$BATS_TEST_TMPDIR/preview" response="$BATS_TEST_TMPDIR/response"
  echo initial > "$CLAUDE_CODE_HOME/settings.json"
  mkfifo "$response"
  (
    for i in {1..200}; do
      if grep -qF '[y/N]' "$log" 2>/dev/null; then
        echo later > "$CLAUDE_CODE_HOME/settings.json"
        echo y
        exit 0
      fi
      sleep 0.05
    done
    exit 1
  ) > "$response" &
  local writer=$! result=0
  bash "$CLAUDE_PROFILE" fork home < "$response" > "$log" 2>&1 || result=$?
  wait "$writer"
  [ "$result" -ne 0 ]
  [ "$(cat "$CLAUDE_CODE_HOME/settings.json")" = later ]
  grep -q effortLevel "$(profile_dir work)/settings.json"
  [ ! -e "$(profile_dir home)" ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
}

@test "switch review: leaves no scratch copy of read-only directories after cancellation" {
  run_cli_ok fork work
  local skill="$CLAUDE_CODE_HOME/skills/readonly"
  mkdir "$skill"
  echo private > "$skill/SKILL.md"
  chmod 500 "$skill"
  run_cli new home <<< n
  chmod 700 "$skill"
  [ "$status" -ne 0 ]
  [[ "$output" == *"readonly/SKILL.md"* ]]
  [ -z "$(find "$CLAUDE_PROFILE_HOME" -name '.live-diff.*' -print -quit)" ]
}

@test "switch review: cancellation leaves no split index in the profile repository" {
  run_cli_ok fork work
  local dir="$(profile_dir work)"
  git -C "$dir" config core.splitIndex true
  echo changed > "$CLAUDE_CODE_HOME/settings.json"
  run_cli new home <<< n
  [ "$status" -ne 0 ]
  [[ "$output" == *"Modified"*"settings.json"* ]]
  [ -z "$(find "$dir/.git" -name 'sharedindex.*' -print -quit)" ]
}

@test "switch review: a missing repository still previews live files before saving" {
  run_cli_ok fork work
  mv "$(profile_dir work)/.git" "$BATS_TEST_TMPDIR/saved-repo"
  echo changed > "$CLAUDE_CODE_HOME/settings.json"
  run_cli new home <<< n
  [ "$status" -ne 0 ]
  [[ "$output" == *"Added"*"settings.json"*"[y/N]"* ]]
  [ ! -e "$(profile_dir work)/.git" ]
  [ ! -e "$(profile_dir home)" ]
}

@test "switch review: a live directory that cannot be listed is not empty recovery state" {
  run_cli_ok fork work
  rm "$HOME/.claude.json"
  chmod 100 "$CLAUDE_CODE_HOME"
  run_cli new home <<< y
  chmod 700 "$CLAUDE_CODE_HOME"
  [ "$status" -ne 0 ]
  [ ! -e "$CLAUDE_PROFILE_HOME/.op-in-progress" ]
  [ ! -e "$(profile_dir home)" ]
  [ "$(cat "$CLAUDE_PROFILE_HOME/.current")" = work ]
}
