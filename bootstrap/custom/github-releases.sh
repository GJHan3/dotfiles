#!/usr/bin/env bash

# Anonymous API calls are rate-limited per IP, which shared CI runners exhaust.
# Use GITHUB_TOKEN when present and fall back to an anonymous request.
fetch_github_api() {
  local response
  if [[ -n "${GITHUB_TOKEN:-}" ]] &&
    response="$(printf 'Authorization: Bearer %s\n' "$GITHUB_TOKEN" | curl -fsSL -H @- "$1" 2>/dev/null)"; then
    printf '%s\n' "$response"
    return 0
  fi
  fetch_url "$1"
}

latest_github_version() {
  fetch_github_api "$1" | sed -n 's/.*"tag_name":[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1
}

# tmux uses -V; the other release binaries use --version.
print_release_version() {
  case "${1##*/}" in
    tmux) "$1" -V ;;
    *) "$1" --version ;;
  esac
}

# Release versions look like 1.2.3; tmux adds a letter, such as 3.8a.
is_release_version() {
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)*[a-z]?$ ]]
}

# True when the bootstrap-managed binary already reports this exact version.
release_is_current() {
  local binary="${HOME}/.local/bin/$1" version=$2 output
  is_release_version "$version" && [[ -x "$binary" ]] || return 1
  output="$(print_release_version "$binary" 2>/dev/null)" || return 1
  printf '%s\n' "$output" | grep -Eq "(^|[^0-9.])${version//./\\.}([^0-9A-Za-z.]|\$)"
}

install_neovim_ubuntu() {
  install_neovim_release neovim/neovim
}

# For glibc older than the official builds need (bootstrap/requirements.tsv): the Neovim
# project's own builds for older systems, in neovim/neovim-releases ("Unsupported Nvim
# releases", glibc 2.17), with the same asset names.
install_neovim_compat() {
  install_neovim_release neovim/neovim-releases
}

# Usage: install_neovim_release <owner/repo>: its latest release, or "stable" if that cannot
# be found out.
install_neovim_release() {
  local repo=$1 arch archive_name download_url tmp_archive install_dir version tag=stable
  should_install_cmd nvim || return 0
  arch="$(detect_arch)" || return 1
  case "$arch" in
    x86_64) archive_name=nvim-linux-x86_64.tar.gz ;;
    arm64) archive_name=nvim-linux-arm64.tar.gz ;;
    *) echo "Skipping Neovim install: unsupported architecture $(uname -m)" >&2; return 1 ;;
  esac
  version="$(latest_github_version "https://api.github.com/repos/${repo}/releases/latest" || true)"
  if release_is_current nvim "$version"; then
    return 0
  fi
  ! is_release_version "$version" || tag="v${version}"
  download_url="https://github.com/${repo}/releases/download/${tag}/${archive_name}"
  tmp_archive="/tmp/${archive_name}"
  install_dir="${HOME}/.local/opt/nvim-linux-${arch}"
  retry curl -fL "$download_url" -o "$tmp_archive" || return 1
  rm -rf "$install_dir" || return 1
  mkdir -p "${HOME}/.local/opt" "${HOME}/.local/bin" || return 1
  tar -C "${HOME}/.local/opt" -xzf "$tmp_archive" || return 1
  "${install_dir}/bin/nvim" --version >/dev/null || return 1
  ln -sfn "${install_dir}/bin/nvim" "${HOME}/.local/bin/nvim" || return 1
}

