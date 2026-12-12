#!/usr/bin/env bash

# Official release manifests, the same source https://antigravity.google/cli/install.sh uses.
AGY_MANIFEST_URL=https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests

# Print one string value from a flat JSON object.
agy_manifest_value() {
  printf '%s\n' "$1" | sed -n 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
}

# Download, verify, and unpack the binary into a work directory, then install it.
unpack_agy() {
  local url=$1 sha512=$2 work_dir=$3 archive="$3/agy.tar.gz"
  retry curl -fL "$url" -o "$archive" || return 1
  if ! printf '%s  %s\n' "$sha512" "$archive" | sha512sum -c - >/dev/null 2>&1; then
    echo "Antigravity CLI checksum does not match the release manifest." >&2
    return 1
  fi
  tar -C "$work_dir" -xzf "$archive" antigravity || return 1
  "${work_dir}/antigravity" --version >/dev/null || return 1
  mkdir -p "${HOME}/.local/bin" || return 1
  install -m 0755 "${work_dir}/antigravity" "${HOME}/.local/bin/agy"
}

# Install the binary directly: the official script also configures the shell, which
# could edit the .zshrc linked to this repository.
install_agy_ubuntu() {
  local platform manifest version url sha512 work_dir result=0
  should_install_cmd agy || return 0
  case "$(detect_arch)" in
    x86_64) platform=linux_amd64 ;;
    arm64) platform=linux_arm64 ;;
    *) echo "Skipping Antigravity CLI: unsupported architecture $(uname -m)" >&2; return 1 ;;
  esac
  manifest="$(fetch_url "${AGY_MANIFEST_URL}/${platform}.json")" || return 1
  version="$(agy_manifest_value "$manifest" version)"
  url="$(agy_manifest_value "$manifest" url)"
  sha512="$(agy_manifest_value "$manifest" sha512)"
  if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+)*$ || "$url" != https://*.tar.gz || ! "$sha512" =~ ^[0-9a-f]{128}$ ]]; then
    echo "The Antigravity CLI release manifest has an unexpected format." >&2
    return 1
  fi
  if release_is_current agy "$version"; then
    return 0
  fi

  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-agy.XXXXXX")" || return 1
  unpack_agy "$url" "$sha512" "$work_dir" || result=1
  rm -rf "$work_dir"
  return "$result"
}
