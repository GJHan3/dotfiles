# Enable Powerlevel10k instant prompt. Should stay close to the top of ~/.zshrc.
# Initialization code that may require console input (password prompts, [y/n]
# confirmations, etc.) must go above this block; everything else may go below.
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# Core environment.
typeset -g DOTFILES_REPO_DIR="${${(%):-%x}:A:h:h}"

if [[ -f "$HOME/.config/zsh/path.zsh" ]]; then
  source "$HOME/.config/zsh/path.zsh"
fi

if [[ -f "$HOME/.zsh.secrets" ]]; then
  source "$HOME/.zsh.secrets"
fi

alias vim="nvim"

# Platform detection.
case "$(uname -s)" in
  Darwin)
    export DOTFILES_OS="macos"
    ;;
  Linux)
    export DOTFILES_OS="linux"
    ;;
  *)
    export DOTFILES_OS="unknown"
    ;;
esac

autoload -Uz add-zsh-hook

# Startup repairs.
_dotfiles_real_home() {
  emulate -L zsh

  local real_home=""

  if command -v getent >/dev/null 2>&1; then
    real_home="$(getent passwd "$USER" 2>/dev/null | cut -d: -f6)"
  elif [[ "$DOTFILES_OS" == "macos" ]] && command -v dscl >/dev/null 2>&1; then
    real_home="$(dscl . -read "/Users/$USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
  fi

  if [[ -z "$real_home" ]]; then
    real_home="$HOME"
  fi

  printf "%s" "$real_home"
}

_dotfiles_fix_xauthority() {
  emulate -L zsh

  local real_home xauthority_source

  [[ -n "${DISPLAY:-}" ]] || return 0

  real_home="$(_dotfiles_real_home)"
  xauthority_source="${real_home}/.Xauthority"

  if [[ -z "${XAUTHORITY:-}" && -f "$xauthority_source" ]]; then
    export XAUTHORITY="$xauthority_source"
  fi
}

_dotfiles_fix_xauthority

_dotfiles_force_english_input() {
  emulate -L zsh

  [[ "$DOTFILES_OS" == "macos" ]] || return 0
  command -v im-select >/dev/null 2>&1 || return 0

  im-select com.apple.keylayout.ABC >/dev/null 2>&1 || true
}

_dotfiles_force_english_input

_dotfiles_reset_terminal_input_modes() {
  emulate -L zsh

  [[ -t 1 ]] || return 0

  # Some remote programs leave mouse reporting enabled when SSH disconnects
  # abruptly. Reset the common mouse-tracking modes before each prompt and
  # after ssh exits so wheel events are not printed as raw escape sequences.
  printf '\e[?1000l\e[?1002l\e[?1003l\e[?1005l\e[?1006l\e[?1015l'
}

add-zsh-hook precmd _dotfiles_reset_terminal_input_modes

ssh() {
  emulate -L zsh

  if [[ -t 0 && -t 1 && -n "$TMUX" && -n "$TMUX_PANE" ]]; then
    # Show on the pane label where this goes, and tell the other side which pane it comes
    # from (tmux server and pane ID), so that agent-msg finds the agents opened through it.
    local login="$(_dotfiles_ssh_info "$@")"
    tmux set-option -p -t "$TMUX_PANE" @ssh_host "${login%%$'\t'*}" \; \
      set-option -p -t "$TMUX_PANE" @ssh_info "${login#*$'\t'}" \; set-option -pu -t "$TMUX_PANE" @ssh_agent 2>/dev/null
    LC_AGENT_MSG_PANE="${${(s:,:)TMUX}[2]}:${TMUX_PANE}" command ssh -o SendEnv=LC_AGENT_MSG_PANE "$@"
  else
    command ssh "$@"
  fi
  local ssh_status=$?
  _dotfiles_reset_terminal_input_modes
  return $ssh_status
}

# Shell framework and prompt.
export ZSH="${HOME}/.oh-my-zsh"
ZSH_THEME="powerlevel10k/powerlevel10k"
plugins=(
  git
  zsh-autosuggestions
  zsh-syntax-highlighting
)
POWERLEVEL9K_DISABLE_CONFIGURATION_WIZARD=true

if [[ -r "${ZSH}/oh-my-zsh.sh" ]]; then
  source "${ZSH}/oh-my-zsh.sh"
fi

if [[ -r "$HOME/.p10k.zsh" ]]; then
  source "$HOME/.p10k.zsh"
fi

# Inside tmux the pane label already shows the directory, so keep the prompt short.
if [[ -n "${TMUX:-}" ]]; then
  typeset -g POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=(vcs prompt_char)
fi

# Shared helper functions, one file per topic.
for functions_rc in "$DOTFILES_REPO_DIR"/config/zsh/functions/*.zsh(N); do
  source "$functions_rc"
done
unset functions_rc

# Terminal integrations.
test -e "${HOME}/.iterm2_shell_integration.zsh" && source "${HOME}/.iterm2_shell_integration.zsh"

if [[ "$DOTFILES_OS" == "macos" && -z "$SSH_CONNECTION" ]]; then
  export DISPLAY=:0
fi

# Local overrides.
if [[ -d "$HOME/.config/zsh/local" ]]; then
  for local_rc in "$HOME/.config/zsh/local"/*.zsh(N); do
    source "$local_rc"
  done
fi

# Use if, not &&: a missing file would make the first prompt report an error.
if [[ -f ~/.zshrc.local ]]; then
  source ~/.zshrc.local
fi
