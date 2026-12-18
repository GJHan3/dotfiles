# AI agent 的 MCP 和 skill

Claude、Codex、agy 共用的内容。新增后运行对应命令，再重启 agent。

| 内容 | 位置 | 生效方式 |
|---|---|---|
| 自己写的 skill | `skills/<名称>/SKILL.md` | `./bootstrap.sh --link` 逐个链接到 `~/.agents/skills`（Codex、agy）和 `~/.claude/skills` |
| 自己写的 MCP | `mcp/<名称>/<名称>.sh`，并在 `mcp.tsv` 加一行 | `./bootstrap.sh --only agent-mcp` 链接为命令 `~/.local/bin/<名称>` 并接入 |
| 别人的 skill | 只在 `skills.tsv` 加一行 | `./bootstrap.sh --only agent-skills` 用 `npx skills` 安装，`--update` 时一起更新 |
| 别人的 MCP | 只在 `mcp.tsv` 加一行 | `./bootstrap.sh --only agent-mcp` |

首次运行 `./bootstrap.sh` 会完成以上全部步骤。

## 安装步骤

用户要求安装 skill 或 MCP 时，按这里操作，不要直接运行 `npx skills add` 或 `<agent> mcp add`：手动装的内容不在清单里，安装器不会管理，换电脑也会丢。

### 别人的 skill

1. 确认来源 `作者/仓库`，用 `npx skills add 作者/仓库 --list` 查看包含哪些 skill（只列出，不安装）。
2. 把仓库下载到临时目录，读完 `SKILL.md` 和附带的脚本，告诉用户它会做什么、有没有可疑之处。有可疑内容就停下来，等用户决定。
3. 检查 `~/.agents/skills` 和 `~/.claude/skills` 有没有同名 skill；有就先问用户，不要覆盖。
4. 在 `skills.tsv` 加一行 `作者/仓库|*`，或 `作者/仓库|名称1,名称2`。
5. 运行 `./bootstrap.sh --only agent-skills`。提示 “installed by hand” 说明之前手动装过：征得用户同意后用 `npx skills remove -g <名称>` 移除，再运行一次。

### 自己写的 skill

1. 新建 `skills/<名称>/SKILL.md`，开头写 `name` 和 `description`；`description` 要写清做什么、什么时候用。
2. 运行 `./bootstrap.sh --link`。

### MCP

1. 别人的 MCP 先确认来源可信；需要密钥的先告诉用户，目前清单不支持环境变量。
2. 在 `mcp.tsv` 加一行，格式见文件开头；自己写的程序放在 `mcp/<名称>/<名称>.sh`，并设为可执行。
3. 运行 `./bootstrap.sh --only agent-mcp`。

### 专家

组队时可选用的成员，详细格式和示例见 [experts/README.md](experts/README.md)。

1. 问清用户：哪个领域、用 Claude 还是 Codex、要哪些技能和 MCP、是否私密。私密的放 `~/.config/agent-msg/experts/<名称>/`，否则放仓库的 `experts/<名称>/`。
2. 写 `expert.json`（至少有 `description`）和 `instructions.md`；技能放 `skills/<技能名>/SKILL.md`；MCP 写 `mcp.json`。别人的技能和 MCP 同样要先读一遍、确认来源可信。
3. 密钥只写成 `${变量名}`，告诉用户自己加到 `~/.zsh.secrets`，不要替用户写入。
4. 运行 `agent-msg experts` 确认列出了它；放在仓库里的，再跑 `./agents/mcp/agent-msg/tests/team.sh`。

### 完成后

1. 确认 `~/.agents/skills/<名称>` 和 `~/.claude/skills/<名称>` 都存在；MCP 用 `claude mcp list`、`codex mcp list`、`agy mcp list` 检查。
2. 运行 `./bootstrap/tests/smoke.sh` 和 `git diff --check`。
3. 提醒用户重启已经打开的 agent，并询问是否提交。

## 规则

