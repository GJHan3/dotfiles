#!/usr/bin/env bash

# Register the MCP servers in agents/mcp.tsv with Claude, Codex, and agy through their own
# "mcp add" commands. MCP_STATE_FILE remembers what was added here (agent|name|type|target),
# so entries the user added by hand are never changed or removed.

mcp_configured() {
  local agent=$1 name=$2
  case "$agent" in
    claude | codex) "$agent" mcp get "$name" >/dev/null 2>&1 </dev/null ;;
    agy) agy mcp list 2>/dev/null </dev/null | awk -v n="$name" '$1 == n { found = 1 } END { exit !found }' ;;
  esac
}

mcp_add() {
  local agent=$1 name=$2 type=$3 target=$4
  local -a command=()
  if [[ "$type" == http ]]; then
    case "$agent" in
      claude) claude mcp add --scope user --transport http "$name" "$target" ;;
      codex) codex mcp add "$name" --url "$target" ;;
      agy) agy mcp add --type http "$name" "$target" ;;
    esac
    return
  fi
  read -r -a command <<<"$target"
  # The manifest writes a literal ~ for the home directory.
  # shellcheck disable=SC2088
  [[ "${command[0]}" != "~/"* ]] || command[0]="${HOME}/${command[0]#"~/"}"
  if ! need_cmd "${command[0]}"; then
    echo "MCP server ${name}: command not found: ${command[0]}" >&2
    return 1
  fi
  case "$agent" in
    claude) claude mcp add --scope user "$name" -- "${command[@]}" ;;
    codex) codex mcp add "$name" -- "${command[@]}" ;;
    agy) agy mcp add "$name" -- "${command[@]}" ;;
  esac
}

mcp_remove() {
  case "$1" in
    claude) claude mcp remove --scope user "$2" ;;
    codex | agy) "$1" mcp remove "$2" ;;
  esac
}

# Print the recorded "type|target" of an entry this installer added.
mcp_recorded() {
  [[ -f "$MCP_STATE_FILE" ]] || return 0
  awk -F'|' -v a="$1" -v n="$2" '$1 == a && $2 == n { print $3 "|" $4 }' "$MCP_STATE_FILE"
}

# Replace the record of one entry; without type and target, only forget it.
mcp_record() {
  local agent=$1 name=$2
  mkdir -p "$(dirname "$MCP_STATE_FILE")" && touch "$MCP_STATE_FILE" || return 1
  awk -F'|' -v a="$agent" -v n="$name" '!($1 == a && $2 == n)' "$MCP_STATE_FILE" >"${MCP_STATE_FILE}.tmp" || return 1
  [[ $# -lt 4 ]] || printf '%s|%s|%s|%s\n' "$@" >>"${MCP_STATE_FILE}.tmp" || return 1
  mv "${MCP_STATE_FILE}.tmp" "$MCP_STATE_FILE"
}

sync_agent_mcp() {
  local agent=$1 name=$2 type=$3 target=$4 recorded
  recorded="$(mcp_recorded "$agent" "$name")"
  if mcp_configured "$agent" "$name"; then
    if [[ -z "$recorded" ]]; then
      print_warning "MCP server kept" "${agent} already has its own entry '${name}'; remove it with: ${agent} mcp remove ${name}"
      return 0
    fi
    [[ "$recorded" != "${type}|${target}" ]] || return 0
    mcp_remove "$agent" "$name" </dev/null >/dev/null || return 1
  fi
  mcp_add "$agent" "$name" "$type" "$target" </dev/null >/dev/null || return 1
  mcp_record "$agent" "$name" "$type" "$target" || return 1
  printf '  Added MCP server %s to %s; restart %s to use it.\n' "$name" "$agent" "$agent"
}

validate_mcp_manifest() {
  awk -F'|' '
    /^#/ || !NF { next }
    NF != 4 || $1 !~ /^[A-Za-z0-9_-]+$/ || $2 !~ /^(stdio|http)$/ || $3 !~ /^(claude|codex|agy)(,(claude|codex|agy))*$/ || $4 == "" || seen[$1]++ {
      printf "Invalid or duplicate MCP manifest row %d: %s\n", NR, $0 > "/dev/stderr"
      invalid = 1
    }
    END { exit invalid }
  ' "$MCP_MANIFEST"
}

install_agent_mcps() {
  local name type agents target agent wanted failed=0
  validate_mcp_manifest || return 1
  link_agent_commands || return 1

  while IFS='|' read -r name type agents target; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    # The command servers here are Node.js programs, such as agent-msg: without Node.js they
    # would be added but never start.
    if [[ "$type" == stdio ]] && ! need_cmd node; then
      print_warning "MCP server ${name} not added" "It needs Node.js, which is not installed; run ./bootstrap.sh --only node,agent-mcp once it can be."
      record_install_failure "agent-mcp" "${name} needs Node.js, which is not installed"
      continue
    fi
    for agent in claude codex agy; do
      csv_contains "$agents" "$agent" && need_cmd "$agent" || continue
      if ! sync_agent_mcp "$agent" "$name" "$type" "$target"; then
        echo "Could not add MCP server ${name} to ${agent}." >&2
        failed=1
      fi
    done
  done <"$MCP_MANIFEST"

  # Remove entries added here earlier whose manifest row is gone.
  [[ -f "$MCP_STATE_FILE" ]] || return "$failed"
  while IFS='|' read -r agent name type target; do
    wanted="$(awk -F'|' -v n="$name" '$1 == n { print $3 }' "$MCP_MANIFEST")"
    csv_contains "$wanted" "$agent" && continue
    need_cmd "$agent" || continue
    if mcp_configured "$agent" "$name" && ! mcp_remove "$agent" "$name" </dev/null >/dev/null; then
      failed=1
      continue
    fi
    mcp_record "$agent" "$name" || failed=1
    printf '  Removed MCP server %s from %s.\n' "$name" "$agent"
  done <<<"$(cat "$MCP_STATE_FILE")"
  return "$failed"
}
