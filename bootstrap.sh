#!/usr/bin/env bash

set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOOTSTRAP_DIR="${DOTFILES_DIR}/bootstrap"
TOOLS_MANIFEST="${BOOTSTRAP_DIR}/tools.tsv"
DEPENDENCY_MANIFEST="${BOOTSTRAP_DIR}/dependencies.tsv"
OPTIONAL_MANIFEST="${BOOTSTRAP_DIR}/optional.tsv"
REQUIREMENTS_MANIFEST="${BOOTSTRAP_DIR}/requirements.tsv"
AGENTS_DIR="${DOTFILES_DIR}/agents"
MCP_MANIFEST="${AGENTS_DIR}/mcp.tsv"
SKILLS_MANIFEST="${AGENTS_DIR}/skills.tsv"
SKILLS_STATE_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/dotfiles/agent-skills.tsv"
MCP_STATE_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/dotfiles/agent-mcp.tsv"
LINK_BACKUP_DIR="${HOME}/.local/state/dotfiles-backup/$(date +%Y%m%d-%H%M%S)-$$"

OH_MY_ZSH_DIR="${HOME}/.oh-my-zsh"
P10K_DIR="${OH_MY_ZSH_DIR}/custom/themes/powerlevel10k"
ZSH_CUSTOM_DIR="${OH_MY_ZSH_DIR}/custom"
ZSH_AUTOSUGGESTIONS_DIR="${ZSH_CUSTOM_DIR}/plugins/zsh-autosuggestions"
ZSH_SYNTAX_HIGHLIGHTING_DIR="${ZSH_CUSTOM_DIR}/plugins/zsh-syntax-highlighting"

INTERACTIVE=0
UPDATE_ONLY=0
LINK_ONLY=0
LIST_TOOLS=0
DRY_RUN=0
ONLY_TOOLS=""
SKIP_TOOLS=""
WITH_TOOLS=""
CURRENT_OS=""
INSTALL_FAILURE_COUNT=0
INSTALL_FAILURE_MESSAGES=()
SUDO_SESSION_STARTED=0
SUDO_SESSION_FAILED=0
SUDO_KEEPALIVE_PID=""
SUDO_KEEPALIVE_INTERVAL_SECONDS=50
RETRY_DELAY_SECONDS=3
PHASE_NAME=""
PHASE_STARTED_AT=0
PHASE_TIMINGS=""
LARK_SKILLS_REFRESHED=0
NPM_PREFIX_FAILED=0

NPM_MIRROR_REGISTRY="https://registry.npmmirror.com"
NPM_OFFICIAL_REGISTRY="https://registry.npmjs.org"
NODE_MIN_MAJOR=26
NODE_TARGET_MAJOR=""
NODE_RELEASE_INDEX="https://nodejs.org/dist/index.json"
NODE_DIST_URL="https://nodejs.org/dist"
NODE_UNOFFICIAL_URL="https://unofficial-builds.nodejs.org/download/release"
NODESOURCE_KEYRING="/usr/share/keyrings/nodesource.gpg"
NODESOURCE_SOURCE_FILE="/etc/apt/sources.list.d/nodesource.sources"
TAILSCALE_STABLE_URL="https://pkgs.tailscale.com/stable"
TAILSCALE_KEYRING="/usr/share/keyrings/tailscale-archive-keyring.gpg"
TAILSCALE_SOURCE_FILE="/etc/apt/sources.list.d/tailscale.list"
MACFUSE_CASK=macfuse
SSHFS_RELEASE_API="https://api.github.com/repos/libfuse/sshfs/releases/latest"

COLOR_RESET=""
COLOR_BOLD=""
COLOR_NEXT=""
COLOR_WARN=""
COLOR_INFO=""
COLOR_DONE=""
COLOR_COMMAND=""

[[ ! -t 0 || ! -t 1 ]] || INTERACTIVE=1

