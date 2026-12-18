# 设计：复盘自进化（任务 #613）

目标：每轮收尾时团队领导写复盘；系统据复盘提议团队规则（第二期再提议技能），用户在 AI中心 批准后才生效，只对之后新开的
成员生效；每条规则在之后几轮里按指标验证，没效果或有害的建议撤销。补上两篇论文缺的四点：依据必须引用事件、对照验证、
淘汰、上限。

不做：不改用户真实配置（~/.codex/config.toml、~/.ssh、~/.zsh.secrets）；不推送；规则和复盘只存本机状态目录，不进仓库、不外传；
不自动改规则——一切改动都经卡片批准；不改护栏；第一期不做技能。

## 1. 一轮

- 开始：领导发给团队组长的 question 投递成功（就是 #430 的 `task-arrived`，同一处触发）。轮次 id = `<team_id>-<question>`。
- 结束：组长对这条 question 的 reply 投递成功（与“登记分支”同一时刻）。之后的追问开新一轮。
- 一轮的事件 = 起止时间之间、`from`/`to` 属于该团队（`team:名字` 或领导标签）的消息，加上 events.jsonl 里该团队的事件。

## 2. 指标：现在能算的和不能算的

数据源：history.jsonl（消息：time、id、type、replyTo、from、to、status、detail；>1MB 会砍半，所以轮末立即算并保存）、plans.json、
prompt-answers.jsonl。第一期新增 **events.jsonl**（daemon/agent-msg.sh 追加，与 history 同样的大小上限），补上现在没记的时刻：

| 指标 | id | 来源 | 第一期 |
| --- | --- | --- | --- |
| 一轮总耗时（分钟） | `duration` | 起止时间 | 能算 |
| 一轮消息数 | `messages` | history | 能算 |
| 投递卡住次数、最长时长 | `stuck`、`stuck_max` | events `stuck`/`unstuck`（daemon 的 becomeStuck/finish） | 新增事件后能算 |
| 投递失败/过期 | `failed` | history status | 能算 |
| 确认框出现次数、停留时长 | `prompts`、`prompt_max` | events `prompt`/`prompt_gone`（prompts.mjs 的 watchPrompts） | 新增事件后能算 |
| 问题超时未答提醒 | `reminded` | events `reminded`（daemon remind） | 新增事件后能算 |
| 用户手动介入 | `manual` | AI中心 系统通知（暂停、恢复、批准等，history `from: "AI中心"`）+ 用户直接发的消息（type `user`）+ events `answered`（确认框由用户答） | 部分：用户在面板里手动按回车/打字看不到 |
| 计划受阻步骤数 | `blocked` | plans.json 轮末快照 | 能算 |
| 测试重跑次数 | — | 只在消息正文里，无结构 | 不做，领导在复盘里引用消息号 |
| 被退回次数 | — | 同上 | 不做，同上 |
| 规则占的字数 | `rule_chars` | rules.json | 能算 |

事实清单只列能算的项；每条事实带事件编号（消息 `#613`、事件 `E17`、时间）。

## 3. 数据（都在 `$AGENT_MSG_STATE_DIR`，默认 ~/.local/state/agent-msg/，权限 0600）

- `events.jsonl`：`{ time, id: "E<n>", team, kind, pane, ref, value }`，kind ∈ stuck、unstuck、prompt、prompt_gone、answered、reminded、
  round_start、round_end。
- `retros/<team_id>/<round>.json`：`{ round, team, question, start, end, facts: {metric: {value, refs}}, rules: [当轮生效的规则 id],
  retro: { text, items: [{ category, text, refs }], time } | null, proposals: [...] }`。
- `rules.json`：`{ next, rules: [Rule] }`，Rule：
  `{ id: "R<n>", roles: ["lead"|"architect"|"developer"|"tester"|"all"], text（一句话，≤120 字）, source: { round, refs },
  added, target: <指标 id>, guards: ["duration","messages","rule_chars"], window: 3, status, seen: [round...], verdict, evidence,
  replaces?, history: [{time, status, by, note}] }`。
- 状态：`proposed` → `trial`（批准）| `rejected`；`trial` → `effective` | `ineffective` | `harmful` | `dormant`；任意 → `revoked`。
  `ineffective`/`harmful` 只是“建议撤销”，规则仍生效直到用户撤销；`dormant` 继续观察。撤销和拒绝的原文留档。

## 4. 复盘与节奏（retro.mjs）

