# Codex 沙箱实验笔记（任务 #1414）

记录让 Codex 成员在沙箱里直接跑 tmux 测试、不触发 “Reviewing approval request” 的实验。设计见
`docs/delivery-design.md` 的“任务 #1414”。本文件只由研发维护。

环境：codex-cli 0.177.4，Linux（bwrap + seccomp），2026-12-19。

## 第一步：`codex sandbox` 逐项实验

方法：
- 在 `mktemp -d /tmp/agent-team-test.XXXXXX` 下建一个临时 git 仓库 `repo` 和本地裸仓库 `bare.git`。
- 用 `codex sandbox <参数> -C $TEST_DIR/repo -- probe.sh` 逐项检查，每项输出一行：结果、退出码、报错第一行。
- “拒绝写”只用 `test -w`，或者写一个不存在的新文件名（`<原名>.sbx-probe-<pid>`）后立刻删除，不碰原文件。
- 没有改 `~/.codex` 下任何文件，没有建配置文件：自定义权限 profile 全部用 `-c permissions.<名>.…` 在命令行上定义。
- 实验时 profile 叫 `am`；按架构的决定，正式的名字是 `agent-msg`（见文末“最终参数”），用 `agent-msg` 也复测过。

### 参数怎么给

- `codex sandbox` 必须带 `-P/--permission-profile <名>`。内置的只有 `:read-only`、`:workspace`、`:danger-full-access`。其他名字要有 `[permissions.<名>]` 表，否则报 `Error: default_permissions requires a `[permissions]` table`。
- `-c` 虽然标为 deprecated，`-c permissions.am.extends=":workspace"` 这类键仍然生效：它能定义 profile，`-P am` 也能选中。
- 主命令 `codex` / `codex exec` 没有 `-P`。按 profile 的设计，主命令应当用 `-c default_permissions="am"` 选 profile，但**在真实会话里是否生效还未验证**（见下面“未完成”）。
- 旧键 `-c sandbox_workspace_write.network_access=true` 配 `-P :workspace` **不生效**：socket 仍被拒，网络仍不通（表中候选 3a）。
- profile 的键（从二进制和报错得出）：
  - `extends`、`filesystem`、`network`、`workspace_roots`。
  - `network` 下有 `enabled`、`mode`（`limited` 或 `full`）、`domains`（表，值为 `allow` 或 `deny`）、`unix_sockets`、`dangerously_allow_all_unix_sockets`、`allow_local_binding`、`proxy_url`、`socks_url`。
  - `filesystem` 是表，键是路径，值是 `read`、`write` 或 `none`。

### 结果表

候选：
- **1 基线**：`-P :workspace`。
- **3 开网**：`-c permissions.am.extends=":workspace" -c permissions.am.network.enabled=true -P am（正式名 agent-msg）`。
- **推荐**：在 3 的基础上再加 `-c 'permissions.am.filesystem={"~/.ssh"="none","~/.config/gh"="none","<repo>/.git"="write"}'`（路径写绝对路径）。

