#!/usr/bin/env bash

# Install the third-party skills in agents/skills.tsv with the "skills" CLI. They go to
# ~/.agents/skills (read by Codex and agy) and are linked into ~/.claude/skills.
# SKILLS_STATE_FILE remembers the rows installed here (source|skills), so skills the user
# installed by hand are never removed.

run_skills_cli() {
  npx -y skills "$@" </dev/null
}

# Names of the installed skills that came from one source, one per line.
installed_skills_from() {
  local lock="${HOME}/.agents/.skill-lock.json"
  [[ -f "$lock" ]] || return 0
  node -e '
    const [lock, source] = process.argv.slice(1);
    const { skills = {} } = JSON.parse(require("fs").readFileSync(lock, "utf8"));
    for (const [name, skill] of Object.entries(skills)) if (skill.source === source) console.log(name);
  ' "$lock" "$1"
}

skills_recorded() {
  [[ -f "$SKILLS_STATE_FILE" ]] || return 0
  awk -F'|' -v s="$1" '$1 == s { print $2 }' "$SKILLS_STATE_FILE"
}

# Replace the record of one source; without a skill list, only forget it.
skills_record() {
  local source=$1
  mkdir -p "$(dirname "$SKILLS_STATE_FILE")" && touch "$SKILLS_STATE_FILE" || return 1
  awk -F'|' -v s="$source" '$1 != s' "$SKILLS_STATE_FILE" >"${SKILLS_STATE_FILE}.tmp" || return 1
  [[ $# -lt 2 ]] || printf '%s|%s\n' "$source" "$2" >>"${SKILLS_STATE_FILE}.tmp" || return 1
  mv "${SKILLS_STATE_FILE}.tmp" "$SKILLS_STATE_FILE"
}

remove_skills_from() {
  local installed name
  local -a names=()
  installed="$(installed_skills_from "$1")" || return 1
  while IFS= read -r name; do
    [[ -z "$name" ]] || names+=("$name")
  done <<<"$installed"
  (( ${#names[@]} == 0 )) || run_skills_cli remove -g -y "${names[@]}"
}

sync_skill_source() {
  local source=$1 skills=$2 recorded installed
  local -a names=()
  recorded="$(skills_recorded "$source")"
  installed="$(installed_skills_from "$source")" || return 1
  if [[ -n "$installed" && -z "$recorded" ]]; then
    print_warning "Skills kept" "Skills from ${source} were installed by hand; they are left alone."
    return 0
  fi
  if [[ -n "$installed" && "$recorded" == "$skills" ]]; then
    [[ $UPDATE_ONLY -eq 1 ]] || return 0
    run_skills_cli update -g -y --source "$source"
    return
  fi
  # The selection changed: start over, so that dropped skills disappear.
  [[ -z "$installed" ]] || remove_skills_from "$source" || return 1
  IFS=, read -r -a names <<<"$skills"
  run_skills_cli add "$source" -g -y --agent claude-code codex --skill "${names[@]}" || return 1
  [[ -n "$(installed_skills_from "$source")" ]] || return 1
  skills_record "$source" "$skills"
}

validate_skills_manifest() {
  awk -F'|' '
    /^#/ || !NF { next }
    NF != 2 || $1 !~ /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/ || $2 !~ /^(\*|[A-Za-z0-9_-]+(,[A-Za-z0-9_-]+)*)$/ || seen[$1]++ {
      printf "Invalid or duplicate skills manifest row %d: %s\n", NR, $0 > "/dev/stderr"
      invalid = 1
    }
    END { exit invalid }
  ' "$SKILLS_MANIFEST"
}

install_agent_skills() {
  local source skills failed=0
  validate_skills_manifest || return 1
  if ! need_cmd npx; then
    echo "npx is not available." >&2
    return 1
  fi
  while IFS='|' read -r source skills; do
    [[ -z "$source" || "$source" == \#* ]] && continue
    if ! sync_skill_source "$source" "$skills"; then
      echo "Could not install skills from ${source}." >&2
      failed=1
    fi
  done <"$SKILLS_MANIFEST"

  # Remove skills installed here earlier whose manifest row is gone.
  [[ -f "$SKILLS_STATE_FILE" ]] || return "$failed"
  while IFS='|' read -r source skills; do
    [[ -n "$source" ]] || continue
    ! awk -F'|' -v s="$source" '$1 == s { found = 1 } END { exit !found }' "$SKILLS_MANIFEST" || continue
    if remove_skills_from "$source"; then
      skills_record "$source" || failed=1
    else
      failed=1
    fi
  done <<<"$(cat "$SKILLS_STATE_FILE")"
  return "$failed"
}
