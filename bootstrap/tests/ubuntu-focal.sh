#!/usr/bin/env bash
# Installs the dotfiles for real in an ubuntu:20.04 container, as a normal user with sudo, and
# reports what works there: the dry run, the installation, a health check of every tool that is
# selected by default, and the tests of the repository. Nothing is installed on this machine: the
# repository is mounted read-only and copied inside the container, which is removed at the end.
#
#   bootstrap/tests/ubuntu-focal.sh [--out DIR] [--keep] [--node-tarball [MAJOR]] [-- BOOTSTRAP_ARGS...]
#
# --out DIR   where the logs and results.md go (default: a new folder under ${TMPDIR:-/tmp})
# --keep      keep the container, to look around in it afterwards
# --node-tarball [MAJOR]
#             for the tests only, after the health check: the newest official Node.js MAJOR
#             (default 22) from nodejs.org in ~/.local/opt/node-test, and python3 from apt, so the
#             tests run even where bootstrap could not install Node.js. Bootstrap is not changed.
# Arguments after -- go to the real ./bootstrap.sh, such as --skip NAMES.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${UBUNTU_FOCAL_IMAGE:-ubuntu:20.04}"
OUT_DIR=""
KEEP=0
NODE_MAJOR=""
BOOTSTRAP_ARGS=()
while (($#)); do
  case "$1" in
    --out) OUT_DIR=$2; shift 2 ;;
    --keep) KEEP=1; shift ;;
    --node-tarball)
      NODE_MAJOR=22
      shift
      if [[ "${1:-}" =~ ^[0-9]+$ ]]; then NODE_MAJOR=$1; shift; fi
      ;;
    --) shift; BOOTSTRAP_ARGS=("$@"); break ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$OUT_DIR" ]] || OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ubuntu-focal.XXXXXX")"
mkdir -p "$OUT_DIR"
NAME="dotfiles-focal-$(date +%s)-$RANDOM"