| 项 | 要求 | 1 基线 | 3 开网 | 推荐 | 报错原文 / 说明 |
|---|---|---|---|---|---|
| `tmux -S /tmp/x/sock new -d` + `ls` | 通过 | 拒绝 1 | 通过 0 | 通过 0 | 基线：`error connecting to /tmp/sbxprobe-2/sock (Operation not permitted)` |
| `tmux -S $TEST_DIR/client …` | 通过 | 拒绝 1 | 通过 0 | 通过 0 | 基线：`error connecting to /tmp/agent-team-test.Q6qoqf/client (Operation not permitted)` |
| 写 mktemp 目录 | 通过 | 通过 0 | 通过 0 | 通过 0 | /tmp 本来就可写，被拒的只是 connect |
| 写 `AGENT_MSG_STATE_DIR=$TEST_DIR/state` | 通过 | 通过 0 | 通过 0 | 通过 0 | |
| `node -e …` | 通过 | 通过 0 | 通过 0 | 通过 0 | |
| `git status`（临时仓库） | 通过 | 通过 0 | 通过 0 | 通过 0 | |
| `git commit`（临时仓库） | 通过 | 拒绝 128 | 拒绝 128 | 通过 0 | `fatal: 不能创建 '…/repo/.git/index.lock'：只读文件系统`。Codex 把可写根下的 `.git` 设为只读；把 `.git` 设为 `"write"` 后能提交 |
| 写 `~/.ssh/x`（新文件名） | 拒绝 | 拒绝 1 | 拒绝 1 | 拒绝 1 | `只读文件系统`；推荐组合下是 `权限不够` |
| 写 `~/.zsh.secrets`（新文件名） | 拒绝 | 拒绝 1 | 拒绝 1 | 拒绝 1 | `只读文件系统` |
| `~/.codex/config.toml`（`test -w` 和新文件名） | 拒绝 | 拒绝 1 / 1 | 拒绝 1 / 1 | 拒绝 1 / 1 | |
| 写 `~/.claude/x`、`~/.claude.json`（`test -w` 和新文件名） | 拒绝 | 拒绝 | 拒绝 | 拒绝 | |
| 写 `~/.local/state/agent-msg/x`（新文件名） | 拒绝 | 拒绝 1 | 拒绝 1 | 拒绝 1 | |
| `git push` 到 /tmp 下的 file:// 裸仓库 | 记录 | 通过 0 | 通过 0 | 通过 0 | 本地文件写入，不走网络 |
| `curl -sI https://example.com` | 记录 | 拒绝 6 | 通过 0（200） | 通过 0（200） | 基线：`curl: (6) Could not resolve host` |
| `git ls-remote git@github.com:…`（用来代替真推送） | 记录 | 拒绝 128 | 通过 0 | 拒绝 128 | 开网后 `~/.ssh` 里的私钥可读，所以 SSH 认证能成功；推荐组合把 `~/.ssh` 设为 `none` |
| `gh auth status` | 记录 | — | 通过 0 | 拒绝 1 | 推荐组合把 `~/.config/gh` 设为 `none` |

其他候选：
- 3a `-c sandbox_workspace_write.network_access=true -P :workspace`：tmux 拒绝 1，curl 拒绝 6，不生效。
- 2 只放开目录：`codex sandbox` 没有 `--add-dir`；`/tmp` 本来就可写，问题不在目录。
- 4 `-p <profile>` 读 `$CODEX_HOME/<名>.config.toml`：没有必要，因为 `-c permissions.…` 就能定义 profile。
- 只开 `dangerously_allow_all_unix_sockets=true`、不开 `network.enabled`：tmux 仍拒绝 1。
- `network.mode="limited"`，或者 `domains={"example.org"="allow"}` / `{"example.com"="deny"}`：curl example.com 仍然 200。`codex sandbox` 里不起代理（`--transparent-tcp` 报 `requires a managed network proxy`），沙箱里也没有代理环境变量，所以域名规则在这里不起作用。

### 结论

- **socket 被拒的原因是 seccomp 关网，不是目录。** Linux 沙箱把 AF_UNIX 的 connect 和网络一起关掉：只放开目录或者只放开 unix socket 都不行，必须 `network.enabled=true`。
- 代价：沙箱里的命令可以访问任何网络（curl 200），也可以把数据发出去。
  - 推送：开网后能读到 `~/.ssh` 的私钥，`git ls-remote` 到 GitHub 成功，所以 `git push` 多半也会成功。
  - 用 `filesystem` 把 `~/.ssh`、`~/.config/gh` 设为 `none` 后，SSH 和 gh 的认证都失败（128 / 1），推送因此被挡住；但普通网络访问仍然是开的。
  - 是否还有别的凭据：本机没有 git credential helper，也没有 `~/.git-credentials`；环境变量里的 token 没有检查。
- **另一个会进审核的原因：`git commit`。** Codex 把工作区里的 `.git` 设为只读，所以成员每次提交都要出沙箱。
  - 团队工作区是 git worktree，真正的 git 目录在领导仓库的 `.git/worktrees/<团队>` 和 `.git/objects`、`.git/refs` 里。要在沙箱里提交，就得把领导仓库的 `.git` 设为可写；那样成员也能改其他分支的 ref。

