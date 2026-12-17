# profile.sh — Core profile operations: new, fork, use, save, deactivate

# Recover a switch that died mid-flight. Sweep the half-moved live state back
# to the side PHASE names (see _mark_op in lib/state.sh) with a non-destructive
# move — the exact-sync save would delete a profile's sole copy. After a saving
# sweep live is empty and .current still names the source, so the re-driven
# auto-save no-ops instead of propagating deletions.
_recover_interrupted_switch() {
  _parse_op_marker || return 0
  if [[ "$_OP" != "use" ]]; then
    # deactivate/unknown are recovered by their own command, not here.
    _refuse_if_op_interrupted
  fi
  local dest
  if [[ "$_OP_PHASE" == "saving" ]]; then
    dest="$_OP_SOURCE"
  else
    dest="$_OP_TARGET"
  fi
  if [[ -z "$dest" || "$dest" =~ [^a-zA-Z0-9._-] || "$dest" == .* || "$dest" == -* ]]; then
    err "Interrupted-operation marker is corrupt — inspect and remove $OP_MARKER_FILE manually"
    exit 1
  fi
  if [[ "$_OP_PHASE" == "saving" ]]; then
    warn "A previous switch away from $(_pname "$dest") was interrupted — recovering..."
  else
    warn "A previous switch to $(_pname "$dest") was interrupted — recovering..."
  fi
  _sweep_live_entries_to "$PROFILES_DIR/$dest"
  _clear_op_marker
}

# Guard for use/new: when the auto-save will not run — no profile is current
# (detached after deactivate), or .current names a profile dir that no longer
# exists — loading a profile would destroy live config that is not saved in
# any profile. Refuse unless --force was given, the live state is empty, the
# original backup didn't pre-exist (a backup created by this very command
# captures the live state, so first runs proceed without friction), or the
# live state is byte-identical to the original backup (e.g. right after a
# first-command `save` or an untouched deactivate).
_guard_detached_live_state() {
  local current="$1" force="$2" backup_preexisted="$3"
  # Attached counts only when the auto-save will actually run — mirror its
  # condition exactly: a dangling .current saves nothing.
  if [[ -n "$current" && -d "$PROFILES_DIR/$current" ]]; then
    return 0
  fi
  if [[ "$force" == true || "$backup_preexisted" != true ]]; then
    return 0
  fi
  if ! _live_state_nonempty; then
    return 0
  fi
  if _live_state_equals_dir "$PROFILES_DIR/.pre-profiles-backup"; then
    return 0
  fi
  if [[ -n "$current" ]]; then
    err "Active profile '$(_pname "$current")' is missing — your live config is not saved in any profile"
  else
    err "No active profile — your current live config is not saved in any profile"
  fi
  info "Run 'claude-profile fork <name>' to preserve it as a new profile,"
  info "or re-run with --force to discard it."
  exit 1
}