- 修改自己写的 skill 或 MCP 会直接生效，不用重新链接；删除 skill 后运行 `--link` 会清理失效的链接。
- 已有同名 skill 时不覆盖，只提示改名。飞书 skill 仍由 `bootstrap/tools.tsv` 的 `lark-skills` 管理。
- MCP 通过各 agent 自己的 `mcp add` 命令接入，不把它们的配置文件放进仓库，因为其中有本机路径和账号信息。
- 由安装器加入的 MCP 和 skill 记录在 `~/.local/state/dotfiles/`。清单改了就更新，删了就移除；用户手动添加的不改动。没有安装的 agent 会跳过。
- 清单中不要写密钥，也不要在这里放宽任何 agent 的权限；是否允许由用户在每台机器上决定。
- 更新 skill 会直接采用作者的最新内容，而 skill 会指挥 agent 做事：加入前先读一遍，只放信得过的来源。
- 清单只放每个项目都用得上的 MCP；单个项目专用的放进那个项目自己的配置。

## agent-msg

让 tmux 里打开的 agent 互相发消息，用法见 [docs/agent-msg.md](../docs/agent-msg.md)，改动用法时同步更新它。

```
agent ─ mcp.mjs（每个 agent 一份）─ agent-msg.sh ─ daemon.mjs（每个用户一个）─ agent-msg.sh ─ tmux 面板
        提供工具                     找到对方、计数    排队、重试、记录            输入并回车
```