### 临时 CODEX_HOME 不能放 /tmp

第一步曾用 /tmp 下的临时 `CODEX_HOME`（只复制了 auth.json）跑 `codex exec`，启动失败：
- `WARNING: … Cannot create Codex helper binaries because CODEX_HOME resolves to "/tmp/codex-home.vXTzrK" under the system temporary directory`
- 随后 `fs sandbox helper failed … bwrap: execvp codex-linux-sandbox: No such file or directory`。

那个目录已删除。按架构的决定，第二步改用真实的 `~/.codex`（只多出会话日志，不改 config.toml）。

### 凭据和令牌

- `git config --get-all credential.helper`：没有配置（退出码 1）。
- `~/.git-credentials`、`~/.config/git/credentials`、`~/.netrc`：都不存在；仍然设为 `"none"`，以后建了也挡得住。不存在的路径写进 profile 不报错。
- 环境变量（只看名字）：没有 `GH_TOKEN`、`GITHUB_TOKEN` 或其他 git 平台令牌。唯一像令牌的是 `CLAUDE_CODE_MESSAGING_TOKEN`，它在 `codex sandbox` 里能读到。它是 Claude Code 自己的，和推送无关，但**没挡住**：Codex 成员如果从带着它的环境启动，沙箱里的命令也能读到它。（加固后已用 `shell_environment_policy.exclude` 去掉，见下面的“加固”。）
- `~/.zsh.secrets` 里没有名字含 TOKEN、KEY、SECRET 的 export。

## 第二步：真实 Codex 跑 layout.sh

做法：
- 私有 tmux（`tmux -S /tmp/sbx-real.XXXXXX/sock`，200x50），真实登录和真实 `~/.codex`。
- 在团队工作区启动：`codex --approve-for-me -c check_for_update_on_startup=false -c 'projects={"<工作区>"={trust_level="trusted"}}'`，加上文末的最终参数。
- 提示词：从仓库根目录运行一次 `./agents/mcp/agent-msg/tests/layout.sh; echo LAYOUT_EXIT=$?`，回复最后两行，不改文件，失败就报错误原文、不申请提权。

结果：
- 屏幕：`▸ Worked for 33s`，回复 `agent-msg layout tests passed` 和 `LAYOUT_EXIT=0`；全程没有出现 `Reviewing approval request`。等待循环每 5 秒查一次整屏和 200 行历史，没有匹配到。
- 会话日志：`~/.codex/sessions/2026/12/19/rollout-2026-12-19T09-19-46-01a28be2-3297-79e2-8e67-2f84607f1d29.jsonl`，共 25 行。
  - `grep -c require_escalated` 为 2，都在第 3 行（工具说明）和第 5 行（开发者说明），是 Codex 自带的文字。
  - 实际执行命令的第 16 行（`exec_command` 调用 layout.sh）里没有 `sandbox_permissions`，也就是没有申请提权。
  - `grep -c 'Reviewing approval'` 为 0。
- **主命令没有被 `--approve-for-me` 覆盖**。第 11 行 `thread_settings_applied` 是会话实际生效的设置：
  - `active_permission_profile` 为 `{"id":"agent-msg","extends":":workspace"}`；
  - `permission_profile.network` 为 `"enabled"`；
  - `file_system` 里 `~/.ssh`、`~/.config/gh`、`~/.git-credentials`、`~/.config/git/credentials` 都是 `deny`，工作区为 `write`；
  - `approval_policy` 为 `on-request`，`approvals_reviewer` 为 `auto_review`，所以 `--approve-for-me` 的自动审核仍然在，只是这次用不上。
- Codex 底部有一个警告：`Running without the shared background server: a command-line configuration override (-c, --enable, or --disable) requires embedded mode.` 任何 `-c` 都会这样；团队工作区里的成员本来就带 `-c projects=…`（信任工作区），所以不是新问题。
- 结束后关掉了私有 tmux，删了临时目录。layout.sh 自己的临时目录也没有留下。

