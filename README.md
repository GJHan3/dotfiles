# dotfiles

This repository stores personal shell and editor configuration for this machine.

## Layout

- `zsh/`: zsh and Powerlevel10k config
- `config/zsh/`: shared PATH setup and helper functions, one file per topic under `functions/`
- `tmux/.tmux.conf`: tmux settings
- `config/git/ignore`: global git ignores
- `config/nvim/`: Neovim config
- `config/wezterm/wezterm.lua`: WezTerm config
- `config/yazi/`: Yazi file manager config
- `bin/clipimg`: clipboard image saver for macOS, Wayland, and X11
- `bootstrap.sh`: stable entry point for installing and updating managed tools
- `bootstrap/tools.tsv`: declarative software manifest shared by both platforms
- `bootstrap/dependencies.tsv`: dependency expansion used by targeted installs
- `bootstrap/lib/`: argument parsing, selection, status output, and manifest helpers
- `bootstrap/platforms/`: Homebrew and Ubuntu/Debian package-manager adapters
- `bootstrap/installers/` and `bootstrap/custom/`: npm installer and special hooks
- `bootstrap/tests/syntax.sh`: syntax of every shell and JavaScript file, plus ShellCheck if installed
- `bootstrap/tests/smoke.sh`: side-effect-free architecture and platform-plan tests
- `bootstrap/links.sh`: links managed files into `$HOME` and `~/.config`
- `agents/`: MCP servers and skills for Claude, Codex, and agy; see [agents/README.md](agents/README.md)

## Usage

`bootstrap.sh` is the only entry point:

```sh
~/dotfiles/bootstrap.sh            # new machine: install tools, link dotfiles, set up agents
~/dotfiles/bootstrap.sh --link     # only link the dotfiles, after adding or moving files
~/dotfiles/bootstrap.sh --update   # only install missing tools and update the rest
```

Linking never deletes existing files: anything real at a managed path is moved
to `~/.local/state/dotfiles-backup/<timestamp>/` before the link is created.

By default, `bootstrap.sh` installs missing tools and skips the ones already
installed without checking for newer versions. To update managed tools, run:

```sh
~/dotfiles/bootstrap.sh --update
```

Update mode also installs missing tools, and does not download healthy tools again
when they are already at the latest version. It leaves dotfile links, Git identity,
and the default shell alone; run `./bootstrap.sh --link` separately to relink.
On macOS, it upgrades outdated managed Homebrew formulae instead of asking
Homebrew to reinstall formulae that are already current. Node.js is also upgraded
when its unversioned Homebrew formula is outdated, because npm-based tools depend
on a supported runtime. npm CLIs are installed from the official registry first,
verified from `~/.npm-global/bin`, and then exposed ahead of older global installs.
For npm 12+, lifecycle scripts are permitted only for the exact manifest package
being installed; bootstrap does not enable arbitrary global install scripts.

Homebrew and apt packages are installed as one batch, falling back to one-by-one
installs only when the batch fails. npm CLIs, GitHub releases, and SSHFS compare the
installed version with the latest one first; fonts and Lark skills compare Git hashes. Each run ends with a `Time spent`
summary per phase, which shows where a slow install is waiting. If downloads are
slow, run `proxy_on` in the same shell before bootstrap.

The bootstrap entry point also supports inspecting and narrowing the manifest:

```sh
./bootstrap.sh --list
./bootstrap.sh --dry-run
./bootstrap.sh --only node,npm,codex
./bootstrap.sh --update --skip sshfs
./bootstrap.sh --with tailscale
BOOTSTRAP_OS_OVERRIDE=ubuntu ./bootstrap.sh --dry-run
```

`--only` accepts manifest names, automatically includes Node.js and npm for an
npm CLI, and implies `--update`. `--skip` always wins over an implicit
dependency. Optional tools, listed in `bootstrap/optional.tsv` and shown with
`DEFAULT no` by `--list`, are left out of the default installation and of `--update`;
currently that is only Tailscale. Install one with `--only tailscale`, or add it to
the default set with `--with tailscale` (which does not imply `--update` and cannot be
combined with `--link`). A dry run ends with the optional tools it leaves out. An
optional tool that is already installed is neither removed nor changed. `BOOTSTRAP_OS_OVERRIDE` is accepted only in dry-run mode, so the
other platform's plan can be checked without changing the host system.

Downloads, Git updates, and `brew update` are attempted up to three times, so short network
interruptions do not fail a step.

