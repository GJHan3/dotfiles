#!/usr/bin/env bash

resolve_node_target_major() {
  local latest_major
  if [[ "$NODE_TARGET_MAJOR" =~ ^[0-9]+$ ]]; then
    return 0
  fi

  # The index starts with prereleases such as v27.0.0-alpha, which NodeSource also
  # publishes; only a release without a suffix counts.
  latest_major="$(
    fetch_url "$NODE_RELEASE_INDEX" 2>/dev/null |
      sed -n 's/^[[:space:]]*{"version":"v\([0-9][0-9]*\)\.[0-9][0-9]*\.[0-9][0-9]*".*/\1/p' |
      head -n 1 || true
  )"
  if [[ "$latest_major" =~ ^[0-9]+$ ]] && (( latest_major >= NODE_MIN_MAJOR )); then
    NODE_TARGET_MAJOR=$latest_major
    return 0
  fi

  NODE_TARGET_MAJOR=$NODE_MIN_MAJOR
  print_warning "Latest Node.js detection failed" "Could not resolve the current release from nodejs.org; falling back to Node.js ${NODE_MIN_MAJOR}.x."
  record_install_failure node "could not resolve the latest Node.js major"
}

install_nodesource_ubuntu() {
  local arch key_url source_url
  resolve_node_target_major
  # Package updates come from apt; the source only changes with the major version.
  if [[ -f "$NODESOURCE_SOURCE_FILE" ]] && [[ -f "$NODESOURCE_KEYRING" ]] && grep -q "node_${NODE_TARGET_MAJOR}\.x" "$NODESOURCE_SOURCE_FILE"; then
    return 0
  fi

  arch="$(dpkg --print-architecture)"
  key_url="https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key"
  source_url="https://deb.nodesource.com/node_${NODE_TARGET_MAJOR}.x"
  ensure_sudo_session || return 1
  if ! need_apt_package ca-certificates || ! need_cmd curl || ! need_cmd gpg; then
    run_apt_get update || return 1
    run_apt_get install ca-certificates curl gnupg || return 1
  fi
  sudo mkdir -p "$(dirname "$NODESOURCE_KEYRING")" "$(dirname "$NODESOURCE_SOURCE_FILE")" || return 1
  fetch_url "$key_url" | sudo gpg --dearmor --yes -o "$NODESOURCE_KEYRING" || return 1
  sudo chmod 0644 "$NODESOURCE_KEYRING" || return 1
  printf 'Types: deb\nURIs: %s\nSuites: nodistro\nComponents: main\nArchitectures: %s\nSigned-By: %s\n' \
    "$source_url" "$arch" "$NODESOURCE_KEYRING" | sudo tee "$NODESOURCE_SOURCE_FILE" >/dev/null || return 1
  run_apt_get update || return 1
  run_apt_get remove npm libnode-dev 2>/dev/null || true
  run_apt_get install nodejs || return 1
}

# Returns 1 when NodeSource failed; its source is then removed, so that apt does not keep
# trying it, and the caller installs the official binary instead. The distro nodejs package is
# no fallback: it is far older than NODE_MIN_MAJOR on every supported Ubuntu.
ensure_nodesource_ubuntu() {
  tool_selected node || return 0
  install_nodesource_ubuntu && return 0
  print_warning "NodeSource setup failed" "Removing its apt source and installing the official Node.js binary instead."
  if [[ -f "$NODESOURCE_SOURCE_FILE" || -f "$NODESOURCE_KEYRING" ]] && ! run_sudo rm -f "$NODESOURCE_SOURCE_FILE" "$NODESOURCE_KEYRING"; then
    record_install_failure node "could not remove the NodeSource apt source; remove ${NODESOURCE_SOURCE_FILE} by hand"
  fi
  return 1
}