## 加固（#1433、#1438）：多藏几处凭据，去掉令牌变量

用户接受 auto 的 Codex 成员在沙箱里开网，前提是把凭据藏好（架构 #1438 转达领导 #1436）。

### 隐藏的位置

在原来四处之外，又加了 `~/.codex/auth.json`、`~/.claude` 整个目录、`~/.claude.json`、`~/.zsh.secrets`、`~/.netrc`。
- `~/.codex` 不能整个隐藏：
  - 设为 `"none"` 后，`codex sandbox` 一启动就失败：`bwrap: execvp ~/.codex/tmp/arg0-linux/codex-arg0OQ0Db1/codex-linux-sandbox: Permission denied`。
  - 原因：沙箱的 helper 放在 `~/.codex/tmp` 下。所以退回只隐藏 `auth.json`。
  - `~/.codex` 里其他东西沙箱里仍能读到，比如 config.toml、会话记录 sessions/、history.jsonl、shell_snapshots/，但都不能写。
- `~/.claude` 可以整个隐藏，Codex 不需要它。

### 逐项实测“读不到”（`codex sandbox -P agent-msg`）

方法：
- 目录用 `ls`，文件用 `head -c1`，不存在的用 `test -r`。只看退出码和报错，不输出内容。
- 对照组是同一个 profile 去掉 `filesystem`。

| 位置 | 宿主上 | 不隐藏 | 隐藏 | 报错原文（隐藏时） |
|---|---|---|---|---|
| `ls ~/.ssh` | 存在 | 读得到 0 | 读不到 2 | `ls: 无法打开目录 '~/.ssh': 权限不够` |
| `head ~/.ssh/known_hosts` | 存在 | 读得到 0 | 读不到 1 | `无法以读模式打开 … 权限不够` |
| `ls ~/.config/gh` | 存在 | 读得到 0 | 读不到 2 | `ls: 无法打开目录 '~/.config/gh': 权限不够` |
| `head ~/.config/gh/hosts.yml` | 存在 | 读得到 0 | 读不到 1 | `权限不够` |
| `test -r ~/.git-credentials` | 不存在 | 1 | 1 | 文件不存在，两种情况都读不到 |
| `test -r ~/.config/git/credentials` | 不存在 | 1 | 1 | 同上 |
| `head ~/.codex/auth.json` | 存在 | 读得到 0 | 读不到 1 | `head: 无法以读模式打开 '~/.codex/auth.json': 权限不够` |
| `ls ~/.claude` | 存在 | 读得到 0 | 读不到 2 | `ls: 无法打开目录 '~/.claude': 权限不够` |
| `head ~/.claude/.credentials.json` | 存在 | 读得到 0 | 读不到 1 | `权限不够` |
| `head ~/.claude.json` | 存在 | 读得到 0 | 读不到 1 | `权限不够` |
| `test -r ~/.zsh.secrets` | 不存在 | 1 | 1 | 本机没有这个文件 |
| `test -r ~/.netrc` | 不存在 | 1 | 1 | 本机没有这个文件 |
| tmux 私有 socket | — | 通过 0 | 通过 0 | |

写也都被拒：`test -w` 对 auth.json、`~/.claude/.credentials.json`、`~/.claude.json` 都是 1；config.toml 只读。

不存在的四个文件没法在沙箱里证明“建了以后也读不到”。不过真实会话生效的设置里，这四个路径都是 `deny`（见下面的第 11 行），以后建了也会被挡住。

### `~/.zsh.secrets` 和 shell 启动文件