Independent tool failures are collected instead of stopping later installers.
A failed step after the initial checks, such as a dotfile link that cannot be created
or a Git identity that cannot be saved because git does not work yet, is reported with
the command to fix it by hand, and bootstrap goes on with the other steps; this also
holds for `--link`. The final summary returns a non-zero status and lists failed tool names; `[DONE]`
is printed only when every selected installer completed successfully.

Without zsh, the default shell is left unchanged and bootstrap prints how to install
zsh (`brew install zsh`, `sudo apt-get install zsh`, or `./bootstrap.sh --only zsh`);
`--link` prints the same, because the zsh configuration does nothing until zsh is
installed. Only zsh startup files are linked, never `.bashrc`, `.bash_profile`, or
`.profile`, so logging in with bash keeps working. If git is not usable yet (on a new
Mac, before the command line tools are installed), bootstrap does not ask for the Git
name and email and shows the `git config --global` commands to run later.

Everything that needs you comes first: the Git name and email if they are not set, and the
`sudo` password if a selected operation needs administrator access. After that the installation
runs unattended. Confirmations are answered with yes, changed apt configuration files are kept,
and the default shell becomes `zsh`. The password is asked once; bootstrap refreshes the
session while it runs and invalidates it on exit, and does not store or pipe the password. With
`--update` on macOS it is asked only when a new version needs it, which can be later. macOS can
still show separate, unavoidable System Settings confirmations for macFUSE and Tailscale
extensions.
On macOS, the installed Tailscale version is read from the app plist with
`plutil`, with the system package receipt as a fallback. An already-current app
is not reinstalled, including during `--update`, and a pkg install is accepted
only after its installed version matches the resolved stable release.

`bootstrap.sh` can:

- install `git`, `zsh`, `tmux`, `neovim`, `ripgrep`, `fd`, `fzf`, `lazygit`,
  `stylua`, `yazi`, `sshfs`, `node`, `codex`, `claude`,
  `agy`,
  `lark-cli`, and `whiteboard-cli`, and optionally `tailscale` (`--with tailscale`)
- install `oh-my-zsh` and `powerlevel10k`
- install Meslo Nerd Font
- relink dotfiles into place
- configure the global Git identity if you enter one
- switch the default shell to `zsh`

Standard Homebrew, apt, and npm software is declared in `bootstrap/tools.tsv`,
with targeted-install dependencies in `bootstrap/dependencies.tsv` and the tools
that are not installed by default in `bootstrap/optional.tsv`.
Adding a regular package usually requires one manifest row per supported
platform; installers that need release-API discovery, repository setup, casks,
or source builds live as small hooks under `bootstrap/custom/`.

After changing the installation architecture, run:

```sh
./bootstrap/tests/syntax.sh
./bootstrap/tests/smoke.sh
```

Each tool has one install source, listed by `./bootstrap.sh --list`. Do not install the
same tool again with another package manager: the copies update separately and PATH order
decides which one runs. Bootstrap ends with a `[WARN]` for every extra copy it finds, but
does not remove it.

GitHub Actions (`.github/workflows/ci.yml`) runs the same checks on Ubuntu and macOS
for every push and weekly, and performs a real install of selected tools on Ubuntu.
Because GitHub no longer offers Ubuntu 20.04 runners, a separate job runs the checks and
the install plan in an `ubuntu:20.04` container.
Release lookups use `GITHUB_TOKEN` when it is set, to avoid anonymous API limits.

For Yazi's `sshfs.yazi` workflow, `bootstrap.sh` also installs the platform SSHFS
dependency:

- macOS: upgrades `macFUSE`, installs the newest official `SSHFS.pkg` when one is
  published, and otherwise builds the newest SSHFS release from source; the
  source build is installed under `~/.local` and removed once the official package
  is installed; the installed version is read from `sshfs -V`
- Ubuntu/Debian: installs the `sshfs` package; standalone Neovim, LazyGit, Yazi,
  and StyLua release binaries are checked with `--version` before activation
  under `~/.local` to avoid unnecessary writes to `/opt` and `/usr/local`

After bootstrap, follow the highlighted terminal prompts from `bootstrap.sh`.
Actionable follow-up items are printed with status prefixes such as `[NEXT]`,
`[WARN]`, `[INFO]`, and `[DONE]`, and the command text itself is shown with ANSI
emphasis in interactive terminals. If CLI tools such as `codex`,
`lark-cli`, or `claude` are still missing after bootstrap, the
script now prints a `[WARN]` block so the missing command is obvious.

