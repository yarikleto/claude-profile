# history.sh — Git-based change tracking: history, diff, restore

cmd_history() {
  local name="${1:-$(get_current)}"
  _require_profile_name "$name" "claude-profile history [name]"
  _require_profile_exists "$name"

  local profile_dir="$PROFILES_DIR/$name"
  if [[ ! -e "$profile_dir/.git" && ! -L "$profile_dir/.git" ]]; then
    warn "No history for profile $(_pname "$name")"; return
  fi
  _git_require_safe_profile_repo "$profile_dir" || return 1

  echo -e "${CYAN}${BOLD}History: $name${NC}"
  echo ""
  git -C "$profile_dir" log --format="  %C(yellow)%h%C(reset) %C(dim)%ci%C(reset)  %s" --date=short
}

cmd_diff() {
  local name="" ref=""
  if [[ $# -gt 2 ]]; then
    err "Usage: claude-profile diff [name] [commit|date]"
    exit 1
  fi
  if [[ $# -eq 2 ]]; then
    # Two args are positional: <name> <ref> — never silently demote a
    # misspelled profile name to a ref
    name="$1" ref="$2"
    _validate_profile_name "$name"
    _require_profile_exists "$name"
  elif [[ $# -eq 1 ]]; then
    if [[ -d "$PROFILES_DIR/$1" ]]; then
      name="$1"
    else
      ref="$1"
    fi
  fi

  name="${name:-$(get_current)}"
  _require_profile_name "$name" "claude-profile diff [name] [commit|date]"

  local profile_dir="$PROFILES_DIR/$name"
  if [[ ! -e "$profile_dir/.git" && ! -L "$profile_dir/.git" ]]; then
    warn "No history for profile $(_pname "$name")"; return
  fi
  _git_require_safe_profile_repo "$profile_dir" || return 1

  if [[ -z "$ref" ]]; then
    _diff_unsaved "$name" "$profile_dir"
  else
    _diff_since_ref "$name" "$profile_dir" "$ref"
  fi
}

_snapshot_live_for_diff() {
  local dst="$1"
  local f base project child
  # In the preview subshell, unmatched globs must disappear so cp can reject dangling links.
  shopt -s nullglob
  for f in "$CLAUDE_DIR"/* "$CLAUDE_DIR"/.*; do
    base="${f##*/}"
    if _skip_live_entry "$base" || _git_history_path_is_excluded "$base"; then
      continue
    fi
    if [[ "$base" == projects && -d "$f" ]]; then
      # Switches move transcripts in place. Never duplicate them just to preview a save.
      [[ -r "$f" && -x "$f" ]] || return 1
      for project in "$f"/* "$f"/.[!.]* "$f"/..?*; do
        if [[ -d "$project" && ! -x "$project" ]] || [[ -L "$project" && ! -e "$project" ]]; then
          return 1
        fi
        if [[ -e "$project/memory" || -L "$project/memory" ]]; then
          mkdir -p "$dst/projects/${project##*/}" || return 1
          cp -RL "$project/memory" "$dst/projects/${project##*/}/memory" || return 1
        fi
      done
    elif [[ ( "$base" == skills && ( -e "$f/.trash" || -L "$f/.trash" ) ) ||
            ( "$base" == feedback && ( -e "$f/drafts" || -L "$f/drafts" ) ) ]]; then
      [[ -r "$f" && -x "$f" ]] || return 1
      mkdir -p "$dst/$base" || return 1
      for child in "$f"/* "$f"/.[!.]* "$f"/..?*; do
        if ! _git_history_path_is_excluded "$base/${child##*/}"; then
          cp -RL "$child" "$dst/$base/" || return 1
        fi
      done
    else
      cp -RL "$f" "$dst/$base" || return 1
    fi
  done
  if [[ -e "$CLAUDE_JSON_FILE" || -L "$CLAUDE_JSON_FILE" ]]; then
    cp -L "$CLAUDE_JSON_FILE" "$(_profile_home_json "$dst")" || return 1
  fi
}

_print_diff_changes() {
  local changes="$1"
  if [[ -n "$changes" ]]; then
    echo "$changes"
  else
    echo -e "  ${DIM}(no changes)${NC}"
  fi
}

# A move-loaded profile has no payload left. Compare live files with its
# committed tree using the private index and objects from _diff_git_status.
_active_diff_status() (
  local profile_dir="$1" mode="$2" tmp
  if [[ -d "$CLAUDE_DIR" && ( ! -r "$CLAUDE_DIR" || ! -x "$CLAUDE_DIR" ) ]]; then
    return 1
  fi
  # Recovery can leave live empty after sweeping the only copies back to disk.
  if [[ "$mode" == --review ]] && ! _live_state_nonempty; then
    return 0
  fi
  tmp="$(mktemp -d "$PROFILES_DIR/.live-diff.XXXXXX")" || return 1
  # cp preserves read-only directory modes, which would strand private files.
  trap 'find "${tmp:?}" -type d ! -perm -0200 -exec chmod u+w {} +; rm -rf -- "${tmp:?}"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if [[ ! -e "$profile_dir/.git" && ! -L "$profile_dir/.git" ]]; then
    _assert_profile_path_safe "$profile_dir"
    git -C "$tmp" init -q || return 1
  else
    if [[ "$mode" == --review ]]; then
      _git_require_safe_profile_repo "$profile_dir" || return 1
    fi
    GIT_DIR="$(_canonical_path "$profile_dir/.git")" || return 1
    GIT_WORK_TREE="$(_canonical_path "$tmp")" || return 1
    export GIT_DIR GIT_WORK_TREE
  fi
  if [[ -f "$profile_dir/.gitignore" && ! -L "$profile_dir/.gitignore" ]]; then
    cp "$profile_dir/.gitignore" "$tmp/.gitignore" || return 1
  fi
  _git_write_ignore_policy "$tmp" || return 1
  _snapshot_live_for_diff "$tmp" || return 1
  _diff_git_status "$tmp" "$mode"
)

_diff_unsaved() {
  local name="$1" profile_dir="$2" changes rc=0
  echo -e "${CYAN}${BOLD}Unsaved changes: $name${NC}"
  echo ""

  if [[ "$(get_current)" == "$name" ]]; then
    changes="$(_active_diff_status "$profile_dir" --display-only)" || rc=$?
  else
    changes="$(_diff_git_status "$profile_dir" --display-only)" || rc=$?
  fi
  if [[ "$rc" -ne 0 ]]; then
    err "Could not inspect unsaved changes for $(_pname "$name")"
    return "$rc"
  fi
  _print_diff_changes "$changes"
}

_diff_since_ref() {
  local name="$1" profile_dir="$2" ref="$3"
  local resolved
  resolved="$(_git_resolve_ref "$profile_dir" "$ref")"

  echo -e "${CYAN}${BOLD}Changes since $ref: $name${NC}"
  echo ""
  _git_diff_history "$profile_dir" "$resolved"..HEAD --stat
  echo ""
  _git_diff_history "$profile_dir" "$resolved"..HEAD
}

cmd_restore() {
  local name="" ref="" arg
  for arg in "$@"; do
    if [[ "$arg" =~ [/[:cntrl:]] || "$arg" == .* || "$arg" == -* ]]; then
      err "Invalid profile name '$arg' (must start with alphanumeric, no slashes or dots)"
      exit 1
    fi
  done
  if [[ $# -eq 1 ]]; then
    ref="$1"
  elif [[ $# -eq 2 ]]; then
    # Two args are positional: <name> <ref> — never silently demote a
    # misspelled profile name to a ref and roll back the active profile
    name="$1" ref="$2"
    _validate_profile_name "$name"
    _require_profile_exists "$name"
  elif [[ $# -gt 2 ]]; then
    err "Usage: claude-profile restore [name] <commit|date>"; exit 1
  fi

  _refuse_if_op_interrupted

  name="${name:-$(get_current_validated)}"
  if [[ -n "$name" ]]; then
    _validate_profile_name "$name"
  fi
  if [[ -z "$name" || -z "$ref" ]]; then
    err "Usage: claude-profile restore [name] <commit|date>"; exit 1
  fi

  local profile_dir="$PROFILES_DIR/$name"
  # Restore applies Git index/worktree mutations directly to this directory.
  # Gate it on the same path and metadata checks as the file primitives so a
  # symlink or redirected repository cannot target files outside the store.
  _assert_profile_path_safe "$profile_dir"
  if [[ ! -e "$profile_dir/.git" && ! -L "$profile_dir/.git" ]]; then
    err "No history for profile $(_pname "$name")"; exit 1
  fi
  _git_require_safe_profile_repo "$profile_dir" || exit 1

  local resolved
  resolved="$(_git_resolve_ref "$profile_dir" "$ref")"

  local short
  short="$(git -C "$profile_dir" log --format='%h %s' -1 "$resolved" --)"
  info "Restoring $(_pname "$name") to: ${YELLOW}$short${NC}"

  if [[ "$(get_current)" == "$name" ]]; then
    _save_current_to "$profile_dir" "Auto-save before restore to $ref"
  else
    _ensure_store_live_paths || return 1
    _git_commit "$profile_dir" "Auto-save before restore to $ref"
  fi
  # The rollback deletes the working tree first — proceed only if that
  # safety-net commit actually landed
  local safety_changes="" safety_rc=0
  safety_changes="$(_diff_git_status "$profile_dir")" || safety_rc=$?
  if [[ "$safety_rc" -ne 0 || -n "$safety_changes" ]]; then
    err "Unsaved changes could not be committed — aborting restore (profile and live files untouched)"
    err "Fix git in $profile_dir (e.g. configure user.name/user.email), then retry"
    exit 1
  fi

  local preserve_memory=false
  if ! _git_ref_has_memory_history "$profile_dir" "$resolved"; then
    preserve_memory=true
    warn "Target predates memory history — preserving current projects/*/memory and agent-memory"
  else
    info "Durable memory will be restored to the selected revision; session data is preserved"
  fi
  # Construct the exact tree restore is allowed to apply before touching the
  # worktree. This deliberately filters disposable roots even when an older or
  # manually polluted commit tracked them. For a legacy target it also merges
  # the safety commit's current memory into the target tree.
  local rollback_commit="" rollback_tree="" target_tree=""
  local restore_error="" restore_rc=0
  if ! rollback_commit="$(git -C "$profile_dir" rev-parse \
      --verify 'HEAD^{commit}' 2>/dev/null)" ||
     ! rollback_tree="$(git -C "$profile_dir" rev-parse \
      --verify "${rollback_commit}^{tree}" 2>/dev/null)" ||
     ! target_tree="$(_restore_build_target_tree \
        "$profile_dir" "$resolved" "$preserve_memory")"; then
    err "Could not prepare $ref — rollback not started; current state was saved"
    exit 1
  fi
  _restore_assert_live_layout "$profile_dir" "$target_tree" || return 1

  # Apply the filtered tree without putting ignored session roots through
  # read-tree's worktree update, which may delete ignored directories. If Git
  # fails partway, restore the complete safety tree and remove target-only
  # paths before claiming recovery.
  restore_error="$(_restore_apply_target_tree \
    "$profile_dir" "$rollback_tree" "$target_tree" 2>&1)" || restore_rc=$?
  if [[ "$restore_rc" -ne 0 ]]; then
    if [[ -n "$restore_error" ]]; then
      err "Failed to apply $ref: $restore_error"
    else
      err "Failed to apply $ref"
    fi
    if [[ "$restore_rc" -eq 2 ]]; then
      err "Restore was not started; the saved profile and live files are unchanged"
      exit 1
    fi
    if _restore_profile_after_failure \
        "$profile_dir" "$rollback_tree" "$target_tree" \
        "$rollback_commit" "$rollback_commit"; then
      err "The profile was restored to its last saved state instead"
    else
      err "The profile may be partially changed; its last saved state remains recoverable as commit $rollback_commit"
    fi
    exit 1
  fi
  local commit_rc=0 committed_head="" committed_head_rc=0 recorded_head=""
  local committed_changes="" committed_diff_rc=0
  _git_commit "$profile_dir" "Restored to $ref" || commit_rc=$?
  recorded_head="$_GIT_COMMIT_HEAD"
  committed_head="$(git -C "$profile_dir" rev-parse \
    --verify 'HEAD^{commit}' 2>/dev/null)" || committed_head_rc=$?
  if [[ "$commit_rc" -eq 0 && "$committed_head_rc" -eq 0 &&
        -n "$recorded_head" && "$committed_head" == "$recorded_head" ]]; then
    committed_changes="$(_diff_git_status "$profile_dir")" || committed_diff_rc=$?
  fi
  if [[ "$commit_rc" -ne 0 || "$committed_head_rc" -ne 0 ||
        -z "$recorded_head" || "$committed_head" != "$recorded_head" ||
        "$committed_diff_rc" -ne 0 ||
        -n "$committed_changes" ]]; then
    local rollback_expected=""
    if [[ "$committed_head_rc" -eq 0 ]]; then
      if [[ -n "$recorded_head" && "$committed_head" == "$recorded_head" ]]; then
        rollback_expected="$committed_head"
      elif [[ -z "$recorded_head" &&
              "$committed_head" == "$rollback_commit" ]]; then
        rollback_expected="$committed_head"
      fi
    fi
    if [[ -n "$rollback_expected" ]]; then
      err "Could not record restored state — rolling back"
      if _restore_profile_after_failure \
          "$profile_dir" "$rollback_tree" "$target_tree" \
          "$rollback_commit" "$rollback_expected"; then
        err "The profile was restored to its last saved state instead"
      else
        err "The profile may be partially changed; its last saved state remains recoverable as commit $rollback_commit"
      fi
    else
      err "Could not record restored state"
      err "Git history changed during restore; refusing to overwrite a different HEAD"
      err "The profile may be partially changed; its last saved state remains recoverable as commit $rollback_commit"
    fi
    exit 1
  fi

  if [[ "$(get_current)" == "$name" ]]; then
    info "Reloading active profile..."
    _set_op_marker "use $name"
    _load_profile_to_live "$profile_dir"
    _clear_op_marker
  fi

  ok "Restored $(_pname "$name") to ${YELLOW}$ref${NC}"
}