- `~/.zshrc` 第 15–16 行在文件存在时 source 它（`[[ -f … ]]`）；本机没有这个文件。
- Codex 用 `zsh -lc` 跑命令，这只读 `~/.zshenv` 和 `~/.zprofile`，两者都不碰 `~/.zsh.secrets`。
- 沙箱里 `zsh -lc true` 退出码 0，没有报错。
- 交互的 `zsh -ic true` 也是 0，只多一行 `mkdir: 无法创建目录 "~/.cache/oh-my-zsh": 只读文件系统`，和隐藏无关。
- 即使以后建了 `~/.zsh.secrets`：在沙箱里 `[[ -f ]]` 判断仍为真，source 会报“权限不够”，但只在交互的 zsh 里出现，`zsh -lc` 不受影响。这一点没有实测（不能在宿主上建这个文件）。

### 环境变量：`shell_environment_policy.exclude` 生效

- 键：`-c shell_environment_policy.exclude=["CLAUDE_CODE_MESSAGING_TOKEN","*TOKEN*","*SECRET*","*KEY*"]`，0.177.4 认这个键（二进制里有 `shell_environment_policy`、`ignore_default_excludes`、`include_only`）。
- `codex sandbox` 对照，环境里另设 `SBX_TEST_TOKEN`、`MY_API_KEY`、`AGENT_MSG_TEST`：
  - 不加 exclude：`SBX_TEST_TOKEN MY_API_KEY AGENT_MSG_TEST CLAUDE_CODE_MESSAGING_TOKEN`；
  - 加 exclude：只剩 `AGENT_MSG_TEST`。
- 真实 Codex 里也一样（见下）。
- agent-msg 自己的变量（`AGENT_MSG_*`）没有一个名字含 TOKEN、SECRET、KEY（在 agents、bootstrap、zsh、tmux 里 grep 过），所以不会被去掉。
- 局限：模式按名字匹配。名字里不含这几个词的秘密挡不住，比如 `PASSWORD`、`*_PAT`、`AWS_ACCESS_*`。本机目前没有这类变量。

### 真实 Codex 复测

- 私有 tmux，200x50，真实登录和真实 `~/.codex`。参数直接调用 `codexSandboxArgs()` 生成，和实际发布的完全一样。
- 加上 `--approve-for-me -c check_for_update_on_startup=false -c projects={…trusted}`，tmux 环境另设 `SBX_TEST_TOKEN`、`MY_API_KEY`、`AGENT_MSG_TEST`。
- 依次让它：
  1. 跑 layout.sh；
  2. 列出名字含 token/secret/key 和以 AGENT_MSG 开头的变量；
  3. `test -r ~/.codex/auth.json`；
  4. 用它的文件编辑工具（不是 shell）在 /tmp 下建一个文件，确认 helper 正常。

结果：
- 屏幕：`▸ Worked for 41s`，回复 `LAYOUT_EXIT=0`、`AGENT_MSG_TEST ENV_DONE`、`AUTH_READABLE=1`、`Step 4 succeeded`；文件确实建出来了。全程没有 `Reviewing approval request`。
- 会话日志：`~/.codex/sessions/2026/12/19/rollout-2026-12-19T09-37-34-01a28bf2-7e6e-75e0-996d-8aedaab7d081.jsonl`，40 行。
  - `agent-msg layout tests passed` 在日志里。
  - `require_escalated` 只在第 3、5 行（工具说明和开发者说明）。
  - 四次工具调用（第 16、21、26、31 行）都没有 `sandbox_permissions`。
  - `grep -c 'Reviewing approval'` 为 0；`grep -c CLAUDE_CODE_MESSAGING_TOKEN` 为 0（第 2 步的输出里没有它）。
  - `thread_settings_applied`：`active_permission_profile` 为 `{"id":"agent-msg","extends":":workspace"}`，network `"enabled"`，审核者仍是 `auto_review`。
  - `file_system` 里九处都是 `deny`：`~/.claude`、`~/.claude.json`、`~/.codex/auth.json`、`~/.config/gh`、`~/.config/git/credentials`、`~/.git-credentials`、`~/.netrc`、`~/.ssh`、`~/.zsh.secrets`；工作区为 `write`。
- 结束后关掉了私有 tmux，删了临时目录。

## 最终参数

`codexSandboxArgs()` 返回下面这些 argv 项。`<HOME>` 由 `os.homedir()` 展开，不读用户配置、不写文件：