Typical follow-up commands are `codex` or `codex login` for Codex CLI
authentication, `lark-cli config init --new` and optional `lark-cli auth login`
for Lark CLI setup, `whiteboard-cli --help` to verify the whiteboard renderer,
`claude` for Claude Code,
`sudo tailscale up` on Linux or `open -a Tailscale` on macOS to join the tailnet, `tailscale status` to
list devices, and `proxy_on` if you want to enable the local proxy manually.
Proxy is off by default. If the running tmux server is older or newer than the installed
tmux, a `[NEXT]` block asks you to restart it; bootstrap never does, because that closes all sessions. Bootstrap also installs the Feishu/Lark CLI skill with
`npx skills add larksuite/cli -g -y`.

After changing files under `config/nvim`, verify the config before committing:

```sh
stylua --check config/nvim
nvim --headless -i NONE '+qa'
```

Private secrets should live in `~/.zsh.secrets` and should not be committed.

## Tailscale usage

Tailscale is not installed by default. Install it on the machines that need it with
`./bootstrap.sh --only tailscale` (or `--with tailscale` during a full run), then
authenticate the machine before expecting other tailnet devices to see it.

On Ubuntu/Debian, start Tailscale and sign in from the browser prompt:

```sh
sudo tailscale up
```

On macOS, open the app, sign in, and approve the VPN/network extension if macOS
asks for permission:

```sh
open -a Tailscale
```

Useful daily commands after login:

```sh
tailscale status
tailscale ip -4
sudo tailscale down
```

Use `tailscale status` to find machines in the tailnet. The first column is the
Tailscale IP, the second column is the MagicDNS machine name, and the OS column
helps identify Linux/macOS targets:

```text
100.98.107.124  yellow-pc  user@  linux  idle
```

From another device in the same tailnet, connect with the target machine's
system username and either its Tailscale IP or MagicDNS name:

```sh
ssh hanguangjiang@100.98.107.124
ssh hanguangjiang@yellow-pc
```

If ping works but SSH appears to hang, first check whether port 22 is reachable:

```sh
nc -vz 100.98.107.124 22
```

If the port is reachable, inspect the SSH handshake:

```sh
ssh -vvv hanguangjiang@100.98.107.124
```

If the port is refused or times out, fix the target Linux machine's SSH service:

```sh
sudo systemctl status ssh
sudo systemctl enable --now ssh
sudo ss -lntp | grep ':22'
```

Only configure subnet routes when you need access to the whole LAN behind this
machine, not just this machine itself.

## Cross-platform notes

- `~/.config/zsh/path.zsh` is the shared PATH policy for both login and
  interactive `zsh`. It auto-detects Homebrew/Linuxbrew and adds common
  user-level tool bins such as `~/.local/bin`, npm global bin, `pnpm`, `cargo`,
  `go`, and `bun`.
- macOS and Ubuntu install the same tools; only platform helpers differ, and the smoke
  test fails when a tool is declared for just one platform. Each CI run, including the
  weekly one, lists the versions both platforms get and warns about large differences. Ubuntu takes `tmux` (from
  the official `tmux/tmux-builds`), `fzf`, `neovim`, `lazygit`, `yazi`, and `stylua`
  from GitHub releases, because apt versions are much older. After the new `tmux` or
  `fzf` works, bootstrap removes the old apt copy unless another package needs it.
- `ffmpeg` and `poppler` provide Yazi's video and PDF previews.
- `agy` is the Google Antigravity CLI. On macOS it is installed from the
  `antigravity-cli` Homebrew cask, which turns off its self-update. On Linux the
  official binary is downloaded, checked against its published SHA-512, and placed in
  `~/.local/bin`. Run `./bootstrap.sh --update --only agy` to upgrade it.