# The newest release of a Node.js major in a dist index (on stdin) that has a build of the given
# kind, such as linux-x64 or linux-x64-glibc-217; prereleases do not count.
node_index_release() {
  local major=$1 kind=$2
  sed -n 's/^[[:space:]]*{"version":"\(v'"$major"'\.[0-9][0-9]*\.[0-9][0-9]*\)".*"'"$kind"'".*/\1/p' | head -n 1
}

# Unpack a Node.js tarball into ~/.local/opt and check that it runs here.
unpack_node_tarball() {
  local url=$1 work_dir=$2 name=${1##*/}
  retry curl -fL "$url" -o "${work_dir}/${name}" || return 1
  mkdir -p "${HOME}/.local/opt" || return 1
  rm -rf "${HOME}/.local/opt/${name%.tar.gz}" || return 1
  tar -C "${HOME}/.local/opt" -xzf "${work_dir}/${name}" || return 1
  "${HOME}/.local/opt/${name%.tar.gz}/bin/node" --version >/dev/null 2>&1
}

# Node.js from the official tarball, for systems too old for NodeSource: the build of
# nodejs.org, or, if that does not run here, the glibc 2.17 build of the Node.js project's
# unofficial-builds (x64 only). Installed to ~/.local/opt and linked into ~/.local/bin.
install_node_official_tarball() {
  local arch index version dir="" work_dir result=0 command old
  case "$(detect_arch)" in
    x86_64) arch=x64 ;;
    arm64) arch=arm64 ;;
    *) echo "Skipping Node.js: unsupported architecture $(uname -m)" >&2; return 1 ;;
  esac
  # Without --update, a working copy installed here is kept, as with the other tools.
  if [[ $UPDATE_ONLY -eq 0 ]] && command_runs "${HOME}/.local/bin/node" --version; then
    return 0
  fi
  resolve_node_target_major
  index="$(fetch_url "$NODE_RELEASE_INDEX")" || return 1
  version="$(printf '%s\n' "$index" | node_index_release "$NODE_TARGET_MAJOR" "linux-${arch}")"
  [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "No Node.js ${NODE_TARGET_MAJOR} release for linux-${arch} in ${NODE_RELEASE_INDEX}." >&2; return 1; }
  if [[ "$(node --version 2>/dev/null)" == "$version" && "$(command -v node)" == "${HOME}/.local/bin/node" ]]; then
    printf 'Node.js %s is already current.\n' "$version"
    return 0
  fi
  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-node.XXXXXX")" || return 1
  if unpack_node_tarball "${NODE_DIST_URL}/${version}/node-${version}-linux-${arch}.tar.gz" "$work_dir"; then
    dir="node-${version}-linux-${arch}"
  elif [[ "$arch" == x64 ]]; then
    print_warning "Official Node.js binary does not run here" "Trying the glibc 2.17 build of unofficial-builds.nodejs.org."
    index="$(fetch_url "${NODE_UNOFFICIAL_URL}/index.json")" || result=1
    version="$(printf '%s\n' "$index" | node_index_release "$NODE_TARGET_MAJOR" linux-x64-glibc-217)"
    if (( result == 0 )) && [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
      unpack_node_tarball "${NODE_UNOFFICIAL_URL}/${version}/node-${version}-linux-x64-glibc-217.tar.gz" "$work_dir"; then
      dir="node-${version}-linux-x64-glibc-217"
    fi
  fi
  rm -rf "$work_dir"
  [[ -n "$dir" ]] || return 1
  mkdir -p "${HOME}/.local/bin" || return 1
  for command in node npm npx corepack; do
    [[ ! -e "${HOME}/.local/opt/${dir}/bin/${command}" ]] || ln -sfn "${HOME}/.local/opt/${dir}/bin/${command}" "${HOME}/.local/bin/${command}" || return 1
  done
  # Older copies installed here; the new one is verified.
  for old in "${HOME}"/.local/opt/node-v*; do
    [[ -d "$old" && "$old" != "${HOME}/.local/opt/${dir}" ]] || continue
    rm -rf "$old" || true
  done
  hash -r 2>/dev/null || true
}