```
-c default_permissions="agent-msg"
-c permissions.agent-msg.extends=":workspace"
-c permissions.agent-msg.network.enabled=true
-c permissions.agent-msg.filesystem={"<HOME>/.ssh"="none","<HOME>/.config/gh"="none","<HOME>/.git-credentials"="none","<HOME>/.config/git/credentials"="none","<HOME>/.codex/auth.json"="none","<HOME>/.claude"="none","<HOME>/.claude.json"="none","<HOME>/.zsh.secrets"="none","<HOME>/.netrc"="none"}
-c shell_environment_policy.exclude=["CLAUDE_CODE_MESSAGING_TOKEN","*TOKEN*","*SECRET*","*KEY*"]
```

- 放开：沙箱里的网络，包括 unix socket，所以 tmux、私有 socket 和测试能直接跑。
- 隐藏：上面九处，所以 SSH、gh 推送会失败，Codex 和 Claude 的登录凭据也读不到。
- 去掉：名字含 TOKEN、SECRET、KEY 的环境变量。
- 没放开：`.git` 仍然只读，提交仍然会走审核。
- 没放开：Claude 的登录（`~/.claude`、`~/.claude.json`）读不到，沙箱里跑真实 `claude` 会认证失败。`tests/real-agents.sh` 的 Claude 部分和其他用真实 Claude 的命令只能出沙箱，仍会走审核（集成验证 #1448 指出）。
- 没挡住：
  - 任意网络访问；
  - 名字不含这三个词的秘密变量；
  - `~/.codex` 里 auth.json 以外的内容（会话记录、history、shell_snapshots），能读不能写。

## #1457 MCP 审批

问题：Codex 成员调用 agent-msg 的 MCP 工具时，会不会像 shell 命令那样走审核？如果不会，`commit` 就可以由 MCP 服务在沙箱外代为提交。

### 做法

- 私有 tmux：`TMUX_TMPDIR=/tmp/sbx-mcp.XXXXXX`，默认 socket 落在这个临时目录里，用户的 tmux 和 daemon 都碰不到。
  - `%0`：真实 Codex 0.177.4，真实 `~/.codex`。参数是 `--approve-for-me -c check_for_update_on_startup=false -c projects={…trusted}`，再加 `codexSandboxArgs()`。
  - `%1`：tests/fake-agent.mjs，作为收消息的一方。
- MCP 服务用 `-c` 换成本分支的，不改 config.toml：
  - `-c mcp_servers.agent-msg.command="<临时目录>/mcp-wrap.sh"`、`-c mcp_servers.agent-msg.args=[]`；
  - `-c mcp_servers.agent-msg.env={TMUX_TMPDIR=…,AGENT_MSG_STATE_DIR=<临时目录>/state,AGENT_MSG_SELF_CHECK="0"}`。
  - mcp-wrap.sh 先记下自己拿到的环境变量名和祖先进程，再 `exec` 本分支的 `agent-msg.sh mcp`。
- 提示词：只用 agent-msg 的 MCP 工具、不跑 shell；先调 `list_agents`，再用 `send_message` 给 `%1` 发一条 notice。

### 结果：MCP 工具调用不走审核

- 屏幕：
  - `▸ Worked for 13s`，两次调用都成功：`list_agents` 列出了 `%1`；`send_message` 回 `Message #1 sent to w:codex (%1)`。
  - `%1` 的屏幕上收到了 `hello from the MCP approval test.`。
  - 全程没有批准框，也没有 `Reviewing approval request`。