- Claude Code uses the [official native installer](https://code.claude.com/docs/en/setup)
  on macOS and Linux, with its managed launcher at `~/.local/bin/claude`.
  Run `./bootstrap.sh --only claude` to install or migrate from npm; run
  `./bootstrap.sh --update --only claude` to refresh the latest native release.
  Bootstrap removes an existing npm global Claude package only after the native
  binary passes its version check. Native installs support automatic updates
  and do not require Node.js or npm.
- Lark CLI uses `npx @larksuite/cli@latest install` with non-interactive stdin,
  then verifies the global command. Its selected skills are also checked by the
  bootstrap skills installer; application configuration and login remain manual.
- Machine-specific overrides can go in `~/.config/zsh/local/*.zsh`.
- Private environment variables can go in `~/.zsh.secrets`.
- `bootstrap.sh` supports macOS and Ubuntu/Debian; on Ubuntu, 20.04 and newer.
  Tools whose usual build needs a newer system are listed with the minimum glibc in
  `bootstrap/requirements.tsv`; on an older system bootstrap installs them another
  way, or skips them with a `[WARN]`, and the dry-run plan says which. Check another
  glibc with `BOOTSTRAP_GLIBC_VERSION_OVERRIDE=2.31 ./bootstrap.sh --dry-run`.
- Known limits on Ubuntu 20.04 (glibc 2.31):
  - Neovim comes from the Neovim project's builds for older systems
    (`neovim/neovim-releases`, glibc 2.17), because its usual Linux build needs glibc 2.34.
  - Node.js comes from the official nodejs.org binary under `~/.local/opt` instead of
    NodeSource, whose packages need glibc 2.34 from Node.js 27 on; where that binary does
    not run either, from the glibc 2.17 build of unofficial-builds.nodejs.org (x64 only).
  - Packages from apt are the old 20.04 versions, for example ripgrep 11, fd 7, git 2.25,
    ImageMagick 6, FFmpeg 4, and Python 3.8. Bootstrap does not replace them.
- For private network access, `bootstrap.sh --only tailscale` installs Tailscale from the
  official stable package source: the standalone macOS package on macOS, and the
  official Tailscale apt repository on Ubuntu/Debian. It does not authenticate
  automatically; run `sudo tailscale up` on Linux, or open the Tailscale app on
  macOS, then sign in.
- On Ubuntu/Debian, `bootstrap.sh` resolves the newest current Node.js major from
  the official Node.js release index, configures that NodeSource channel, and
  installs `nodejs` from it. The package already provides `npm`; do not run
  `apt install npm` separately. Prereleases in the index, such as 27.0.0-alpha, do
  not count. If NodeSource setup fails, bootstrap warns, removes the NodeSource apt
  source, and installs the official Node.js binary under `~/.local/opt` instead; the
  distro `nodejs` package is far too old to be a fallback.
- `bootstrap.sh` preserves the user npm registry setting. Managed npm CLI updates
  use `https://registry.npmjs.org` first so `@latest` resolves authoritatively,
  then fall back to the mirror if the official registry is unavailable or a
  package health check fails.
  Bootstrap updates npm itself with `npm@latest` before installing npm-based CLI
  tools. Global npm packages are installed under `~/.npm-global` to avoid
  sudo-owned `/usr/local` installs and missing optional native dependency
  problems.
- On macOS, `bootstrap.sh` installs `macFUSE`; the first use may still require
  approval in `System Settings -> Privacy & Security`.
- On macOS, if you want remote X11 forwarding such as `ssh -Y`, `sshx11`, or
  clipboard/image workflows that depend on an X server, install and launch
  `XQuartz` first. See [docs/x11-xquartz-codex.md](docs/x11-xquartz-codex.md)
  for the full setup and troubleshooting flow.
- `bootstrap.sh` also bridges `~/.codex-home/.Xauthority` to
  `~/.Xauthority`, and `zsh/.zshrc` auto-exports `XAUTHORITY` from the real user
  home when `DISPLAY` is present. This avoids common X11 auth failures for CLIs
  that run with an isolated `HOME`.

## Tool notes

- [docs/machine-specific.md](docs/machine-specific.md): machine-specific
  zsh configuration (local aliases, paths, per-machine overrides)
- [config/nvim/README.md](config/nvim/README.md): Neovim config layout and
  maintenance rules
- [docs/yazi.md](docs/yazi.md): `yazi` launcher and
  common file-manager shortcuts
- [docs/shortcuts.md](docs/shortcuts.md): shortcut
  cheat sheet for Yazi, Neovim, and Tmux
- [docs/agent-msg.md](docs/agent-msg.md): let the agents in tmux ask each other
  questions, also on other machines
- `scripts/check-osc52.sh`: emit a one-time OSC 52 clipboard token for quick
  terminal/tmux verification

## Managed links

- `~/.zshrc`
- `~/.zprofile`
- `~/.p10k.zsh`
- `~/.wezterm.lua`
- `~/.config/zsh/path.zsh`
- `~/bin/clipimg`
- `~/.tmux.conf`
- `~/.config/tmux`
- `~/.config/git`
- `~/.config/nvim`
- `~/.config/yazi`
- `~/.local/bin/<name>` for each own MCP server in `agents/mcp/`
- `~/.agents/skills/<name>` and `~/.claude/skills/<name>` for each own skill in `agents/skills/`