# shellcheck source=bootstrap/lib/core.sh
. "${BOOTSTRAP_DIR}/lib/core.sh"
# shellcheck source=bootstrap/lib/manifest.sh
. "${BOOTSTRAP_DIR}/lib/manifest.sh"
# shellcheck source=bootstrap/installers/npm.sh
. "${BOOTSTRAP_DIR}/installers/npm.sh"
# shellcheck source=bootstrap/installers/agent-mcp.sh
. "${BOOTSTRAP_DIR}/installers/agent-mcp.sh"
# shellcheck source=bootstrap/installers/agent-skills.sh
. "${BOOTSTRAP_DIR}/installers/agent-skills.sh"
# shellcheck source=bootstrap/links.sh
. "${BOOTSTRAP_DIR}/links.sh"
# shellcheck source=bootstrap/custom/cli.sh
. "${BOOTSTRAP_DIR}/custom/cli.sh"
# shellcheck source=bootstrap/custom/claude.sh
. "${BOOTSTRAP_DIR}/custom/claude.sh"
# shellcheck source=bootstrap/custom/node.sh
. "${BOOTSTRAP_DIR}/custom/node.sh"
# shellcheck source=bootstrap/custom/github-releases.sh
. "${BOOTSTRAP_DIR}/custom/github-releases.sh"
# shellcheck source=bootstrap/custom/agy.sh
. "${BOOTSTRAP_DIR}/custom/agy.sh"
# shellcheck source=bootstrap/custom/network.sh
. "${BOOTSTRAP_DIR}/custom/network.sh"
# shellcheck source=bootstrap/custom/sshfs.sh
. "${BOOTSTRAP_DIR}/custom/sshfs.sh"
# shellcheck source=bootstrap/platforms/macos.sh
. "${BOOTSTRAP_DIR}/platforms/macos.sh"
# shellcheck source=bootstrap/platforms/ubuntu.sh
. "${BOOTSTRAP_DIR}/platforms/ubuntu.sh"
# shellcheck source=bootstrap/workflow.sh
. "${BOOTSTRAP_DIR}/workflow.sh"

main() {
  parse_args "$@"
  setup_colors
  validate_manifests
  validate_tool_filters
  expand_tool_dependencies

  if [[ $LIST_TOOLS -eq 1 ]]; then
    list_manifest_tools
    return 0
  fi

  CURRENT_OS="$(detect_os)"
  case "$CURRENT_OS" in
    macos|ubuntu) ;;
    unsupported-linux) echo "Only Ubuntu/Debian Linux is supported by bootstrap.sh." >&2; return 1 ;;
    *) echo "Unsupported operating system." >&2; return 1 ;;
  esac

  if [[ $DRY_RUN -eq 1 ]]; then
    print_install_plan
    return 0
  fi

  # From here on, a failed step is recorded and the others still run; the summary at the end
  # lists the failures and makes bootstrap return non-zero.
  refresh_command_paths
  if [[ $LINK_ONLY -eq 1 ]]; then
    link_dotfiles
    need_cmd zsh || warn_missing_zsh INFO
    if ! print_bootstrap_result; then
      return 1
    fi
    return 0
  fi
  ensure_npm_user_prefix
  if [[ $UPDATE_ONLY -eq 1 ]]; then
    print_status_header INFO "Updating managed tools only."
    printf '  Dotfile relinking, Git identity setup, and default shell changes will be skipped.\n'
  fi

  ask_user_first

  begin_phase "System packages"
  case "$CURRENT_OS" in
    macos) install_packages_macos ;;
    ubuntu) install_packages_ubuntu ;;
  esac
  ensure_npm_user_prefix

  begin_phase "Shell framework and fonts"
  run_optional_step "Shell framework" install_shell_framework
  if [[ "$CURRENT_OS" == macos ]]; then
    run_optional_step "Meslo font" install_meslo_fonts "${HOME}/Library/Fonts"
  else
    run_optional_step "Meslo font" install_meslo_fonts "${HOME}/.local/share/fonts"
  fi

  begin_phase "Claude Code"
  if tool_selected claude; then
    run_optional_step "Claude Code" install_claude_native
  fi

  begin_phase "npm CLIs"
  install_manifest_npm_tools
  begin_phase "Lark CLI and skills"
  if tool_selected lark-cli; then
    run_optional_step "Lark CLI" install_lark_cli
  fi
  install_lark_skills
  begin_phase "Agent skills"
  if tool_selected agent-skills; then
    run_optional_step "Agent skills" install_agent_skills
  fi

  if [[ $UPDATE_ONLY -eq 0 ]]; then
    begin_phase "Dotfile links"
    link_dotfiles
    end_phase
    configure_git_identity
    set_default_shell_to_zsh
  fi

  begin_phase "Agent MCP servers"
  if tool_selected agent-mcp; then
    run_optional_step "Agent MCP servers" install_agent_mcps
  fi
  end_phase

  print_post_install_notes
  warn_duplicate_installs
  warn_outdated_tmux_server
  print_phase_timings
  if ! print_bootstrap_result; then
    return 1
  fi
  [[ $UPDATE_ONLY -eq 1 ]] || print_status_header NEXT "Restart your terminal before using the updated shell environment."
}

if [[ "${BOOTSTRAP_SOURCE_ONLY:-0}" -eq 0 ]]; then
  trap stop_sudo_session EXIT
  main "$@"
fi