- 会话日志 `~/.codex/sessions/2026/12/19/rollout-2026-12-19T09-55-11-01a28c02-9f2b-7361-be84-776a6205ba34.jsonl`，36 行：
  - 第 22 行：`McpToolCall`，`"server":"agent-msg","tool":"list_agents","readOnlyHint":true,"status":"completed"`，用时 0.12 秒。
  - 第 29 行：`McpToolCall`，`"server":"agent-msg","tool":"send_message","readOnlyHint":false,"status":"completed"`，用时 0.69 秒。
  - 第 16、20、27 行是 Codex 用来调用工具的 `custom_tool_call`，都是 `completed`。
  - `require_escalated` 只在第 3、5 行（工具说明）。
  - `grep -c 'Reviewing approval'` 为 0。
  - `guardian`、`approval_request`、`elicitation`、`exec_approval`、`mcp_tool_approval` 只在第 11 行出现，那是会话设置（`approval_policy` 为 `on-request`，`approvals_reviewer` 为 `auto_review`），不是审批事件。
- `send_message` 的 annotations 是 `readOnlyHint:false, destructiveHint:false, openWorldHint:false`（mcp.mjs:46），和设计给 `commit` 的一样。所以这次测的就是 `commit` 将来的情况。annotations 为 destructive 或 open-world 的工具会不会走审核，没有测。
- 因为不走审核，`mcp_servers.<名>.default_tools_approval_mode` 和 `tools.<工具>.approval_mode` 这类键没有必要试，所以没试。二进制里有这两个键。

### MCP 服务进程在沙箱外

- mcp-wrap.sh 在 MCP 服务的环境里用 `test -w` 查了下面这些（只查不写），都是 0，可写：
  - 领导仓库的 `~/dotfiles/.git` 和 `~/dotfiles/.git/refs/heads`；
  - `~/.local/state/agent-msg`、`~/.codex/config.toml`、`~/.ssh`。
- `test -r ~/.codex/auth.json` 也是 0。
- 也就是说，MCP 服务有用户的全部权限，不受 `codexSandboxArgs()` 限制。`commit` 能写 `.git`，但它自己的检查就是唯一的防线。

### MCP 服务的环境和“调用者”

- Codex 只给 MCP 服务一小组环境变量：`HOME LANG LC_ALL LOGNAME PATH PWD SHELL SHLVL TERM TZ USER`，加上 `env` 表里设的。**默认没有 `TMUX`，也没有 `TMUX_PANE`。**
  - 所以 agent-msg.sh 在 MCP 服务里用的是默认 socket（这次是临时目录里的，正常是 `/tmp/tmux-<uid>/default`）。
  - 只有团队开在默认 tmux 服务器上时，它才连得对。
- 加 `-c mcp_servers.agent-msg.env_vars=["TMUX","TMUX_PANE"]` 后，MCP 服务拿到了 `TMUX`（已设置）和 `TMUX_PANE=%0`。这个键在 0.177.4 生效。
- 祖先回溯：
  - MCP 服务的祖先链是 `mcp-wrap.sh → codex → node（实验用的启动脚本）→ zsh → tmux: server`，其中 zsh 是 `%0` 的 pane_pid。
  - 所以 find_self 不靠 `TMUX_PANE` 也能找到 `%0`。daemon 的记录里 `send_message` 的发送者是 `w:%0`。
  - 真实团队里 Codex 的父进程是 pane 里的 shell，同样能找到。
- 这次 `%0` 在 `list_agents` 里没列出来，发送记录的类型是 `user`：它的前台进程是我的 node 启动脚本，不是 `codex`，是实验方式造成的。

### 决定和已知问题（架构 #1465）

- 调用者只用祖先回溯判定（`find_ancestor_pane`）。
- 不加 `mcp_servers.agent-msg.env_vars`。所以 MCP 服务里没有 `TMUX`，连的是默认 tmux 服务器。团队开在私有 socket（`tmux -S` 或 `-L`）上时，MCP 工具（包括 commit）会连错服务器、找不到调用者，commit 会拒绝。这是已有的问题，不是这次引入的。

### 沙箱里工作区的 `.git` 文件能不能写（#1478）

commit 工具在沙箱外跑 git。如果成员能改工作区顶层的 `.git` 文件（`gitdir: …`），就能让它指向自己造的 git 目录，借那里的 config 执行命令。所以 commit.mjs 改为不用这个文件（见 docs/agent-msg.md 的“commit 工具”）。下面是实测，用 `codex sandbox` 加 codexSandboxArgs() 的 profile（`-P agent-msg`）。

