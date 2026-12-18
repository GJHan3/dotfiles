#!/usr/bin/env bash

csv_contains() {
  local values=$1 wanted=$2 item
  local -a items=()
  [[ -n "$values" ]] || return 1
  IFS=, read -r -a items <<<"$values"
  for item in "${items[@]}"; do
    [[ "$item" == "$wanted" ]] && return 0
  done
  return 1
}

manifest_has_tool() {
  local wanted=$1 name kind package command health platform label fallback
  while IFS='|' read -r name kind package command health platform label fallback; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    [[ "$name" == "$wanted" ]] && return 0
  done < "$TOOLS_MANIFEST"
  return 1
}

# Tools that are installed only when asked for, with --only or --with (bootstrap/optional.tsv).
tool_optional() {
  local wanted=$1 name reason
  while IFS='|' read -r name reason; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    [[ "$name" == "$wanted" ]] && return 0
  done < "$OPTIONAL_MANIFEST"
  return 1
}

validate_manifests() {
  local line_number=0 name kind package command health platform label fallback
  local tool dependencies dependency requirement minimum fallback
  local -a dependency_items=()

  if ! awk -F'|' '
    !/^#/ && NF {
      if (NF != 8) {
        printf "Invalid tool manifest row %d: expected 8 fields, found %d.\n", NR, NF > "/dev/stderr"
        invalid = 1
      }
      key = $1 "|" $2 "|" $6
      if (seen[key]++) {
        printf "Duplicate tool manifest key on row %d: %s.\n", NR, key > "/dev/stderr"
        invalid = 1
      }
    }
    END { exit invalid }
  ' "$TOOLS_MANIFEST"; then
    return 1
  fi

  if ! awk -F'|' '
    !/^#/ && NF {
      if (NF != 2) {
        printf "Invalid dependency manifest row %d: expected 2 fields, found %d.\n", NR, NF > "/dev/stderr"
        invalid = 1
      }
      if (seen[$1]++) {
        printf "Duplicate dependency owner on row %d: %s.\n", NR, $1 > "/dev/stderr"
        invalid = 1
      }
    }
    END { exit invalid }
  ' "$DEPENDENCY_MANIFEST"; then
    return 1
  fi

  if ! awk -F'|' '
    !/^#/ && NF {
      if (NF != 2) {
        printf "Invalid optional manifest row %d: expected 2 fields, found %d.\n", NR, NF > "/dev/stderr"
        invalid = 1
      }
      if (seen[$1]++) {
        printf "Duplicate optional tool on row %d: %s.\n", NR, $1 > "/dev/stderr"
        invalid = 1
      }
    }
    END { exit invalid }
  ' "$OPTIONAL_MANIFEST"; then
    return 1
  fi

  if ! awk -F'|' '
    !/^#/ && NF {
      if (NF != 4) {
        printf "Invalid requirements manifest row %d: expected 4 fields, found %d.\n", NR, NF > "/dev/stderr"
        invalid = 1
      }
      if ($2 != "glibc") {
        printf "Invalid requirement on requirements row %d: %s.\n", NR, $2 > "/dev/stderr"
        invalid = 1
      }
      if ($3 !~ /^[0-9]+(\.[0-9]+)*$/ || $4 == "") {
        printf "Invalid minimum or fallback on requirements row %d.\n", NR > "/dev/stderr"
        invalid = 1
      }
      if (seen[$1]++) {
        printf "Duplicate tool on requirements row %d: %s.\n", NR, $1 > "/dev/stderr"
        invalid = 1
      }
    }
    END { exit invalid }
  ' "$REQUIREMENTS_MANIFEST"; then
    return 1
  fi

  while IFS='|' read -r name kind package command health platform label fallback; do
    line_number=$((line_number + 1))
    [[ -z "$name" || "$name" == \#* ]] && continue
    if [[ -z "$package" || -z "$command" || -z "$platform" || -z "$label" ]]; then
      echo "Invalid tool manifest row ${line_number}: required field is empty." >&2
      return 1
    fi
    if [[ "$kind" == npm && -z "$health" ]]; then
      echo "Invalid npm tool manifest row ${line_number}: health_args is required." >&2
      return 1
    fi
    case "$kind" in brew|apt|npm|custom) ;; *) echo "Invalid kind '${kind}' on tool manifest row ${line_number}." >&2; return 1 ;; esac
    case "$platform" in macos|ubuntu|all) ;; *) echo "Invalid platform '${platform}' on tool manifest row ${line_number}." >&2; return 1 ;; esac
  done < "$TOOLS_MANIFEST"

  line_number=0
  while IFS='|' read -r tool dependencies; do
    line_number=$((line_number + 1))
    [[ -z "$tool" || "$tool" == \#* ]] && continue
    if ! manifest_has_tool "$tool"; then
      echo "Unknown dependency owner '${tool}' on dependency row ${line_number}." >&2
      return 1
    fi
    IFS=, read -r -a dependency_items <<<"$dependencies"
    for dependency in "${dependency_items[@]}"; do
      if ! manifest_has_tool "$dependency"; then
        echo "Unknown dependency '${dependency}' on dependency row ${line_number}." >&2
        return 1
      fi
    done
  done < "$DEPENDENCY_MANIFEST"

  line_number=0
  while IFS='|' read -r tool dependencies; do
    line_number=$((line_number + 1))
    [[ -z "$tool" || "$tool" == \#* ]] && continue
    if ! manifest_has_tool "$tool"; then
      echo "Unknown optional tool '${tool}' on optional row ${line_number}." >&2
      return 1
    fi
  done < "$OPTIONAL_MANIFEST"

  line_number=0
  while IFS='|' read -r tool requirement minimum fallback; do
    line_number=$((line_number + 1))
    [[ -z "$tool" || "$tool" == \#* ]] && continue
    if ! manifest_has_tool "$tool"; then
      echo "Unknown tool '${tool}' on requirements row ${line_number}." >&2
      return 1
    fi
    if [[ "$fallback" != - ]] && ! declare -F "$fallback" >/dev/null; then
      echo "Unknown fallback function '${fallback}' on requirements row ${line_number}." >&2
      return 1
    fi
  done < "$REQUIREMENTS_MANIFEST"
}

validate_tool_filters() {
  local values item
  local -a items=()
  for values in "$ONLY_TOOLS" "$SKIP_TOOLS" "$WITH_TOOLS"; do
    [[ -z "$values" ]] && continue
    IFS=, read -r -a items <<<"$values"
    for item in "${items[@]}"; do
      if [[ -z "$item" ]] || ! manifest_has_tool "$item"; then
        echo "Unknown tool name in selection: ${item:-<empty>}" >&2
        echo "Run ./bootstrap.sh --list to see valid names." >&2
        return 1
      fi
    done
  done
}

# Adds what the chosen tools need. With --only, --with joins the list (--only a --with b manages
# just a and b). Without --only, the default tools are chosen already, so only optional tools that
# --with needs are added to it. --skip always wins.
expand_tool_dependencies() {
  local tool dependencies dependency changed item
  local -a dependency_items=() with_items=()
  if [[ -n "$ONLY_TOOLS" && -n "$WITH_TOOLS" ]]; then
    IFS=, read -r -a with_items <<<"$WITH_TOOLS"
    for item in "${with_items[@]}"; do
      csv_contains "$ONLY_TOOLS" "$item" || ONLY_TOOLS="${ONLY_TOOLS},${item}"
    done
  fi
  if [[ -z "$ONLY_TOOLS" ]]; then
    [[ -n "$WITH_TOOLS" ]] || return 0
    changed=1
    while (( changed == 1 )); do
      changed=0
      while IFS='|' read -r tool dependencies; do
        [[ -z "$tool" || "$tool" == \#* ]] && continue
        csv_contains "$WITH_TOOLS" "$tool" || continue
        IFS=, read -r -a dependency_items <<<"$dependencies"
        for dependency in "${dependency_items[@]}"; do
          tool_optional "$dependency" || continue
          if ! csv_contains "$SKIP_TOOLS" "$dependency" && ! csv_contains "$WITH_TOOLS" "$dependency"; then
            WITH_TOOLS="${dependency},${WITH_TOOLS}"
            changed=1
          fi
        done
      done < "$DEPENDENCY_MANIFEST"
    done
    return 0
  fi
  changed=1
  while (( changed == 1 )); do
    changed=0
    while IFS='|' read -r tool dependencies; do
      [[ -z "$tool" || "$tool" == \#* ]] && continue
      csv_contains "$ONLY_TOOLS" "$tool" || continue
      IFS=, read -r -a dependency_items <<<"$dependencies"
      for dependency in "${dependency_items[@]}"; do
        if ! csv_contains "$SKIP_TOOLS" "$dependency" && ! csv_contains "$ONLY_TOOLS" "$dependency"; then
          ONLY_TOOLS="${dependency},${ONLY_TOOLS}"
          changed=1
        fi
      done
    done < "$DEPENDENCY_MANIFEST"
  done
}

# The one place that decides whether a tool is installed: --skip, then --only, then optional
# tools unless --with names them.
tool_selected() {
  local name=$1
  if [[ -n "$SKIP_TOOLS" ]] && csv_contains "$SKIP_TOOLS" "$name"; then
    return 1
  fi
  if [[ -n "$ONLY_TOOLS" ]]; then
    csv_contains "$ONLY_TOOLS" "$name"
    return
  fi
  if tool_optional "$name" && ! csv_contains "$WITH_TOOLS" "$name"; then
    return 1
  fi
  return 0
}

# Whether this system is too old for the normal installer of a tool (bootstrap/requirements.tsv).
# Returns 1 when it is not; otherwise 0, with TOOL_FALLBACK (a function, or - to skip),
# TOOL_REQUIREMENT, TOOL_MINIMUM and TOOL_HAVE set. A version that cannot be found out, as
# without glibc, does not count as too old.
TOOL_FALLBACK=""
TOOL_REQUIREMENT=""
TOOL_MINIMUM=""
TOOL_HAVE=""
tool_requirement_unmet() {
  local wanted=$1 name requirement minimum fallback have
  while IFS='|' read -r name requirement minimum fallback; do
    [[ -z "$name" || "$name" == \#* || "$name" != "$wanted" ]] && continue
    case "$requirement" in
      glibc) [[ "$CURRENT_OS" != macos ]] || continue; have="$(glibc_version)" ;;
      *) continue ;;
    esac
    [[ -n "$have" ]] || continue
    version_at_least "$have" "$minimum" && continue
    TOOL_FALLBACK=$fallback
    TOOL_REQUIREMENT=$requirement
    TOOL_MINIMUM=$minimum
    TOOL_HAVE=$have
    return 0
  done < "$REQUIREMENTS_MANIFEST"
  return 1
}

# Runs the installer of a tool, or its fallback where the system is too old for it. A tool
# without a fallback (-) is skipped with a [WARN]: a known limit, not a failure.
# Usage: install_tool_or_fallback <name> <label> <installer> [arguments]...
install_tool_or_fallback() {
  local name=$1 label=$2 installer=$3
  shift 3
  if ! tool_requirement_unmet "$name"; then
    run_optional_step "$label" "$installer" "$@"
  elif [[ "$TOOL_FALLBACK" == - ]]; then
    print_warning "${label} skipped" "It needs ${TOOL_REQUIREMENT} ${TOOL_MINIMUM}, and this system has ${TOOL_HAVE}; install it by hand if you need it."
  else
    print_status_header INFO "${label}: ${TOOL_REQUIREMENT} ${TOOL_HAVE} is older than ${TOOL_MINIMUM}, so it is installed with ${TOOL_FALLBACK}"
    run_optional_step "$label" "$TOOL_FALLBACK"
  fi
  return 0
}

platform_matches() {
  [[ "$1" == all || "$1" == "$CURRENT_OS" ]]
}

for_each_manifest_tool() {
  local callback=$1 name kind package command health platform label fallback
  while IFS='|' read -r name kind package command health platform label fallback; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    "$callback" "$name" "$kind" "$package" "$command" "$health" "$platform" "$label" "$fallback"
  done < "$TOOLS_MANIFEST"
}

list_manifest_tools() {
  local name kind package command health platform label fallback default
  printf '%-20s %-8s %-10s %-8s %-36s %s\n' NAME KIND PLATFORM DEFAULT PACKAGE LABEL
  while IFS='|' read -r name kind package command health platform label fallback; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    default=yes
    if tool_optional "$name"; then default=no; fi
    printf '%-20s %-8s %-10s %-8s %-36s %s\n' "$name" "$kind" "$platform" "$default" "$package" "$label"
  done < "$TOOLS_MANIFEST"
}

print_plan_row() {
  local name=$1 kind=$2 package=$3 command=$4 health=$5 platform=$6 label=$7 fallback=$8
  tool_selected "$name" || return 0
  platform_matches "$platform" || return 0
  if tool_requirement_unmet "$name"; then
    if [[ "$TOOL_FALLBACK" == - ]]; then
      label="${label} (skipped: needs ${TOOL_REQUIREMENT} ${TOOL_MINIMUM})"
    else
      label="${label} (${TOOL_REQUIREMENT} ${TOOL_HAVE} < ${TOOL_MINIMUM}: via ${TOOL_FALLBACK})"
    fi
  fi
  printf '  %-20s %-8s %-34s %s\n' "$name" "$kind" "$package" "$label"
}

print_install_plan() {
  print_status_header INFO "Dry-run installation plan for ${CURRENT_OS}"
  printf '  %-20s %-8s %-34s %s\n' NAME KIND PACKAGE LABEL
  for_each_manifest_tool print_plan_row
  print_optional_left_out
  printf '\n  No commands were executed.\n'
}

# Optional tools for this platform that this plan leaves out, and how to add them.
print_optional_left_out() {
  local name reason tool kind package command health platform label fallback left=""
  while IFS='|' read -r name reason; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    tool_selected "$name" && continue
    csv_contains "$left" "$name" && continue
    while IFS='|' read -r tool kind package command health platform label fallback; do
      [[ "$tool" == "$name" ]] || continue
      if platform_matches "$platform"; then
        left="${left:+${left},}${name}"
        break
      fi
    done < "$TOOLS_MANIFEST"
  done < "$OPTIONAL_MANIFEST"
  [[ -n "$left" ]] || return 0
  printf '\n  Not installed by default: %s (add with --with %s)\n' "${left//,/, }" "$left"
}