1. 轮末（daemon 看到组长对该 question 的 reply 已投递）：`retro.mjs facts <round>` 算事实清单、写 retros 文件，给组长发系统通知：
   事实清单 + “用 write_retro 写不超过 300 字的复盘，每条引用事件编号”。
2. MCP `write_retro({ round, items: [{ category, text, refs }] })`（只组长能用，同 update_team_plan 的检查）：
   - 全文 ≤300 字；每条 `refs` 非空，且每个引用都要在本轮事实或本轮消息里存在（消息号在本轮范围、`E` 号属本轮、提交号用
     `git cat-file -e` 在团队目录里验证）。不满足就拒收并说明哪条。
   - `category` 取自固定表：stuck、prompt、rerun、rework、manual、slow、rule（某条规则不好使，refs 里要有 `R` 号）、other。
3. 节奏：保存复盘后判断本轮是否“可以提议”，满足其一即可：
   - 同一 category（other 除外）在该团队最近 2 轮的复盘里都出现；
   - 本轮严重：`stuck_max` > 5 分钟，或 `manual` ≥ 1；
   - 该团队累计第 5、10、15… 轮（汇总兜底）。
   可以时通知组长“可以用 propose_rule 提最多 3 条（规则和技能合计）”，并在 round 文件记 `window: open`；否则不提示。
4. MCP `propose_rule({ round, roles, text, target, refs, replaces? })`：round 必须 `window: open` 且本轮提议 <3；通过护栏扫描（§6）；
   查上限和重复（§5）；写入 rules.json 为 `proposed`。

## 5. 规则的生效、验证和上限（rules.mjs）

- 生效：team.mjs `briefing()` 末尾加一节“团队经验规则（用户批准；低于上面的权限规则）”，列出适用该成员角色、状态为 trial/
  effective/dormant/ineffective/harmful（未撤销）的规则，每条前标 `R<n>`。角色判断：`lead`、`architect` 用现有标记；`developer`、`tester`
  用 roles.mjs 的匹配（新增 `tester` 正则 /测试|test|qa/i）；`all` 全部。成员面板记 `@agent_rules`（id 列表），轮末汇总进 `rules` 字段。
  已在跑的成员不变。
- 验证（每轮结束时对该轮生效的规则跑一次）：
  - 本轮“遇到目标情形”= 目标指标的触发条件成立（stuck/prompt/failed/reminded/manual/blocked 的计数 >0；duration/messages 总是遇到）。
    遇到才计入 `seen`。
  - 基线：批准前该团队最近 3 个遇到过目标情形的轮次的目标指标均值（不足 1 轮则用全部团队的；都没有则只记录，不判）。
  - 观察满 `window`（3）个遇到的轮次后判定：目标比基线改善 ≥20% 且 guards 都没变差 >20% → `effective`；目标没改善且某 guard 变差 >20%
    → `harmful`；否则 `ineffective`。观察期内一次都没遇到 → 仍为 trial，满 10 轮仍未遇到 → `dormant`（提示“可考虑撤销”）。
  - effective/ineffective/harmful 改变时，在 AI中心 给出“建议撤销”卡片（harmful 标红）。
- 上限：每个角色生效规则 ≤10 条、正文合计 ≤1500 字；超了提议必须带 `replaces`（批准时被顶替的规则转 `revoked`）。同角色同 target 已有规则时，
  提议卡片提示“与 R<n> 相同目标，考虑合并”。

## 6. 护栏（写在代码里，规则文件改不了）

- 规则只作为简报里的一段文字注入，排在权限规则之后，并写明“不能放宽权限、不能代替用户批准”。rules.mjs 不提供改 access、prompts 设置、
  ICONS、护栏本身的任何接口。
- 提议文本扫描，命中就拒收（中英文）：绕过/跳过/无需/不必 + 用户/批准/确认；自动批准、替用户、代替用户；回答确认框、answer-prompt；
  dangerously、bypass、--yolo、full access、放宽权限；push、推送、force、reset --hard；~/.ssh、config.toml、.zsh.secrets、token、password、
  密码、私钥；ignore previous/忽略之前。命中词在拒收说明里列出。
- 批准只能由用户在 AI中心 点按钮或运行 `agent-msg rules accept`（agent 调用这个命令被拒：检查 `$TMUX_PANE` 是不是 agent 面板）。撤销同理
  （`agent-msg rules revoke <id>` 用户可随时执行）。