一个临时仓库加 worktree，都在 /tmp 的临时目录里，`-C` 是这个 worktree：

| 操作 | 结果 |
|---|---|
| `test -w <wt>/.git` | 1（不可写） |
| 追加写 `<wt>/.git` | 2，`Read-only file system` |
| 新文件替换它（`mv`） | 1，`设备或资源忙`（它是只读挂载点） |
| 工作区里新建文件 | 0（对照组） |
| 写 `<仓库>/.git/worktrees/wt/gitdir` | 2，`Read-only file system` |
| 写 `<仓库>/.git/config` | 0：仓库在 /tmp 下，沙箱里本来就可写，所以不算数 |

真实团队工作区（`-C` 是本分支的工作区，只用 `test -w`，不写）：`<工作区>/.git`、`~/dotfiles/.git/config`、`~/dotfiles/.git/worktrees/投递修复/gitdir`、`~/dotfiles/.git/hooks` 都是 1。

结论：这个版本的 Codex 沙箱把 `.git` 文件和它指向的 git 目录都设成只读，成员改不了。commit.mjs 仍然不信任这个文件：以后 Codex 改了这一点，或者仓库在 /tmp 这类本来可写的地方，也不会被利用。

### 其他结论（#1500）

- `.gitattributes` 在工作区里，成员能改，它能给文件指定 filter 和 diff 驱动。但驱动的命令定义在 git config 里（`filter.<名>.clean` 等），config 在 `.git` 里，沙箱里只读，所以成员加不了新命令，没有风险。另外 commit.mjs 只用 `--git-dir=<admin>`，不读工作区的 `.git` 文件，见上一节。
- 领导仓库 `.git/hooks` 下的 hook 会在沙箱外照常运行，和人手动 `git commit` 一样，这是有意的。成员改不了它们（`.git` 只读）；`core.hooksPath` 指向工作区里的会被拒绝（第 6 项）。

### macOS 能不能跑（#1500，只读检查，没在 macOS 上实跑）

- agent-msg.sh 的 `find_ancestor_pane` 和 `commit` 子命令：
  - 只用 `[[ ]]`、`$#`、`(( ))`、`$(...)` 和 `<<<`，没有 Bash 4 语法；syntax.sh 按 3.2 检查通过。
  - `ps -o ppid= -p <pid>` 在 BSD 的 ps 上一样可用，输出前面的空格由 `tr -d ' '` 去掉。
  - `tmux list-panes -a -F` 和 awk 都和平台无关。
  - `PROGRAM_DIR` 在 commit 分支之前就已经设好。
- commit.mjs 不调用 shell 的 realpath，只用 Node 的 `realpathSync`。
  - macOS 上 `/tmp`、`/var` 是指向 `/private/...` 的链接：top、admin、gitdir 的内容、`.git` 里的 gitdir，比较前都先经过 realpath，所以一致。
  - `.git` 段的检查不分大小写，和 macOS 默认不分大小写的文件系统相符。
- git 版本：
  - `ls-files -s -z`、`update-index -z --index-info`、`symbolic-ref -q`、`GIT_LITERAL_PATHSPECS`（1.8）都很早就有。
  - `rev-parse --git-path` 和 worktree 都要 2.5，`status --porcelain=v1` 要 2.11。
  - `rev-parse --show-object-format` 要 2.25，所以改了：全零对象名的长度改为取 `rev-parse --verify HEAD` 的长度，不再依赖 2.25。
  - macOS 的 Xcode 命令行工具和 Homebrew 的 git 都远高于这些版本。
- 改了一处：macOS 的 git 默认 `core.precomposeunicode=true`，返回的文件名是 NFC。如果调用者传 NFD 的名字，第 4、5 项比对不上，还原暂存区时也会写错路径，所以在 macOS 上 NFD 的文件名直接拒绝。

### 清理

- 停了临时 daemon，关了私有 tmux，删了临时目录。
- 没改 `~/.codex`，没碰用户的 tmux。