_confirm_switch_save() {
  local current="$1" target="$2" dir="$PROFILES_DIR/$1"
  local changes status path label color answer
  _assert_profile_json_layout "$dir" || return 1
  # Recovery can leave live empty after sweeping the only copies back to disk.
  if ! _live_state_nonempty; then
    return 0
  fi
  if [[ ! -e "$dir/.git" && ! -L "$dir/.git" ]]; then
    warn "No history for $(_pname "$current") — cannot compare changes"
  else
    _git_require_safe_profile_repo "$dir" || return 1
    if ! changes="$(_active_diff_status "$dir")"; then
      err "Could not inspect unsaved changes for $(_pname "$current")"
      return 1
    fi
    if [[ -z "$changes" ]]; then
      return 0
    fi

    info "Unsaved changes in $(_pname "$current")"
    while IFS=$'\t' read -r status path; do
      case "$status" in
        *A) label=Added; color="$GREEN" ;;
        *D) label=Deleted; color="$RED" ;;
        *)  label=Modified; color="$YELLOW" ;;
      esac
      if [[ "$path" == "$CLAUDE_HOME_JSON" ]]; then
        if [[ "$CLAUDE_JSON_IN_CONFIG_DIR" == true ]]; then
          path=".claude.json"
        else
          path=\~/.claude.json
        fi
      fi
      printf '  %b%-9s%b %s\n' "$color" "$label" "$NC" "$path"
    done <<< "$changes"
  fi

  printf 'Save changes to %s and switch to %s? [y/N] ' "$current" "$target"
  if ! read -r answer; then
    answer=""
  fi
  if [[ ! -t 0 ]]; then
    printf '\n'
  fi
  if [[ ! "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
    info "Switch cancelled — $(_pname "$current") is still active"
    return 1
  fi
}

cmd_new() {
  local name="" force=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --force) force=true; shift ;;
      *)
        if [[ -n "$name" ]]; then
          err "Unexpected argument: '$1'"
          err "Usage: claude-profile new <name> [--force]"
          exit 1
        fi
        name="$1"; shift ;;
    esac
  done
  _require_profile_name "$name" "claude-profile new <name> [--force]"
  _refuse_if_op_interrupted

  # Capture before _ensure_original_backup — a pre-existing backup does NOT
  # cover config created later, so it can't justify wiping the live state.
  local backup_preexisted=false
  if [[ -d "$PROFILES_DIR/.pre-profiles-backup" ]]; then
    backup_preexisted=true
  fi
  _ensure_original_backup

  local profile_dir="$PROFILES_DIR/$name"
  if [[ -d "$profile_dir" ]]; then
    err "Profile '$(_pname "$name")' already exists"; exit 1
  fi

  local current
  current="$(get_current_validated)"
  _guard_detached_live_state "$current" "$force" "$backup_preexisted"
  if [[ -n "$current" && -d "$PROFILES_DIR/$current" ]]; then
    _confirm_switch_save "$current" "$name" || return 1
    info "Saving profile $(_pname "$current")..."
    # Saving phase marker BEFORE the first destructive move (see cmd_use).
    _mark_op use saving "$current" "$name"
    _save_current_to "$PROFILES_DIR/$current" "Auto-save before new '$name'" --move
  fi

  mkdir -p "$profile_dir"

  _seed_profile "$profile_dir"

  _git_init "$profile_dir"

  _mark_op use loading "$current" "$name"
  _load_profile_to_live "$profile_dir"
  set_current "$name"
  _clear_op_marker
  ok "Created and activated $(_pname "$name") ${DIM}(clean)${NC}"
}