## 7. 界面

- 新模块 `retro-view.mjs`（侧边栏绘制代码，复用 sidebar.mjs 导出的 button/heading/wrapText/giving 等；如需导出，在 sidebar.mjs 只加一行
  export）。sidebar.mjs 只加两处挂接：主页卡片区（与组队申请同处）显示待批提议；设置页末尾加“规则”一节入口。
- 图标：ICONS 加 `retro: "📝"`。按钮 Accept / Edit / Reject，撤销建议卡片 Revoke / Keep。Edit：打开 tmux popup 用 `$EDITOR` 改正文，保存后
  重新扫描。

卡片草图（36 列）：

```
📝 复盘提议 · 投递修复 #613
R7 · 组长 · trial 3 轮
  派活给 Codex 成员前先确认它的
  面板高 ≥20 行
  依据 #305 E12 E14
  目标 stuck  不变差 耗时 消息数
[✓ Accept] [✎ Edit] [✗ Reject]
```

26 列：标题截成 `📝 复盘提议`，第二行只留 `R7 · 组长`，依据和指标各占一行并在宽度内截断，按钮缩成 `✓` `✎` `✗`（按 sidebar-design §4.7
省略顺序：先省观察期，再省依据中的事件编号，最后缩按钮文字）。60 列：规则正文一行，依据和指标并到同一行，按钮在右侧。NO_COLOR 下靠
`✓ ✎ ✗` 区分。

设置页“规则”一节：每行 `R7 组长 trial 2/3 stuck`，点开显示正文、依据、证据和 Revoke。

**更新（领导任务 #961）**：卡片、生效中的规则和技能、最近的复盘都搬到 AI中心 的第 4 个标签“📝 进化”里，主页面只留一张“📝 N 条待你决定”提示卡片，点它切到这个标签；设置页“规则和技能”一节改成一行入口，指向这个标签。见 docs/evolve-tab-design.md（取代 sidebar-design §11 的初稿；图标改为 🌱）。卡片本身（命令完整显示、危险标红、Accept/Edit/Reject）不变；生效中规则的 Revoke 改成要点两次（`! Revoke?`）。

## 8. 命令和 MCP

- `agent-msg rules list|show <id>|accept <id>|reject <id>|revoke <id>`（accept/reject/revoke 仅用户）。
- MCP：`write_retro`、`propose_rule`（第二期 `propose_skill`）；mcp.mjs 描述写明只有组长能用、需引用事件。
- `agent-msg retro <round>`：打印事实清单（测试和排查用）。

## 9. 文件分工（第一期）

- 研发：retro.mjs（新）、rules.mjs（新）、retro-view.mjs（新）、daemon.mjs/store.mjs/prompts.mjs（只加 events 记录和轮末触发的几行）、
  agent-msg.sh（rules/retro 子命令、task-arrived 里记 round_start）、mcp.mjs、team.mjs（briefing 注入、@agent_rules）、roles.mjs（tester 正则）、
  sidebar.mjs（两处挂接 + ICONS 一项 + 如需的 export）、common.mjs（PROGRAM 加新文件、start() 白名单如需）、docs/agent-msg.md。
- 测试：tests/ 下，新 `retro.sh`。
- 架构：本文件。

## 10. 测试计划（retro.sh，fake-agent 模拟领导和组长）

事实清单（含 stuck、prompt 事件）；拒收无引用/引用不存在/超 300 字的复盘；节奏：重复 category、严重、第 5 轮三种开窗，未开窗时
propose_rule 被拒，超 3 条被拒；护栏扫描拒收；提议后批准前新成员简报里没有；Accept 后新成员简报有、已在跑的成员没有；上限和 replaces
顶替；状态流转 trial→effective/ineffective/harmful/dormant（构造历史轮次）；撤销与原文留档；agent 调用 accept 被拒；daemon 重启后保持；
卡片和设置页在 26/36/60 列、NO_COLOR 下的显示。

完成标准：syntax.sh、test.sh、sidebar.sh、team.sh、restore.sh、repo.sh、delivery.sh、layout.sh、plans.sh、real-agents.sh、retro.sh 全部通过，
git diff --check 无输出；由测试成员在最终提交上跑。

## 11. 两期切分