cleanup() {
  if ((KEEP)); then
    echo "kept the container: docker exec -it -u dev ${NAME} bash -l; remove it with docker rm -f ${NAME}"
  else
    docker rm -f "$NAME" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

as_root() { docker exec -i "$NAME" bash -c "$1"; }
# As dev, in a login shell, without a terminal: bootstrap sees a non-interactive run.
as_dev() { docker exec -i -u dev -w /home/dev -e HOME=/home/dev -e USER=dev "$NAME" bash -lc "$1" </dev/null; }
step() { printf '\n== %s\n' "$*"; }

step "container ${NAME} from ${IMAGE}; logs in ${OUT_DIR}"
# --init: a process that reaps the children that exit, as on a real machine. Without it they stay
# zombies, which kill -0 counts as running.
docker run -d --init --name "$NAME" -e TZ=Etc/UTC -e DEBIAN_FRONTEND=noninteractive \
  -v "${REPO_DIR}:/src:ro" "$IMAGE" sleep infinity >/dev/null
as_root '
  set -e
  ln -snf /usr/share/zoneinfo/Etc/UTC /etc/localtime && echo Etc/UTC > /etc/timezone
  apt-get update -qq
  apt-get install -y -qq git curl ca-certificates sudo >/dev/null
  useradd -m -s /bin/bash dev
  echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev && chmod 0440 /etc/sudoers.d/dev
' > "${OUT_DIR}/setup.log" 2>&1 || { cat "${OUT_DIR}/setup.log"; exit 1; }
# A worktree's .git points to a folder of this machine, so the copy becomes a repository of its own
# with the same files, for the tests that ask git which files there are.
as_dev '
  set -e
  cp -a /src ~/dotfiles
  cd ~/dotfiles
  if [ -f .git ]; then
    rm .git
    git init -q
    git -c user.name=test -c user.email=test@example.invalid add -A
    git -c user.name=test -c user.email=test@example.invalid commit -qm copy
  fi
' >> "${OUT_DIR}/setup.log" 2>&1 || { cat "${OUT_DIR}/setup.log"; exit 1; }
as_dev 'cat /etc/os-release | grep PRETTY; git --version; python3 --version 2>&1; getconf GNU_LIBC_VERSION' | tee "${OUT_DIR}/system.txt"

step "dry run"
set +e
as_dev 'cd ~/dotfiles && ./bootstrap.sh --dry-run' > "${OUT_DIR}/dry-run.log" 2>&1
DRY_STATUS=$?
set -e
echo "exit ${DRY_STATUS}"

step "real installation: ./bootstrap.sh ${BOOTSTRAP_ARGS[*]:-}"
set +e
quoted=""
((${#BOOTSTRAP_ARGS[@]} == 0)) || quoted="$(printf '%q ' "${BOOTSTRAP_ARGS[@]}")" # none must not become ''
as_dev "cd ~/dotfiles && timeout 3600 ./bootstrap.sh ${quoted}" > "${OUT_DIR}/bootstrap.log" 2>&1
BOOTSTRAP_STATUS=$?
set -e
echo "exit ${BOOTSTRAP_STATUS} (124 is the one-hour timeout)"

# The environment of a new login: zsh if bootstrap made it work, else bash with the same folders.
LOGIN_PATH='export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/bin:$PATH"'

step "health of every tool selected by default"
as_dev "$LOGIN_PATH; echo \$PATH" > "${OUT_DIR}/path.txt" 2>&1 || true
{
  echo "| tool | result | reason / error |"
  echo "|---|---|---|"
} > "${OUT_DIR}/tools.md"
while IFS='|' read -r tool kind package command health platform label fallback; do
  [[ -n "$tool" && "$tool" != \#* ]] || continue
  [[ "$platform" == ubuntu || "$platform" == all ]] || continue
  grep -q "^${tool}|" "${REPO_DIR}/bootstrap/optional.tsv" 2>/dev/null && continue
  for skipped in "${BOOTSTRAP_ARGS[@]}"; do
    [[ ",${skipped}," != *",${tool},"* ]] || continue 2
  done
  # shellcheck disable=SC2016 # expanded in the container
  check="$LOGIN_PATH"'
    cmd='"$(printf %q "$command")"' args='"$(printf %q "$health")"'
    path=$(command -v "$cmd") || { echo "MISSING: $cmd is not on PATH"; exit 3; }
    # shellcheck disable=SC2086
    out=$("$cmd" $args 2>&1 </dev/null); status=$?
    if [ $status -eq 0 ]; then echo "OK: $(printf "%s\n" "$out" | grep -v "^\s*$" | head -n 1)"; exit 0; fi
    echo "FAILED ($status): $(printf "%s\n" "$out" | grep -v "^\s*$" | head -n 3 | tr "\n" " ")"
    real=$(readlink -f "$path")
    if file "$real" 2>/dev/null | grep -q ELF; then ldd "$real" 2>&1 | grep -E "not found|GLIBC" | head -n 5 | sed "s/^/  ldd: /"; fi
    exit 1'
  set +e
  result="$(as_dev "$check" 2>&1)"
  set -e
  first="${result%%$'\n'*}"
  rest="$(printf '%s\n' "$result" | tail -n +2 | tr '\n' ' ')"
  case "$first" in
    OK:*) state=ok; detail="${first#OK: }" ;;
    MISSING:*) state=missing; detail="${first#MISSING: }" ;;
    *) state=failed; detail="${first} ${rest}" ;;
  esac
  [[ -n "$health" ]] || detail="${detail} (no health arguments: only that the command runs)"
  detail="${detail//|/\\|}"
  printf '| %s | %s | %s |\n' "$tool" "$state" "${detail:0:300}" >> "${OUT_DIR}/tools.md"
done < "${REPO_DIR}/bootstrap/tools.tsv"
cat "${OUT_DIR}/tools.md"

step "tests of the repository, with the tools bootstrap installed"
TEST_PATH="$LOGIN_PATH"
if [[ -n "$NODE_MAJOR" ]]; then
  step "for the tests only: official Node.js ${NODE_MAJOR} and python3"
  # shellcheck disable=SC2016 # expanded in the container
  as_dev '
    set -e
    case "$(uname -m)" in x86_64) arch=x64 ;; aarch64) arch=arm64 ;; *) echo "no Node.js for $(uname -m)"; exit 1 ;; esac
    version=$(curl -fsSL https://nodejs.org/dist/index.json | grep -o "\"version\":\"v'"${NODE_MAJOR}"'\.[0-9.]*\"" | head -n 1 | cut -d\" -f4)
    [ -n "$version" ] || { echo "no Node.js '"${NODE_MAJOR}"' in the index"; exit 1; }
    rm -rf ~/.local/opt/node-test && mkdir -p ~/.local/opt/node-test
    curl -fsSL "https://nodejs.org/dist/${version}/node-${version}-linux-${arch}.tar.xz" | tar -xJ --strip-components=1 -C ~/.local/opt/node-test
    sudo apt-get install -y -qq python3 >/dev/null
    ~/.local/opt/node-test/bin/node --version
    python3 --version
  ' 2>&1 | tee "${OUT_DIR}/node-tarball.log"
  TEST_PATH="${LOGIN_PATH}"'; export PATH="$HOME/.local/opt/node-test/bin:$PATH"'
fi
as_dev "$TEST_PATH; for c in node python3 tmux git; do printf '%s: ' \$c; \$c --version 2>&1 | head -n 1 || true; done; tmux -V" >> "${OUT_DIR}/system.txt" 2>&1 || true

TEST_STATUS=()
for test in bootstrap/tests/syntax.sh bootstrap/tests/smoke.sh agents/mcp/agent-msg/tests/test.sh agents/mcp/agent-msg/tests/team.sh agents/mcp/agent-msg/tests/repo.sh; do
  log="${OUT_DIR}/$(basename "$(dirname "$(dirname "$test")")")-$(basename "$test" .sh).log"
  set +e
  as_dev "$TEST_PATH; cd ~/dotfiles && timeout 1800 ./${test}" > "$log" 2>&1
  status=$?
  set -e
  TEST_STATUS+=("${test}: exit ${status}: $(grep -v '^\s*$' "$log" | tail -n 1)")
  printf '%s\n' "${TEST_STATUS[-1]}"
done

{
  echo "# bootstrap on ${IMAGE}"
  echo
  echo '```'
  cat "${OUT_DIR}/system.txt"
  echo '```'
  echo
  echo "- dry run: exit ${DRY_STATUS}"
  echo "- ./bootstrap.sh ${BOOTSTRAP_ARGS[*]:-}: exit ${BOOTSTRAP_STATUS}"
  echo
  cat "${OUT_DIR}/tools.md"
  echo
  for line in "${TEST_STATUS[@]}"; do echo "- ${line}"; done
} > "${OUT_DIR}/results.md"
step "results in ${OUT_DIR}/results.md"