- 消息分提问（question）、回复（reply）、通知（notice）。agent 看到的文字由 `common.mjs` 的 `compose` 生成；不要在其中写 `---` 之类的 Markdown 标记，Codex 会把上一行显示成标题。
- 格式只说明要不要回复，不代替授权：能不能回复仍由每个 agent 的权限和用户决定。
- agent 有时会自己换成名字相近的对象，只写说明拦不住。所以 `send_message` 的提问和通知必须带 `user_said`（用户说的原名），`check_name` 核对它和 `to` 是同一个 agent，对不上就不发送，让 agent 先问用户。用户没有指定对象时填空字符串。
- 只有对方的输入框为空时才输入，靠识别光标前的提示符判断；agent 更新后如果界面变了，先检查 `is_ready`。
- 跨机器：本机的 `daemon.mjs` 用 SSH 在对方机器运行 `agent-msg bridge`，通过这条连接交出提问、每 3 秒取一次回答；空闲 5 分钟后断开。对方不需要能连回本机，也不开端口。
- 对方机器不能主动发消息过来：本机只接受对未回答提问的回答，并且必须来自当初提问的那台机器。改动时保留这条限制。
- 在本机面板里用 `ssh` 打开、没有用 tmux 的 agent 和本机 agent 一样列出：对方的 `agent-msg visitors` 按环境变量 `LC_AGENT_MSG_PANE` 找到它们，本机 daemon 记在面板的 `@ssh_agent`。提问由本机输入到那个面板，输入前先向对方确认 agent 还在并登记（`register`），回答和其他远程回答一样取回。这类 agent 同样只能回答。输入前还要通过 `in_input_box`，避免把文字交给远程 shell 执行。
- 用户选择的机器记在 `~/.config/agent-msg/hosts`，只能由用户增减。每次建立连接前，`install_there` 会比较两边的程序，不同就更新对方的 `~/.local/share/agent-msg/`；对方由自己的 dotfiles 管理时只比较 `daemon.mjs` 的 `PROTOCOL`，不改文件。改了两边之间传递的内容后，把 `PROTOCOL` 加 1。
- 崩溃恢复：`tmux/.tmux.conf` 的 `status-right` 每分钟运行一次 `agent-msg watch`。`daemon.pid` 还在而进程不在才算崩溃，所以主动退出时必须删除这个文件。
- 后台程序分成五个文件：`daemon.mjs` 是入口，负责排队后输入到面板、提醒和命令行；`store.mjs` 保存队列、提问和历史；`ssh.mjs` 是 SSH 连接的两端；`remote.mjs` 负责和其他机器交接提问与回答、查看那边的 agent；`common.mjs` 放共用的路径、工具和消息文字。新增文件时，加进 `common.mjs` 的 `PROGRAM`（更新后自动重启）和 `agent-msg.sh` 的 `PROGRAM_FILES`（复制到其他机器），测试会检查。
- 组队在 `team.mjs`：agent 用 `propose_team` 提出名单，存在 daemon 的 `proposals` 里；用户在侧边栏批准后才打开面板。`agent-msg team` 只接受来自侧边栏面板的操作，改动时保留这条限制。名字由 agent 提供，而 tmux 会展开面板名里的 `#(命令)`，所以必须经过 `cleanName`。
- 团队计划存在状态目录的 `plans.json`，按团队 id 保存：只有组长（`@team_lead=1`）能写，检查在 `agent-msg.sh` 的 `plan`；AI Hub和 `agent-msg list` 只读。团队内的消息在组长面板上记 `@plan_due`，保存计划时清除；Claude 组长由 `team.mjs` 用 `--settings` 加上调用 `agent-msg plan-check` 的 `Stop` 钩子，其他组长在 `send` 里提醒。不要用 `bypass_hook_trust` 之类跳过 Codex 的钩子审核。
- 团队存档在 `archive.mjs`：daemon 每分钟运行一次 `agent-msg save-teams`，写入 `teams.json`；恢复在 `team.mjs` 的 `restore`。Claude 的对话编号读 `~/.claude/sessions/<进程号>.json`；Codex 和 agy 没有这样的文件，按入职说明的第一行（`firstLine`）在对话记录里查找，改这一行会让旧团队找不到对话。
- 专家在 `experts.mjs`：从 `agents/experts/` 和 `~/.config/agent-msg/experts/` 读取，打开时为 Claude 生成一个只在本次会话加载的插件（`--plugin-dir`，放在状态目录里，里面是技能和 `mcp.json` 的副本，因为 Claude 不跟随指向插件外的链接），再加上 `--append-system-prompt-file` 和 `--model`。Codex 专家靠 `CODEX_HOME`：`codexHome` 在状态目录里为它建一个目录，除 `skills/` 外全是指向真实 `~/.codex` 的软链接，SQLite 的 `-wal`、`-shm`、`-journal` 也事先建好链接，让日志写回真实位置；被 Codex 换成真实文件的条目移到 `diverged/` 再重新链接。说明和 MCP 写在这个目录的 `agent-msg-expert.config.toml`，用 `--profile` 选用。agy 不支持专家：它不能为单次运行加载说明和 MCP。
- 职责存在面板的 `@agent_role`，领导的面板存在 `@agent_lead`，团队名、组长和架构存在 `@team_name`、`@team_lead`、`@team_architect`（架构和专门的组长是内置专家 `agents/experts/架构`、`agents/experts/组长`，由 `team.mjs` 的 `propose` 加进新团队；`checkTeam` 保证组长只能是专门的组长或架构），不写进任何 agent 的配置，所以各种 agent 通用，重开也不会丢。
- 名称只在团队内（没有团队的在会话内）唯一，编号由 `agents` 决定；`resolve` 先找自己的团队，再找会话，最后找 `会话:名称`、`团队:名称` 和团队名。
- 谁听谁的写在 `team.mjs` 的 `briefing` 和 `mcp.mjs` 的工具说明里，两处要一致。
- `sidebar.mjs` 是侧边栏，读取 `daemon.mjs` 保存的文件、`agent-msg list` 和 `agent-msg hosts` 的输出，会改的只有选择哪些机器和组队；改这两处的格式时要一起改。
- `markdown.mjs` 负责在终端里显示 Markdown、换行和计算中文与 emoji 的宽度，不依赖 agent-msg；其他程序可以 `import { markdown, line }`，也可以直接运行 `node markdown.mjs [文件]`。
- 测试：`./agents/mcp/agent-msg/tests/test.sh`，组队是 `tests/team.sh`，重启恢复是 `tests/restore.sh`，都使用独立的 tmux 和模拟 agent。