- 第一期：§1–§10。
- 第二期（领导 #643：第一期做完直接做，见 §11a）：事实清单加“重复操作”；会话记录分析（Claude ~/.claude/projects/*/*.jsonl；Codex ~/.codex/sessions 格式待核实）；
  propose_skill、skills/<名>/SKILL.md、按角色安装（沿用 experts 的 --plugin-dir / codexHome skills）、凭证扫描、危险命令标红、内容指纹、
  采用率/效果/过期/休眠/有害验证、每角色 ≤8 个技能。

## 11a. 第二期：重复操作沉淀成技能（领导 #643：第一期后直接做）

### 数据来源（已核实）
- Claude：成员面板的 `@agent_conversation` 是会话 id，记录在 `~/.claude/projects/<cwd 编码>/<id>.jsonl`；`message.content[]` 里
  `type: "tool_use", name: "Bash", input.command` 是命令原文，条目有 `timestamp`；`name: "Skill"` 是调用技能；对应的 `tool_result`
  有 `is_error`。按本轮起止时间过滤。
- Codex（0.177.4）：`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`，命令在 `response_item` 的 `custom_tool_call`（name `exec`）里，
  `input` 是一段 JavaScript 代码，命令嵌在模板字符串里，不能可靠解析。**第一版不分析 Codex 记录**：Codex 成员的重复操作只用组长在复盘里
  写出（类别 `repeat`）并引用消息号的，系统抽查这些消息确实在本轮、发自或发给该成员。

### 提取（ops.mjs，新）
- 轮末对团队里每个 Claude 成员：取本轮的 Bash 命令，先做凭证扫描（见“安全”），命中的命令整条丢弃，只计数 `redacted`；其余做归一化：
  路径→`<path>`、数字→`<n>`、十六进制串（≥7）→`<sha>`、URL→`<url>`、`user@host`/ssh 目标→`<host>`、引号里的字符串→`<str>`，按
  `&&`、`;`、`|` 拆段后再拼回。归一化后的形式叫“签名”。原文不落盘，只存签名、次数、成员名。
- 写入轮次文件 `facts.repeats: [{ sig, count, members }]`，并累计到 `ops.json`（签名 → 出现过的轮次和成员）。
- 候选：同一签名在 ≥2 轮里共出现 ≥3 次，或在一轮里 ≥2 个成员各做过。事实清单加“重复操作”一节列候选（只列签名）。
- 节奏：除第一期的三个开窗条件外，有“未提议过的候选”也开窗；每窗仍最多 3 条（规则和技能合计）。

### 提议（MCP `propose_skill`，只组长）
`{ round, name（[a-z0-9-]，≤40）, description（≤200 字）, roles, steps: [{ text, run?: "命令原文", user_input?: true }], selfcheck: "只读命令",
refs, extends?: "已有技能名" }`。校验（任一不过就拒收并说明，不生成卡片）：
1. 凭证扫描（steps、selfcheck、description 全部）：`password|passwd|token|secret|api[_-]?key` 后跟 `=`/`:` 和值；`sshpass -p`；
   `-----BEGIN .*PRIVATE KEY-----`；`://[^/\s:@]+:[^/\s@]+@`（user:pass@）；`Authorization:`/`Bearer ` 后跟值；长度 ≥32 的 base64/十六进制串；
   `AKIA[0-9A-Z]{16}`、`ghp_`、`sk-` 前缀。需要凭证的地方只能写“用 ssh 别名 X 登录（别名在 ~/.ssh/config）”或“从环境变量 NAME 读取”
   （`$NAME`/`${NAME}`，只写变量名）。
2. 第一期的护栏词扫描（§6）适用于 description、步骤文字（text）和 selfcheck；`run` 字段里的 push、reset --hard、~/.ssh 等只按第 3 条标红，
   不拒收；但授权绕过类（跳过/绕过用户批准或确认、自动批准、answer-prompt、--dangerously…、bypass、--yolo、放宽权限）在任何字段都拒收。
3. 危险命令识别（不拒收，卡片标红）：`git push`、`rm -rf`/`rm -r`、写或改 `~/.ssh`、`~/.codex/config.toml`、`~/.zsh.secrets`、`sudo`、
   `reset --hard`、`chmod`/`chown` 到家目录、`curl … | sh`、重定向到家目录配置文件。
4. `selfcheck` 用白名单，不用禁止词：只能是以下之一，按空格拆成参数后用 execFile 直接执行（不经 shell，没有重定向和管道）：
   `ssh <别名> true`（程序自动加 `-o BatchMode=yes -o ConnectTimeout=5`，别名只能是 `[\w.-]+`）、`test -e|-d|-f <路径>`、`command -v <名字>`。
   其他一律拒收。