# Download, unpack, verify, and install binaries from one release asset.
# Usage: unpack_github_release <url> <work-dir> <binary>...
unpack_github_release() {
  local url=$1 work_dir=$2 archive unpacked binary binary_path
  shift 2
  archive="${work_dir}/${url##*/}"
  unpacked="${work_dir}/unpacked"
  mkdir -p "$unpacked" "${HOME}/.local/bin" || return 1
  retry curl -fL "$url" -o "$archive" || return 1
  case "$archive" in
    *.tar.gz) tar -C "$unpacked" -xzf "$archive" || return 1 ;;
    *.zip) unzip -q "$archive" -d "$unpacked" || return 1 ;;
    *) echo "Unsupported release archive: ${archive##*/}" >&2; return 1 ;;
  esac

  # Verify every binary before replacing any installed one.
  for binary in "$@"; do
    binary_path="$(find "$unpacked" -type f -name "$binary" | head -n 1)"
    [[ -n "$binary_path" ]] || { echo "${binary} was not found in ${archive##*/}." >&2; return 1; }
    print_release_version "$binary_path" >/dev/null || return 1
  done
  for binary in "$@"; do
    binary_path="$(find "$unpacked" -type f -name "$binary" | head -n 1)"
    install -m 0755 "$binary_path" "${HOME}/.local/bin/${binary}" || return 1
  done
}

# Install the latest release of a tool that ships standalone binaries.
# Usage: install_github_release <label> <owner/repo> <x86_64-asset> <arm64-asset> <binary>...
# {version} in an asset name is replaced with the release version. The first
# binary is the main command and decides whether the tool is already current.
install_github_release() {
  local label=$1 repo=$2 asset_x86_64=$3 asset_arm64=$4 asset version work_dir result=0
  shift 4
  # An apt copy is usually much older, so it does not count as installed.
  should_install_cmd "$1" || need_apt_package "$1" || return 0
  case "$(detect_arch)" in
    x86_64) asset=$asset_x86_64 ;;
    arm64) asset=$asset_arm64 ;;
    *) echo "Skipping ${label}: unsupported architecture $(uname -m)" >&2; return 1 ;;
  esac
  version="$(latest_github_version "https://api.github.com/repos/${repo}/releases/latest")" || return 1
  is_release_version "$version" || { echo "Failed to detect a safe latest ${label} version." >&2; return 1; }
  if release_is_current "$1" "$version"; then
    return 0
  fi

  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-release.XXXXXX")" || return 1
  unpack_github_release "https://github.com/${repo}/releases/download/v${version}/${asset//\{version\}/$version}" "$work_dir" "$@" || result=1
  rm -rf "$work_dir"
  return "$result"
}

# Remove the apt copy that bootstrap used to install, once the release works. Keep it
# when other packages need it, such as a server metapackage that includes tmux.
remove_replaced_apt_package() {
  local package=$1 removals
  need_apt_package "$package" || return 0
  release_binary_works "$package" || return 1
  removals="$(apt-get -s remove "$package" 2>/dev/null | grep -c '^Remv ' || true)"
  [[ "$removals" == 1 ]] || return 0
  run_apt_get remove "$package"
}

release_binary_works() {
  print_release_version "${HOME}/.local/bin/$1" >/dev/null 2>&1
}

install_tmux_ubuntu() {
  install_github_release Tmux tmux/tmux-builds \
    "tmux-{version}-linux-x86_64.tar.gz" "tmux-{version}-linux-arm64.tar.gz" tmux || return 1
  remove_replaced_apt_package tmux
}

install_fzf_ubuntu() {
  install_github_release fzf junegunn/fzf \
    "fzf-{version}-linux_amd64.tar.gz" "fzf-{version}-linux_arm64.tar.gz" fzf || return 1
  remove_replaced_apt_package fzf
}

install_lazygit_ubuntu() {
  install_github_release LazyGit jesseduffield/lazygit \
    "lazygit_{version}_linux_x86_64.tar.gz" "lazygit_{version}_linux_arm64.tar.gz" lazygit
}

install_yazi_ubuntu() {
  install_github_release Yazi sxyazi/yazi \
    yazi-x86_64-unknown-linux-musl.zip yazi-aarch64-unknown-linux-musl.zip yazi ya
}

install_stylua_ubuntu() {
  install_github_release StyLua JohnnyMorganz/StyLua \
    stylua-linux-x86_64-musl.zip stylua-linux-aarch64-musl.zip stylua
}