cmd_fork() {
  local name="${1:-}"
  if [[ $# -gt 1 ]]; then
    err "Unexpected argument: '$2'"
    err "Usage: claude-profile fork <name>"
    exit 1
  fi
  _require_profile_name "$name" "claude-profile fork <name>"
  _refuse_if_op_interrupted
  _ensure_original_backup

  local profile_dir="$PROFILES_DIR/$name"
  if [[ -d "$profile_dir" ]]; then
    err "Profile '$(_pname "$name")' already exists"; exit 1
  fi

  local current
  current="$(get_current_validated)"

  if [[ -n "$current" && -d "$PROFILES_DIR/$current" ]]; then
    _confirm_switch_save "$current" "$name" || return 1
    info "Saving profile $(_pname "$current")..."
    _save_current_to "$PROFILES_DIR/$current" "Auto-save before fork '$name'"
  fi
  # fork copies (_snapshot_current), never --move: the new profile IS the
  # current live state, which has to stay in place.

  if [[ -n "$current" ]]; then
    info "Forking from $(_pname "$current")..."
  else
    info "Forking from original state..."
  fi
  mkdir -p "$profile_dir"
  _snapshot_current "$profile_dir"
  _git_init "$profile_dir"

  set_current "$name"
  ok "Created and activated $(_pname "$name")"
  _show_profile_summary "$name"
}

cmd_use() {
  local name="" force=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --force) force=true; shift ;;
      *)
        if [[ -n "$name" ]]; then
          err "Unexpected argument: '$1'"
          err "Usage: claude-profile use <name> [--force]"
          exit 1
        fi
        name="$1"; shift ;;
    esac
  done
  _require_profile_name "$name" "claude-profile use <name> [--force]"

  local profile_dir="$PROFILES_DIR/$name"
  if [[ ! -d "$profile_dir" ]]; then
    err "Profile '$(_pname "$name")' not found"
    cmd_list
    exit 1
  fi

  _recover_interrupted_switch

  local current
  current="$(get_current_validated)"

  if [[ "$current" == "$name" ]]; then
    if _live_state_nonempty || ! _dir_has_entries "$profile_dir"; then
      ok "$(_pname "$name") is already active"
      return
    fi
    # The live config is gone (e.g. an interrupted switch) but the profile
    # still holds it — reload instead of pretending all is well.
    warn "Live config is empty — reloading $(_pname "$name")"
    _validate_profile_for_load "$profile_dir" || return 1
    _set_op_marker "use $name"
    _load_profile_to_live "$profile_dir" --move
    _clear_op_marker
    ok "Active profile: $(_pname "$name")"
    _show_profile_summary "$name"
    return
  fi

  # Capture before _ensure_original_backup (see cmd_new).
  local backup_preexisted=false
  if [[ -d "$PROFILES_DIR/.pre-profiles-backup" ]]; then
    backup_preexisted=true
  fi
  _ensure_original_backup

  _guard_detached_live_state "$current" "$force" "$backup_preexisted"

  # Full validation can repair stored symlinks, so defer it until consent.
  _assert_profile_path_safe "$profile_dir"
  if [[ -n "$current" && -d "$PROFILES_DIR/$current" ]]; then
    _confirm_switch_save "$current" "$name" || return 1
  fi
  _validate_profile_for_load "$profile_dir" || exit 1

  # Mark the saving phase BEFORE the first destructive move: a crash mid-save
  # then sweeps live back to the source instead of exact-sync-deleting it.
  if [[ -n "$current" && -d "$PROFILES_DIR/$current" ]]; then
    info "Saving $(_pname "$current")..."
    _mark_op use saving "$current" "$name"
    _save_current_to "$PROFILES_DIR/$current" "Auto-save before switch to '$name'" --move
  fi

  info "Switching to $(_pname "$name")..."
  _mark_op use loading "$current" "$name"
  _load_profile_to_live "$profile_dir" --move

  set_current "$name"
  _clear_op_marker
  ok "Active profile: $(_pname "$name")"
  _show_profile_summary "$name"
}

cmd_save() {
  local name="" msg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m)
        if [[ $# -lt 2 ]]; then
          err "-m requires a message"
          exit 1
        fi
        msg="$2"; shift 2 ;;
      *)
        if [[ -n "$name" ]]; then
          err "Unexpected argument: '$1'"
          err "Usage: claude-profile save [name] [-m message]"
          exit 1
        fi
        name="$1"; shift ;;
    esac
  done

  name="${name:-$(get_current_validated)}"
  _require_profile_name "$name" "claude-profile save [name] [-m message]"
  _refuse_if_op_interrupted
  _ensure_original_backup

  local profile_dir="$PROFILES_DIR/$name"
  mkdir -p "$profile_dir"
  _save_current_to "$profile_dir" "${msg:-Manual save}"
  ok "Saved $(_pname "$name")"
}

_deactivate_usage() {
  err "Usage: claude-profile deactivate [--keep]"
}

_next_detached_profile_name() {
  local base name i
  base="detached-$(date +%Y%m%d-%H%M%S)"
  name="$base"
  i=2
  while [[ -d "$PROFILES_DIR/$name" ]]; do
    name="$base-$i"
    i=$((i + 1))
  done
  echo "$name"
}