5. 签名必须匹配一个候选（refs 引用候选所在的轮次/E 号），或（Codex）组长复盘里的 `repeat` 条目。
6. 查重：与 `agents/skills.tsv` 列出的技能名、本机已批准技能、`~/.claude/skills`、仓库里的技能目录名和描述比对（名字相同或描述
   高度相似）→ 卡片提示“考虑扩展 <名>”，`extends` 给出时生成“扩展”提议。
7. 上限：每角色生效技能 ≤8 个；超了必须 `replaces`。

### 存储和安装
- 批准前：提议存 `skills.json`（`{ next, skills: [Skill] }`，状态同规则：proposed/trial/effective/ineffective/harmful/dormant/expired/revoked）。
- 批准时才写 `skills/<name>/SKILL.md`（frontmatter name、description；正文为步骤；`run` 原样放在代码块里；`user_input` 步骤写
  “需要用户在终端输入，成员不要自己尝试，也不要索要”）和可选 `skills/<name>/script.sh`；记录 SHA-256 指纹（SKILL.md + 脚本）到
  skills.json。
- 新开成员时：Claude 成员——在状态目录生成插件目录 `skill-plugins/<角色集合指纹>/`（`.claude-plugin/plugin.json` + `skills/<name>` 链接），
  用 `--plugin-dir` 传入（与 experts 同法）；Codex 成员——不建 CODEX_HOME（codexHome 会改真实 config.toml 的 hooks 信任，违反约束），
  在简报里列出适用技能名、一句描述和 SKILL.md 的路径，让它按步骤做。
- 安装前核对指纹：文件被改过就不装，转 `expired` 并出“需要重新批准”卡片。

### 验证（每轮轮末，对该轮装了的技能）
- 场景出现：该轮出现了技能的签名，或成员调用了该技能（Claude `Skill` 工具 input 里的名字）。只数出现的轮次。
- 采用率 = 调用了技能的轮次 / 场景出现的轮次；观察满 3 个场景轮次后采用率 <1/3 → 建议改写描述或撤销（ineffective）。
- 效果：同签名的命令条数、`is_error` 次数，对比批准前 3 个场景轮次；用了之后条数增加或失败 ≥2 → harmful。改善 ≥20% → effective。
- 过期：轮末对该团队装了的技能跑 `selfcheck`（超时 10 秒，在成员目录下执行，不需要用户输入；需要用户输入的技能不跑自检），连续 2 次
  失败 → `expired`。
- 休眠：10 轮未出现场景 → dormant。
- guard：每角色技能描述总字数（`skill_chars`）计入“不能变差”。

### 界面和命令
- 卡片“📝 技能提议”：名字、角色、描述、**每条 run 命令原文完整显示**（换行折行，不截断；窄面板就多占几行），危险命令行用 `bad` 色并在行首加
  `!`（NO_COLOR 下靠 `!`）；user_input 步骤显示“⌨ 需要用户在终端输入”；自检命令；依据；查重提示。按钮 Accept / Edit / Reject。
- 设置页“规则”一节改为“规则和技能”。
- `agent-msg skills list|show|accept|reject|revoke`（accept/reject/revoke 仅用户，同规则）。

### 分工（第二期）
- 研发：ops.mjs（新）、skills.mjs（新）、retro.mjs/rules.mjs（开窗和事实清单的小改）、mcp.mjs（propose_skill）、agent-msg.sh（skills 子命令）、
  team.mjs（安装：--plugin-dir 和 Codex 简报）、retro-view.mjs（技能卡片）、docs/agent-msg.md。
- 测试：tests/ 下（用造的 Claude 会话 jsonl，不读真实记录）：提取和归一化、凭证扫描拒收（各类样例）、危险命令标红、selfcheck 只读校验、
  候选和开窗、Codex 只认 repeat 复盘、批准前不写 skills/、批准后新 Claude 成员带 --plugin-dir 且 Codex 简报列出、指纹被改后不装、
  采用率/效果/过期/休眠/有害流转、上限、卡片 26/36/60 列和 NO_COLOR、命令原文不截断。

## 12. 没解决的问题

