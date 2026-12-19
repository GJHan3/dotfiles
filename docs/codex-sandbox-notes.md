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
- 环境变量（只看名字）：没有 `GH_TOKEN`、`GITHUB_TOKEN` 或其他 git 平台令牌。唯一像令牌的是 `CLAUDE_CODE_MESSAGING_TOKEN`，它在 `codex sandbox` 里能读到。它是 Claude Code 自己的，和推送无关，但**没挡住**：Codex 成员如果从带着它的环境启动，沙箱里的命令也能读到它。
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

## 最终参数

`codexSandboxArgs()` 返回下面这些 argv 项。`<HOME>` 由 `os.homedir()` 展开，不读用户配置、不写文件：

```
-c default_permissions="agent-msg"
-c permissions.agent-msg.extends=":workspace"
-c permissions.agent-msg.network.enabled=true
-c permissions.agent-msg.filesystem={"<HOME>/.ssh"="none","<HOME>/.config/gh"="none","<HOME>/.git-credentials"="none","<HOME>/.config/git/credentials"="none"}
```

- 放开：沙箱里的网络，包括 unix socket，所以 tmux、私有 socket 和测试能直接跑。
- 隐藏：上面四处凭据，所以 SSH 和 gh 推送会失败。
- 没放开：`.git` 仍然只读，提交仍然会走审核。
- 没挡住：任意网络访问，以及环境变量里的 `CLAUDE_CODE_MESSAGING_TOKEN`（如果有）。
