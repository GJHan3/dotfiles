#!/usr/bin/env bash
# A local repo demo for trying the team workspace isolation of AI中心 by hand: local bare
# "remotes", a manifest repository, a mirror and a synced leader workspace, all under
# REPO_DEMO_DIR (default ~/repo-demo). Uses only the local git-repo clone of the tests; never
# touches the network, the git global config, ~/.config/agent-msg or ~/.ssh.
#   repo-demo.sh setup | status | clean [--yes]
set -euo pipefail

DEMO_DIR="${REPO_DEMO_DIR:-$HOME/repo-demo}"
[[ "$DEMO_DIR" == /* ]] || DEMO_DIR="$PWD/$DEMO_DIR"
DEMO_DIR="${DEMO_DIR%/}"
MARKER="$DEMO_DIR/.repo-demo"
GIT_REPO="${AGENT_MSG_GIT_REPO:-${XDG_CACHE_HOME:-$HOME/.cache}/agent-msg-tests/git-repo}"
STATE_DIR="${AGENT_MSG_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-msg}"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
PROJECTS="buildroot-demo kernel-demo app lib boards/foo docs tools"
# Only local file:// remotes, whatever the git config of the user says.
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
unset REPO_URL REPO_REV GIT_DIR GIT_WORK_TREE

usage() {
  echo "用法：$(basename "$0") setup | status | clean [--yes]" >&2
  echo "  演示目录：\$REPO_DEMO_DIR，默认 ~/repo-demo（现在是 ${DEMO_DIR}）" >&2
  exit 2
}

size() { du -sh "$1" 2>/dev/null | cut -f1; }
is_complete() { [[ -f "$MARKER" ]] && grep -q '^complete' "$MARKER" && [[ -f "$DEMO_DIR/workspace/.repo/project.list" ]]; }
# Refuse to remove anything but a marked demo directory.
safe_dir() {
  [[ -n "$DEMO_DIR" && "$DEMO_DIR" == /* && "$DEMO_DIR" != / && "$DEMO_DIR" != "${HOME%/}" && -f "$MARKER" ]] || {
    echo "拒绝删除 ${DEMO_DIR}：不是 repo-demo.sh 建的目录" >&2
    exit 1
  }
}
sha1() {
  if command -v sha1sum >/dev/null; then sha1sum; else shasum -a 1; fi
}
# The team workspaces AI中心 made for this demo: see workspacePath in repo.mjs.
team_base() {
  local root
  root="$(cd "$DEMO_DIR/workspace" 2>/dev/null && pwd -P)" || return 1
  echo "$STATE_DIR/workspaces/workspace-$(printf %s "$root" | sha1 | cut -c1-8)"
}
teams() {
  local base dir
  base="$(team_base)" || return 0
  for dir in "$base"/*; do
    [[ -d "$dir" ]] && echo "$dir"
  done
  return 0
}
# Bare repositories under $1, .repo left out.
count_git() { find "$1" -path "$1/.repo" -prune -o -type d -name '*.git' -print -prune 2>/dev/null | wc -l | tr -d ' '; }
# repo list in the leader workspace, with its own launcher: the projects of the manifest.
ws_list() {
  (cd "$DEMO_DIR/workspace" && ./.repo/repo/repo list "$@" --all </dev/null 2>/dev/null) || true
}

git_demo() { git -c user.name=repo-demo -c user.email=repo-demo@example.invalid "$@"; }
commit() { git_demo -C "$1" add -A && git_demo -C "$1" commit -qm "$2"; }

# Write the three commits of one project into its seed work tree.
seed_project() {
  local name="$1" seed="$2"
  case "$name" in
  buildroot-demo)
    mkdir -p "$seed/configs" "$seed/dl"
    : >"$seed/dl/.gitkeep"
    echo "output/" >"$seed/.gitignore"
    printf 'BR2_arm=y\nBR2_DEFCONFIG_NAME="foo"\n' >"$seed/configs/foo_defconfig"
    commit "$seed" "add foo_defconfig"
    cat >"$seed/Makefile" <<'MAKE'
# A pretend Buildroot: enough to see where downloads, ccache and the output go.
O ?= output
.DEFAULT_GOAL := all
BR2_DL_DIR ?= $(CURDIR)/dl
BR2_CCACHE_DIR ?= $(HOME)/.buildroot-ccache

help:
	@echo "BR2_DL_DIR=$(BR2_DL_DIR)"
	@echo "BR2_CCACHE_DIR=$(BR2_CCACHE_DIR)"
	@echo "O=$(O)"

%_defconfig: configs/%_defconfig
	@mkdir -p $(O)
	@cp $< $(O)/.config
	@echo "BR2_CCACHE=y" >>$(O)/.config
	@echo "BR2_CCACHE_USE_BASEDIR=y" >>$(O)/.config
	@echo "wrote $(O)/.config"

all:
	@mkdir -p $(O)/images
	@echo "demo image built from $(CURDIR)" >$(O)/images/demo.img
	@echo "wrote $(O)/images/demo.img"

.PHONY: help all
MAKE
    commit "$seed" "add a Makefile"
    printf '# buildroot-demo\n\nmake help O=output/demo\n' >"$seed/README.md"
    commit "$seed" "add a README"
    ;;
  kernel-demo | app)
    local sub=drivers
    [[ "$name" == app ]] && sub=src
    mkdir -p "$seed/$sub"
    echo "# $name" >"$seed/README.md"
    commit "$seed" "start $name"
    echo "int demo_init(void) { return 0; }" >"$seed/$sub/demo.c"
    commit "$seed" "add $sub/demo.c"
    echo "int demo_exit(void) { return 0; }" >>"$seed/$sub/demo.c"
    commit "$seed" "add demo_exit"
    ;;
  *)
    echo "# $name" >"$seed/README.md"
    commit "$seed" "start $name"
    echo "version 1" >"$seed/VERSION"
    commit "$seed" "add VERSION"
    echo "version 2" >"$seed/VERSION"
    commit "$seed" "bump VERSION"
    ;;
  esac
}

seed_manifest() {
  local seed="$1" remotes="$2"
  cat >"$seed/default.xml" <<XML
<manifest>
  <remote name="demo" fetch="file://$remotes/" />
  <default remote="demo" revision="main" />
  <project name="buildroot-demo" />
  <project name="kernel-demo" />
  <project name="app" />
  <project name="lib" />
  <project name="docs" />
</manifest>
XML
  mkdir -p "$seed/boards" "$seed/local_manifests"
  cat >"$seed/boards/foo.xml" <<'XML'
<manifest>
  <include name="default.xml" />
  <project name="boards/foo" path="board/foo" />
</manifest>
XML
  cat >"$seed/local_manifests/demo.xml" <<'XML'
<!-- An example of local_manifests: repo-demo.sh copies it into .repo/local_manifests/. -->
<manifest>
  <project name="tools" />
</manifest>
XML
  commit "$seed" "add the demo manifests"
}

# repo init + local_manifests + repo sync in $1, with the extra init options after it. repo's
# output goes to .setup.log, shown only when a step fails.
init_sync() {
  local dir="$1" launcher="$GIT_REPO/repo" revision log="$DEMO_DIR/.setup.log"
  shift
  revision="$(git -C "$GIT_REPO" symbolic-ref --short HEAD 2>/dev/null || git -C "$GIT_REPO" rev-parse HEAD)"
  mkdir -p "$dir/.repo/local_manifests"
  git -C "$DEMO_DIR/remotes/manifest.git" show main:local_manifests/demo.xml >"$dir/.repo/local_manifests/demo.xml"
  if ! (cd "$dir" && "$launcher" init -q --repo-url="$GIT_REPO" --repo-rev="$revision" --no-repo-verify \
    -u "file://$DEMO_DIR/remotes/manifest.git" -b main -m boards/foo.xml "$@" </dev/null >>"$log" 2>&1 &&
    "$launcher" sync -q -j4 --no-clone-bundle </dev/null >>"$log" 2>&1); then
    echo "repo 失败（${dir}），日志的最后几行：" >&2
    tail -n 20 "$log" >&2
    echo "再运行 setup 会重建。" >&2
    exit 1
  fi
}

setup() {
  local start=$SECONDS name seed
  if is_complete; then
    echo "演示环境已经建好：$DEMO_DIR"
    status
    return 0
  fi
  if [[ ! -x "$GIT_REPO/repo" ]]; then
    echo "没有本地的 git-repo：$GIT_REPO" >&2
    echo "演示不联网。要用的话自己克隆一份（需要网络）：" >&2
    echo "  git clone https://gerrit.googlesource.com/git-repo $GIT_REPO" >&2
    echo "或者把 AGENT_MSG_GIT_REPO 设成已有的 git-repo 目录。" >&2
    exit 1
  fi
  GIT_REPO="$(cd "$GIT_REPO" && pwd -P)"
  command -v python3 >/dev/null || { echo "repo 需要 python3" >&2; exit 1; }
  if [[ -f "$MARKER" ]]; then
    echo "上次没有建完，重建 $DEMO_DIR"
    safe_dir
    rm -rf -- "$DEMO_DIR"
  elif [[ -e "$DEMO_DIR" && -n "$(ls -A "$DEMO_DIR" 2>/dev/null)" ]]; then
    echo "$DEMO_DIR 已经存在、不是空的，也不是 repo-demo.sh 建的：不覆盖。用 REPO_DEMO_DIR 换个目录。" >&2
    exit 1
  fi

  mkdir -p "$DEMO_DIR"
  echo "repo-demo.sh $(date '+%Y-%m-%d %H:%M:%S')" >"$MARKER"
  local remotes="$DEMO_DIR/remotes" seeds="$DEMO_DIR/.seeds"
  mkdir -p "$remotes" "$seeds"
  # shellcheck disable=SC1111 # Chinese quotation marks, part of the text
  echo "建本地“远端”：$remotes"
  for name in $PROJECTS manifest; do
    seed="$seeds/$name"
    # On main before the first commit; init.defaultBranch needs git 2.28.
    git_demo init -q "$seed" && git -C "$seed" symbolic-ref HEAD refs/heads/main
    if [[ "$name" == manifest ]]; then seed_manifest "$seed" "$remotes"; else seed_project "$name" "$seed"; fi
    mkdir -p "$(dirname "$remotes/$name.git")"
    git_demo clone -q --bare "$seed" "$remotes/$name.git"
  done
  rm -rf -- "$seeds"

  echo "建镜像：$DEMO_DIR/mirror"
  init_sync "$DEMO_DIR/mirror" --mirror
  echo "建领导工作区：$DEMO_DIR/workspace"
  init_sync "$DEMO_DIR/workspace"
  echo "complete $(date '+%Y-%m-%d %H:%M:%S')" >>"$MARKER"

  echo
  echo "建好了：${DEMO_DIR}，用时 $((SECONDS - start)) 秒，占用 $(size "$DEMO_DIR")"
  echo
  echo "下一步："
  echo "  1. 在自己的 tmux 里新开一个窗口：cd $DEMO_DIR/workspace/kernel-demo"
  # shellcheck disable=SC1111 # Chinese quotation marks, part of the text
  echo "  2. 开 Claude 或 Codex，让它“提出一个两人团队改 kernel-demo”；在 AI中心 的申请卡片上点 Review，"
  echo "     镜像选 $DEMO_DIR/mirror，再点 Open。"
  # shellcheck disable=SC1111 # Chinese quotation marks, part of the text
  echo "完整步骤见 docs/agent-msg.md 的“repo 工作区隔离 / 怎么试”。"
}

status() {
  local part path branch dir
  if [[ ! -e "$DEMO_DIR" ]]; then
    echo "没有演示环境：$DEMO_DIR 不存在。运行 $SELF setup"
    return 0
  fi
  if [[ ! -f "$MARKER" ]]; then
    echo "$DEMO_DIR 不是 repo-demo.sh 建的"
    return 0
  fi
  if is_complete; then echo "演示环境：${DEMO_DIR}（已经建好，$(size "$DEMO_DIR")）"; else echo "演示环境：${DEMO_DIR}（没有建完，再运行 setup 会重建）"; fi
  for part in remotes mirror workspace; do
    path="$DEMO_DIR/$part"
    if [[ ! -d "$path" ]]; then
      printf '  %-10s 不在\n' "$part"
      continue
    fi
    case "$part" in
    remotes)
      local repos
      repos="$(count_git "$path")"
      if [[ -d "$path/manifest.git" ]]; then
        printf '  %-10s %s 个仓库（%s 个项目 + manifest），%s\n' "$part" "$repos" "$((repos - 1))" "$(size "$path")"
      else
        printf '  %-10s %s 个仓库，%s\n' "$part" "$repos" "$(size "$path")"
      fi
      ;;
    mirror)
      local names name mirrored=0
      names="$(ws_list -n)"
      if [[ -z "$names" ]]; then
        printf '  %-10s %s（读不出工作区的项目，没法数）\n' "$part" "$(size "$path")"
      else
        while IFS= read -r name; do
          [[ -d "$path/$name.git" ]] && mirrored=$((mirrored + 1))
        done <<<"$names"
        printf '  %-10s %s 个项目，%s\n' "$part" "$mirrored" "$(size "$path")"
      fi
      ;;
    workspace)
      local dirs
      dirs="$(ws_list -p)"
      if [[ -n "$dirs" ]]; then
        printf '  %-10s %s 个项目，%s\n' "$part" "$(printf '%s\n' "$dirs" | wc -l | tr -d ' ')" "$(size "$path")"
        while IFS= read -r dir; do
          branch="$(git -C "$path/$dir" symbolic-ref -q --short HEAD 2>/dev/null || echo "（没有分支，$(git -C "$path/$dir" rev-parse --short HEAD 2>/dev/null || echo 没有检出)）")"
          printf '    %-16s %s\n' "$dir" "$branch"
        done <<<"$dirs"
      else
        printf '  %-10s 没有同步完，%s\n' "$part" "$(size "$path")"
      fi
      ;;
    esac
  done
  local found=""
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    if [[ -z "$found" ]]; then
      echo "AI中心 为这个演示建的团队工作区："
      found=1
    fi
    printf '  %s（%s）\n' "$dir" "$(size "$dir")"
  done < <(teams)
  [[ -n "$found" ]] || echo "AI中心 还没有为这个演示建团队工作区"
}

clean() {
  local yes="" dir answer
  case "${1:-}" in
  "") ;;
  --yes) yes=1 ;;
  *) usage ;;
  esac
  [[ $# -le 1 ]] || usage
  if [[ ! -e "$DEMO_DIR" ]]; then
    echo "没有演示环境：$DEMO_DIR 不存在"
    return 0
  fi
  safe_dir
  local listed=""
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    if [[ -z "$listed" ]]; then
      echo "AI中心 为这个演示建的团队工作区（不自动删：可能还有团队在用；它们借用演示镜像，删了演示目录就不能再同步）："
      listed=1
    fi
    printf '  %s（%s）\n' "$dir" "$(size "$dir")"
  done < <(teams)
  if [[ -n "$listed" ]]; then
    echo "先在 AI中心 里暂停或关掉这些团队，再自己删："
    while IFS= read -r dir; do
      [[ -n "$dir" ]] && printf "  rm -rf -- '%s' '%s.sync.log'\n" "$dir" "$dir"
    done < <(teams)
    echo
  fi
  echo "要删除的演示目录：${DEMO_DIR}（$(size "$DEMO_DIR")）"
  # Everything at the top, so whatever the user put in there is seen before it goes.
  local entry name note
  for entry in "$DEMO_DIR"/* "$DEMO_DIR"/.[!.]* "$DEMO_DIR"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    case "$name" in
    .repo-demo | .setup.log | remotes | mirror | workspace) note="" ;;
    *) note="（不是演示建的）" ;;
    esac
    printf '  %-10s %s%s\n' "$name" "$(size "$entry")" "$note"
  done
  if [[ -z "$yes" ]]; then
    if [[ ! -t 0 ]]; then
      echo "不是在终端里运行：加 --yes 才删" >&2
      exit 1
    fi
    read -r -p "删除 ${DEMO_DIR}？[y/N] " answer || answer=""
    case "$answer" in
    y | Y | yes | YES) ;;
    *)
      echo "没有删除"
      return 0
      ;;
    esac
  fi
  safe_dir
  rm -rf -- "$DEMO_DIR"
  echo "已删除 $DEMO_DIR"
  # Claude's trust of team workspaces that are gone, see claude-trust.mjs; only reads when none are.
  node "$(dirname "$SELF")/team.mjs" claude-trust-sweep || echo "没能清理 Claude 对已删除团队工作区的信任记录" >&2
}

case "${1:-}" in
setup)
  [[ $# -eq 1 ]] || usage
  setup
  ;;
status)
  [[ $# -eq 1 ]] || usage
  status
  ;;
clean)
  shift
  clean "$@"
  ;;
*) usage ;;
esac