- 用户在面板里手动按回车或打字处理卡住，看不到，只能从“卡住后提交”间接推断，`manual` 会偏低。
- 测试重跑、被退回没有结构化数据，只能靠领导引用消息号；系统无法核对它们的计数。
- 规则是全机共享还是按项目：第一期全机共享（rules 带来源团队），按项目区分留到有需要时再加。
- 判定阈值（20%、3 轮、10 轮）是初值，没有数据支撑，先写成常量。
- 一个团队一轮里领导发了多个 question：每个 question 各算一轮，可能把一件事切成多轮。

## 13. 实现记录

- A 段 aa109b6。与设计的出入（架构认可）：round_start 不由 agent-msg.sh 写文件——`task-arrived` 打印 `round <team_id>`，由 daemon 记事件、
  建轮次，只有 daemon 写 events.jsonl，E 号不冲突；开放中的轮次存在 queue.json 的 `rounds`，重启后保留；回复早于 task-arrived 时先记在
  60 秒的 early 表里。分钟向上取到 0.1（301 秒 = 5.1，开窗；300 秒 = 5.0，不开）。开窗时在 write_retro 的返回里告诉组长，不另发通知。
  `answered`：框消失时 prompt-answers.jsonl 里没有领导的成功代答，就算用户答的（面板关掉也会算进去，偏高）。
- B 段 4dd3054；合并 main 5efda64：e558464（无冲突）。架构认可的实现选择：
  1. 角色：architect 只算架构，不算 developer；developer/tester 先看名字、名字不说明再看职责（roles.mjs 新增 TESTERS）；所有成员带 all。
     恢复时沿用原对话的成员不重新简报，所以不加规则、不设 `@agent_rules`。
  2. 判定：遇到目标情形的轮次每满 window 的整数倍，就用最近 window 个这样的轮次判一次，状态之后可能再变；10 轮未遇到转 dormant。
     基线取批准前、该规则所在团队最近 3 个遇到该情形的轮次，没有就用全部团队的，都没有只记录不判。
  3. 基线为 0 的 guard 不比较（rule_chars 的基线常为 0）。
  4. “建议撤销”卡片只给 ineffective、harmful、dormant；effective 不出卡片（设置页“规则”一节里能看到状态）。
  5. 图标 `retro` 用 📝（领导的需求原文就是“📝 复盘提议”），与 `edit` 同图标；卡片上的按钮用 ✓ ✎ ✗，不会混淆。
- C 段 ac76151：sidebar.mjs 只加 ICONS.retro、import、主页一行 `retroCards`、设置页一行 `ruleRows`、末尾一行 export、codeVersion 加
  retro-view.mjs。按钮顺序按 sidebar-design“主按钮在右”：✗ Reject、✎ Edit 在左，✓ Accept 在右（与 §7 草图不同，架构认可）。
  撤销建议卡片 Keep / ! Revoke，harmful 用危险底色。Edit 用 display-popup + $VISUAL/$EDITOR，保存后 `agent-msg rules edit` 重新扫描。
- 第二期 D 段 e03141c。架构认可的实现选择：
  1. 常用命令（cd、ls、cat、git status/diff/log/commit、node --check 等，列在 ops.mjs 的常量里）组成的签名不统计，否则它们永远是候选。
  2. user_input 步骤的文字允许出现“密码”这类词（这种步骤本来就是“请用户输入 sudo 密码”）；凭证扫描和授权绕过类扫描对它照样生效。
  3. 会话文件按 teams.json 里成员的 conversation 找；新开成员要等 save-teams（约 1 分钟）记下会话后才能提取，一轮极短时可能漏掉。
  4. 与 ~/.claude/skills、仓库技能、skills.tsv 同名的提议拒收（改名或 extends）；描述二字组 Jaccard ≥0.6 只提示。
  5. 凭证扫描：十六进制 ≥32 位都拦；base64 要求大小写混合且不以 / 开头（避免把长路径当密钥）。
- 第二期 E 段 89f4837。架构认可的实现选择：
  1. Codex 成员没有 Skill 调用记录、签名又抓不到，只装给 Codex 的技能无法判断“用得上”，最终会转 dormant（列入没解决的问题）。
  2. user_input 步骤在卡片上用已有的 ICONS.user 👤 显示“需要用户在终端输入，成员不会尝试”（⌨ 不是 Emoji_Presentation，宽度不稳）。
  3. expired 的技能出“📝 技能过期”红框卡片，按钮 ! Revoke / ✓ Accept（重新批准会重写文件和指纹）。自检在 teams.json 里第一个有目录的
     成员目录下执行。