_live_state_saved_in_any_profile() {
  local dir base
  for dir in "$PROFILES_DIR"/*; do
    base="$(basename "$dir")"
    if [[ "$base" == .* || ! -d "$dir" ]]; then
      continue
    fi
    if _live_state_equals_dir "$dir"; then
      return 0
    fi
  done
  return 1
}

_any_profiles_exist() {
  local dir base
  for dir in "$PROFILES_DIR"/*; do
    base="$(basename "$dir")"
    if [[ "$base" == .* || ! -d "$dir" ]]; then
      continue
    fi
    return 0
  done
  return 1
}

cmd_deactivate() {
  local keep=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --keep)
        keep=true
        shift
        ;;
      *)
        _deactivate_usage
        return 1
        ;;
    esac
  done

  # A deactivate that died mid-flight is recovered here; any other interrupted
  # op must be recovered by its own command first. Phases: see _mark_op in
  # lib/state.sh. saving — sweep the half-moved live state back to the source,
  # its sole copy; live is empty after, so fall through to a fresh deactivate.
  # restore — re-run the restore and skip the auto-save.
  local resume_restore=false
  _parse_op_marker || true
  if [[ -n "$_OP" ]]; then
    if [[ "$_OP" == "deactivate" && "$keep" != true ]]; then
      if [[ "$_OP_PHASE" == "saving" ]]; then
        local src="$_OP_SOURCE"
        if [[ -z "$src" || "$src" =~ [^a-zA-Z0-9._-] || "$src" == .* || "$src" == -* ]]; then
          err "Interrupted-operation marker is corrupt — inspect and remove $OP_MARKER_FILE manually"
          exit 1
        fi
        warn "A previous deactivate was interrupted mid-save — recovering..."
        _sweep_live_entries_to "$PROFILES_DIR/$src"
        _clear_op_marker
      else
        warn "A previous deactivate was interrupted — completing the restore..."
        resume_restore=true
      fi
    else
      _refuse_if_op_interrupted
    fi
  fi

  local current
  current="$(get_current_validated)"
  local backup_dir="$PROFILES_DIR/.pre-profiles-backup"

  if [[ "$keep" == true ]]; then
    if [[ -z "$current" ]]; then
      warn "No profile is active"; return
    fi
    # Keep current files in place — save a copy to profile, then detach
    info "Saving $(_pname "$current")..."
    _save_current_to "$PROFILES_DIR/$current" "Auto-save before deactivate --keep"
    clear_current
    ok "Detached from $(_pname "$current") — current config kept as-is"
    info "You can safely remove ${BOLD}$PROFILES_DIR${NC} when ready"
  else
    if [[ ! -d "$backup_dir" ]]; then
      if [[ -n "$current" ]]; then
        err "Original backup not found — refusing to restore (would destroy live files)"
        return 1
      fi
      if _any_profiles_exist; then
        err "Original backup not found — nothing to restore"
        return 1
      fi
      warn "No profile is active"; return
    fi

    # Validate the backup BEFORE the destructive auto-save — a backup that
    # cannot be loaded must be discovered while the live files are untouched
    _validate_profile_for_load "$backup_dir" || return 1

    if [[ "$resume_restore" == true ]]; then
      : # live holds a partial restore — nothing of the user's to save
    elif [[ -n "$current" ]]; then
      _assert_profile_json_layout "$PROFILES_DIR/$current" || return 1
      info "Saving $(_pname "$current")..."
      # Saving phase marker BEFORE the first destructive move (see cmd_use).
      _mark_op deactivate saving "$current" ""
      _save_current_to "$PROFILES_DIR/$current" "Auto-save before deactivate" --move
    elif _live_state_nonempty && ! _live_state_equals_dir "$backup_dir" && ! _live_state_saved_in_any_profile; then
      local detached_name detached_dir
      detached_name="$(_next_detached_profile_name)"
      detached_dir="$PROFILES_DIR/$detached_name"
      mkdir -p "$detached_dir"
      info "Saving detached config as $(_pname "$detached_name")..."
      _snapshot_current "$detached_dir"
      _git_init "$detached_dir"
    fi

    _set_op_marker "deactivate"
    info "Restoring original state..."
    _restore_from_backup
    clear_current
    _clear_op_marker
    if [[ -n "$current" ]]; then
      ok "Deactivated $(_pname "$current"), restored original state"
    else
      ok "Restored original state"
    fi
  fi
}
