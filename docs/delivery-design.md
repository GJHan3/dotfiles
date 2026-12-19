# 设计：消息卡在输入框（任务 #303）

背景见 `docs/design.md` 的“设计：小面板里消息卡在输入框（任务 #250）”一节（已复现的一个根因：codex 30x8 粘贴后
开头的 `[agent-msg` 滚出屏幕，`deliver` 直接 die，一次 Enter 都没按，之后 `screen_ready` 一直为 false，后续消息永久排队）。
本文件取代那一节的“改法待定”部分；那一节保留作历史。

## 目标

1. 投递后确认消息真的提交了；判断不依赖“开头标记还看得见”。没提交就重试，仍不行就通知发送者和领导。
2. 守护进程自己打进去、还没提交的文字要继续处理（重试 Enter）；用户正在打的字绝不碰。
3. 卡住的目标后面的消息不能静默永久排队：发送者和领导知道卡在哪、怎么手动处理；卡住解除后队列自动继续。
4. 没有客户端连着时，新开的团队窗口不会只有 80x24。

不做：不改 `tmux/.tmux.conf` 的全局 `window-size`/`default-size`；有客户端时的布局不变；不改 `sidebar.mjs` 的绘制；
不改远程（ssh）投递的协议。

## 第一步：查清根因（测试负责，研发同时做第二、四部分）

在私有 tmux（`tmux -L <自己的名字> -f /dev/null`，`AGENT_MSG_STATE_DIR`、`XDG_CONFIG_HOME` 用临时目录）里用真实
codex 和 claude，按“团队窗口”的真实形态复现：一个窗口里分 3 个成员面板 + `pane-border-status`，无客户端时 80x24；
以及单独窗口 30x8、40x10、80x12。每次投递每 50ms 录屏（参考 /tmp/claude-1000/s/710963138383/scratchpad/deliver/）。
要回答的问题，结论写进本文末“复现结论”：

- Q1 每种尺寸下 `deliver` 走到了哪个分支（die 在哪一行、`left_box` 返回什么）。
- Q2 Enter 不生效的原因：按得太早（Codex 还在处理粘贴）？面板太矮时 Codex 把 Enter 当换行？“Working (7s)” 时
  Enter 被当成排队/steer？分别试：多等 0.5/1/2 秒再 Enter、`C-m`、两次 Enter 间隔、临时 `resize-pane -Z` 后 Enter。
- Q3 `left_box` 是否误判“已提交”：窄面板里消息尾部 6 个字符被折行拆开时，光标行不含它，会被当成已离开输入框。
- Q4 `screen_ready` 在矮面板（Codex 输入框被挤成一两行、状态行贴着）里对空输入框的判断是否正确。

第二部分的“确认”和“重试方式”以结论为准；结论和下面的默认做法不符时，由架构改本文件后再改代码。

## 第二部分：投递与确认（agent-msg.sh，研发）

### 新的屏幕判断函数（agent-msg.sh，紧挨 `left_box`）

- `box_text`：在 `read_screen` 之后调用，输出“输入框内容”：从光标行向上、向下各找最近一条含 `────` 的边框行，取两者
  之间的行；找不到边框时取光标行及其上方连续的非空行（至多 20 行）。输出时去掉所有空白和提示符 `❯ › >`，
  这样折行、缩进都不影响比较。
- `tail_key "$text"`：消息去掉空白后的最后 16 个字符（不足就全部）。
- `holds "$text"`：`box_text` 以 `tail_key` 结尾，或整个就是一个 `[Pasted ...]`/`[pasted ...]` 占位（Claude 把长粘贴折成
  这一行）→ 返回 0。这是“这条消息还在输入框里”的唯一判断，粘贴后确认、Enter 后确认、`submit-left` 都用它，
  不再看开头的 `[agent-msg`。用“结尾”而不是“包含”：用户在我们的消息后面接着打了字，就不再算我们的。

### deliver 的流程

```
check_ready target                    # 只在空输入框时投递（不变）
paste（不变）
等最多 4 秒：holds text → 继续；超时 → 退出码 STUCK_UNSEEN（见下），不按 Enter
ssh 目标：沿用 in_input_box 的检查（不变）
for try in 1..3:
  sleep  WAIT[try]  (0.2, 1, 2 秒；复现结论：0.2 秒已够)
  send-keys Enter
  submitted target text (最多 3 秒：screen_ready 或 !holds) → 成功
仍未提交 → 退出码 STUCK（见下），stdout 输出一行状态说明（卡在什么状态，例如 "the text is in the box, Enter did nothing"）
```

- 不做临时 `resize-pane -Z` 放大：复现里放大和不放大一样有效，没有证据需要它，且会打扰正在看的用户。
- 新增退出码（agent-msg.sh 顶部，和 `NOT_READY=75` 并列；common.mjs 不改，daemon.mjs 自己写常量）：
  - `STUCK=76`：文字已打进输入框，没提交。
  - `STUCK_UNSEEN=77`：粘贴后看不到文字（可能被别的东西吃掉，也可能在屏幕外），没按 Enter。
- `left_box` 删除，由 `submitted` 取代。
- 删掉 `deliver` 里 `capture-pane | grep -qE 'agent-msg|Pasted'` 那段。

### 新子命令 `agent-msg.sh submit-left <pane> `（stdin 是消息全文）

守护进程对“卡住的”任务定期调用：
- `read_screen`；`holds text` 为假 → 退出 0（输入框里已没有这条消息：被提交了，或用户处理了）。
- `holds` 为真 → 按一次 Enter 并确认；提交了退出 0，没提交退出 `STUCK`。
- 这条命令从不粘贴，只按 Enter，且只在输入框里是“我们自己的那条消息”时按。用户在别的消息上打字时
  `holds` 为假 → 不会按。用户在我们的消息后面又接着打字的情况：`tail_key` 不在末尾了，也视为假，不按。
  这里用“box_text 以 tail_key 结尾”而不是“包含”。

### check_ready（不变语义）

仍然要求空输入框。卡住期间守护进程不会对这个目标调用 `ready`/`deliver`（见第三部分），所以不再把我们自己的文字
误当成“用户在打字”。

## 第三部分：卡住时的处理（daemon.mjs，研发）

- `deliver` 返回 `STUCK`/`STUCK_UNSEEN` 时，不 `finish`，job 留在队首并记 `job.stuck = { since, detail, tries }`，
  `job.delivering = false`，保存。
- tick 里遇到 `job.stuck` 的 job：每 `STUCK_RETRY_MS = 15000` 调一次 `submit-left`；
  - 退出 0 → `finish(job, "delivered", "submitted after N tries")`，后面的消息照常继续。
  - `STUCK_UNSEEN` 的 job 用 `submit-left` 判断时若输入框为空（`ready` 返回 0）且从未看见文字：
    视为“没打进去”，删 `stuck` 重新正常投递（最多一次，之后按失败处理）。
- 第一次进入 stuck 后过 `STUCK_NOTIFY_MS = 30000` 仍卡住，发一次通知（每个 job 只发一次），对象：
  - 发送者（job.sender，若它是 agent 面板且不是目标本身）；
  - 目标所属团队的领导：目标面板的 `@agent_lead`；若目标就是领导本身或没有团队，则只通知发送者；
    发送者与领导是同一面板时只发一次。
  - 方式：和 team.mjs 的 `tell` 一样走内部 submit，`type: "notice"`，`from: "agent-msg"`，
    `system: "这是 agent-msg 程序自动发出的通知。"`（common.mjs 的 `compose` 改为：`system` 是字符串时用它作末行，
    为 `true` 时仍是原来的 AI中心那句；已有调用不变）；
    正文（中文）：`<成员 label> 的输入框里有消息 #<id> 没有提交（<detail>），它之后的 <n> 条消息在排队。
    处理：在那个面板按回车；面板太小时先 tmux resize-pane -Z -t <pane> 放大再按回车。agent-msg 会继续每 15 秒重试。`
  - 同时 `runScript(job, ["notice", ...])` 给状态栏（有客户端时可见）。
  - 通知本身投递给的面板若也卡住，不再为通知再发通知（`job.system` 的 job 卡住只发状态栏 notice）。
- 卡住超过 `EXPIRE_MS` 仍未解决 → `finish(job, "failed", "stayed in the input box of ...")`，队列继续。
- 守护进程重启时：`delivering` 为真的 job 仍按现有逻辑失败；`stuck` 的 job 保留并继续重试。
- `status` 输出里，卡住的 job 显示 `stuck since <time>: <detail>`。

## 第四部分：无客户端时团队窗口的尺寸（研发）

采用 #250 半成品的思路（/home/hanguangjiang/.local/state/agent-msg/worktrees/dotfiles-cce5443e/team-250-size.mjs，可参考，
需要验证，不要照抄）：

- 新文件 `agents/mcp/agent-msg/size.mjs`：
  - ~~`TEAM_WIDTH = 200`，`TEAM_HEIGHT = 50`~~：由第五部分取代（最近一次客户端窗口大小，默认 194x43）。
  - `fitTeamWindow(tmux, pane)`：pane 的会话 `#{session_attached}` 为 0 时 `resize-window`（尺寸见第五部分），并设窗口选项
    `@agent_msg_fixed_size 1`；有客户端时什么都不做；出错忽略。
  - `followClients(tmux)`：`@agent_msg_fixed_size` 为 1 且会话已有客户端的窗口：`set-option -wu window-size`、
    `set-option -wu @agent_msg_fixed_size`，让它重新跟随客户端。当前显示的窗口 unset 后立即跟随；会话里不在前台的窗口不会，须先 `resize-window -A`
    再 unset（测试 #355 发现）。
  - `followServers(servers)`：节流 3 秒，对每个 tmux 服务器调用 `followClients`，错误忽略。
- `team.mjs`：只在开成员窗口/面板后、`select-layout` 之前调用 `fitTeamWindow`（各一行 + import）；恢复团队开窗口处同理。
- `daemon.mjs`：tick 里调用 `followServers(state.servers)`。
- `agent-msg.sh` 的 `PROGRAM_FILES` 加 `size.mjs`。

## 第五部分：团队窗口的排版（领导 #323 补充，研发）

现状：`team.mjs` 的 `openMembers` 每开一个成员就 `select-layout`，宽度/人数 < 80 时用 `tiled`，3 个成员排成 2+1，
大小不一，无客户端时只有十来行高。

### 规则（领导 #332 确认的做法为准）

- 只排“成员面板”：窗口里 `@agent_msg_sidebar` 为 1 的 AI中心 面板不参与网格，保持在最右、整高、原宽度。
  因此不用 tmux 内置的 `even-horizontal`/`tiled`（它们会把 AI中心 也排进去），而是自己生成等效的 tmux 布局字符串
  （含 tmux 的 16 位校验和）后 `select-layout <字符串>`；没有 AI中心 时，结果与内置布局一致。
- 网格按人数固定（有无客户端都一样），所有成员面板一样大（相差至多 1 格），不会出现 2+1：
  1 人 1×1；2 人、3 人一行并排（= even-horizontal）；4 人 2×2（= tiled）；5 人以上 c = ceil(sqrt(n)) 列，
  若 n 不能被 c 整除则取能整除 n 的、最接近 sqrt(n) 的列数（n 为质数时一行并排）。
- 最小可用尺寸：`MIN_WIDTH = 60`、`MIN_HEIGHT = 20`（面板内容区；复现里 Codex 80x12 已能正常投递，领导手动验证 64x42 可用）。
- 窗口大小（无客户端时）：优先用“最近一次有客户端连着时的窗口大小”，没有记录时默认 `194x43`；再放大到刚好能让
  网格里每个面板 ≥ 最小尺寸（含面板间分隔线和 pane-border-status 标签行）。不写死其他数字。
  - 记录：daemon 的 `followServers`（每 3 秒）对有客户端的会话，读其当前窗口的 `#{window_width}x#{window_height}`，写入
    状态目录的 `window-size.json`（`{ "width": W, "height": H }`，全局一份，最新的覆盖；用 common.mjs 的 `file()`）。
  - `fitTeamWindow(tmux, pane, count)` 读这个文件计算尺寸后 `resize-window -x -y`，设 `@agent_msg_fixed_size 1`。
- 有客户端时：窗口跟随客户端（不改窗口尺寸），网格同上；客户端太小时面板低于最小尺寸也只能如此，但仍大小一致。
- restore（恢复暂停的团队）开的团队窗口走同一个 `openMembers`，规则相同。已经开着的团队窗口不做迁移。

### 何时重排，何时不碰

窗口选项（都在团队窗口上）：
- `@agent_msg_team_window 1`：openMembers 新建的团队窗口。只有带这个标记的窗口会被自动重排。
- `@agent_msg_arranged`：上次排版后的“情境 + 布局”，格式 `<窗口宽>x<窗口高> <按序的面板 id 列表> <window_layout>`。
- `@agent_msg_user_layout 1`：用户手动调整过，之后永不自动重排（成员增减时 openMembers 仍会重排一次，并清除此标记）。

`arrangeTeam(tmux, window, { force })`（size.mjs）：
1. 读窗口尺寸、面板列表、`#{window_layout}`。
2. 若 `force`（openMembers 调用时）→ 排版，记 `@agent_msg_arranged`，清 `@agent_msg_user_layout`，返回。
3. 若有 `@agent_msg_user_layout` → 返回。
4. 情境（尺寸 + 面板列表）与 `@agent_msg_arranged` 相同，但 `window_layout` 不同 → 用户拖过边框：设 `@agent_msg_user_layout 1`，返回。
5. 情境不同（客户端换了尺寸、连上了客户端、AI中心 开关、面板增减）→ 重新排版并记录；情境和布局都相同 → 什么都不做。
6. 面板里有既不是成员（无 `@team_name`）也不是 AI中心 的面板（用户自己分出来的）→ 视同用户调整，设标记返回。

调用点：
- `team.mjs` `openMembers`：开第一个成员前，按总人数调用 `fitTeamWindow(tmux, pane, count)`；每开一个成员后只在需要时
  `select-layout tiled` 腾出空间（防止 split 报“no space”），全部开完后 `arrangeTeam(..., { force: true })` 一次。删掉原来的
  `width / count >= 80` 那行。新窗口设 `@agent_msg_team_window 1`。
- `daemon.mjs` 的 `followServers`（节流 3 秒）：先对已连客户端的固定窗口解除固定（不变），再对每个 `@agent_msg_team_window`
  窗口调用 `arrangeTeam(tmux, window)`（不 force）。客户端尺寸变化最多 3 秒后恢复一致。
- 已知取舍：用户在客户端改尺寸后 3 秒内拖边框，拖动可能被重排覆盖一次；之后再拖就会被识别并保留。

## 接口小结

| 名称 | 位置 | 说明 |
| --- | --- | --- |
| `STUCK=76`、`STUCK_UNSEEN=77` | agent-msg.sh 顶部；daemon.mjs 常量 | deliver / submit-left 的退出码 |
| `agent-msg.sh submit-left <pane>` | agent-msg.sh | stdin 为消息全文；只按 Enter |
| `box_text`、`tail_key`、`holds`、`submitted` | agent-msg.sh | 屏幕判断，供 deliver 和 submit-left 用 |
| `job.stuck = {since, detail, tries, notified}` | queue.json | 卡住状态，重启后保留 |
| `fitTeamWindow(tmux, pane, count)`、`followClients`、`followServers`、`arrangeTeam(tmux, window, {force})`、`MIN_WIDTH=60`、`MIN_HEIGHT=20` | size.mjs | 窗口尺寸与排版 |
| `window-size.json` `{width,height}` | 状态目录 | 最近一次有客户端时的窗口大小，默认 194x43 |
| `@agent_msg_team_window`、`@agent_msg_arranged`、`@agent_msg_user_layout` | tmux 窗口选项 | 排版状态 |
| 环境变量 `AGENT_MSG_STUCK_RETRY`、`AGENT_MSG_STUCK_NOTIFY`（秒） | daemon.mjs | 测试用，缩短等待 |

## 分工（同一文件只有一人改）

- 研发：`agents/mcp/agent-msg/agent-msg.sh`、`daemon.mjs`、`size.mjs`（新）、`team.mjs`（只加 fitTeamWindow 调用）、
  `store.mjs`（如需在 finish/status 中处理 stuck）、`docs/agent-msg.md`。
- 测试：`agents/mcp/agent-msg/tests/` 下全部文件（含 `fake-agent.mjs`、`tests/screens/`、新增脚本）。
- 架构：`docs/delivery-design.md`、检查实现。
- 研发另可改 `common.mjs` 三处：`compose` 的 `system` 字符串、`start()` 环境变量白名单加 `AGENT_MSG_STUCK_RETRY`/
  `AGENT_MSG_STUCK_NOTIFY`、`PROGRAM` 加 `size.mjs`。
- 不碰：`sidebar.mjs`、`tmux/.tmux.conf`、`common.mjs` 其他已有导出的行为。

## 完成标准

- 假 agent（fake-agent.mjs）可模拟：①第一次 Enter 不生效；②Enter 一直不生效；③粘贴后输入框滚到末尾、开头标记看不见；
  ④矮面板。对应测试：①重试后送达，状态 delivered；②发送者和领导各收到一次通知，状态栏 notice，后续消息在卡住解除
  （手动 Enter 或文字被提交）后自动送达；③送达；④30x8、40x10、80x12 下送达。
- 用户在输入框打了别的字时：不粘贴、不按 Enter（已有测试保持通过，新增“卡住期间用户改了输入框”不被按 Enter）。
- 排版：无客户端、有客户端（如 200x50、120x40 的客户端）两种情况下，3 个和 4 个成员面板大小一致（相差 ≤1），
  无客户端时每个面板 ≥60x20，窗口取最近一次客户端窗口大小（无记录 194x43）；restore 开的窗口同样；有 AI中心 面板时它仍在最右整高；用户拖过边框后，等待超过 3 秒不被重排；
  客户端换尺寸后 3 秒内恢复一致。
- 无客户端时开团队窗口：尺寸按第五部分；有客户端时开团队窗口尺寸跟随客户端；客户端连上后固定尺寸解除。
- 真实 Codex/Claude 复现脚本 `tests/real-agents.sh`：没有 codex/claude 命令、未登录或无网络时打印 `SKIP: <原因>` 并退出 0。
- `./bootstrap/tests/syntax.sh`、tests 下 `test.sh`、`sidebar.sh`、`team.sh`、`restore.sh` 及新增脚本全部通过；
  `git diff --check` 无输出；`docs/agent-msg.md` 写明卡住时的行为、通知内容和手动处理办法、无客户端时的窗口尺寸。

## 复现结论

测试于 32d3592 实测（证据 /tmp/deltest.0V8esT/，可能已清理），Codex 0.177.4、Claude 2.1.352，391 字节五行正文，
单窗 30x8/40x10/80x12 和真实三分屏团队窗口（80x24、pane-border-status top、无客户端：39x10/40x10/80x12）：

- Q1 根因一：Codex 在 30x8、40x10、39x10、团队窗口 40x10 下，粘贴后 0.05 秒输入框只显示后半段（光标 x=26，有 ↑），
  `deliver` 在 `grep -qE 'agent-msg|Pasted'` 处 die：没 notice、没按 Enter，之后 `ready` 一直返回 75，后续消息永久排队。
  这就是领导看到的现象。80x12 开头可见，一次 Enter 成功。Claude 各尺寸都把粘贴折成 `[Pasted text #1 +4 lines]`，都成功。
  所以团队窗口的边框行并不是必要条件：只要 Codex 面板高度到 10 行左右就会出问题。
- Q2 Enter 本身没有问题：卡住后补一次 Enter，0.04 秒内清空并收到；等 0.5/1/2 秒再按、`C-m`、放大后按都一样有效；
  两次 Enter 的第二次多余但无害。领导看到的“Working (7s)”：Codex 在工作中收到 Enter 时把消息放进
  “Messages to be submitted after next tool call”，输入框清空，属正常接受。没有证据需要放大或长等。
- Q3 根因二（潜在）：窄面板里消息末尾 6 个字符被折行拆开时，光标行不含完整尾部，旧 `left_box` 在按 Enter 前就返回
  “已提交”。新 `holds` 去掉空白后跨行拼接，解决这一点。
- Q4 `screen_ready` 在各尺寸下对空输入框判断正确；输入框有内容时判为不就绪也正确。

修订：重试等待改为 0.2/1/2 秒，不做临时放大（见第二部分）。

## 实现时确认的改动（研发 #361，架构已认可）

1. `box_text` 找不到边框时，除光标行和上方连续非空行，也取下方连续非空行（遇空行停）：旧版 Codex 输入框占满时光标在第一行。
2. 每次按 Enter 前都重新 `read_screen` + `holds`（`press_enter`），不是我们的就不按：等待期间用户接着打的字不会被提交。
3. 判断用户拖过边框时比较各面板的 `left,top,宽x高`，不比较 `#{window_layout}`：tmux 3.8a 的 window_layout 随当前面板变化，
   会误判。`@agent_msg_arranged` 存的也是这个。
4. `fitTeamWindow` 在第一个成员开出新窗口后立即按总人数调用（之前还没有团队窗口）；加到已有窗口时在开之前调用。
   split 报 no space 时先 `select-layout tiled` 再试一次，全部开完后 `arrangeTeam` 统一排版。
5. 系统通知（`job.system`）卡住时只发状态栏提示；`STUCK_UNSEEN` 的 job 之后输入框为空时重投一次，第二次标为失败；
   发送者还在等回执时立即告诉它“在对方输入框里没提交，不要重发”。

# 任务 #421：AI中心 宽度复原误判为拖动、Claude 的灰色输入建议

## 第六部分：AI中心 宽度变化不算用户拖动（size.mjs，研发）

现象：窗口窄到 AI中心 被挤到 12 列以下再变宽，sidebar.mjs 的 restoreWidth 把它 resize 回 36 列。若 daemon 已按新尺寸
排好并记录，这次复原改变了 AI中心 和相邻成员的宽度，被当成用户拖动，之后该窗口不再自动重排。
只“忽略 AI中心 的宽度”不够：它变宽时相邻成员会同时变窄。

规则（改 `arrangeTeam` 第 4 步）：
- `@agent_msg_arranged` 的布局部分照旧记录全部面板的 `left,top,宽x高`，并能从中取出 AI中心 面板的宽度（例如单独追加
  `sidebar=<宽>` 字段，或按面板 id 找到它那一项，研发定，写进注释）。
- 情境相同、布局不同时：
  - AI中心 宽度与记录不同 → 不是用户拖成员边框（是 restoreWidth 或用户拖了 AI中心 的边框）：按当前 AI中心 宽度重新等分
    成员，并重新记录；不设 `@agent_msg_user_layout`。
  - AI中心 宽度与记录相同（或没有 AI中心）→ 用户拖过成员边框：照旧设 `@agent_msg_user_layout 1`。
- 已知取舍：用户同时拖了 AI中心 边框和成员边框（3 秒内），会被重排一次；之后再拖成员边框仍会被保留。
- 不改 sidebar.mjs。

## 第七部分：灰色输入建议（agent-msg.sh 的屏幕判断，先核实再决定）

Claude Code 在空输入框里用暗淡样式（ESC[2m）显示“输入建议”，例如 `❯ ESC[39m ESC[2mmain 已更新，可以合并了ESC[0m`
（`❯` 后是不换行空格）。capture-pane 纯文本里它和用户输入一样。Codex 的占位符 “Ask Codex to do anything” 也是暗淡的。

先核实（测试）：用真实 Claude 触发建议（或用 `capture-pane -p -e` 的真实画面构造），检查：
- `screen_ready`：靠光标 x=2 判断，建议文字在光标后面。核实有建议时光标是否仍在 x=2，判为 ready。
- `holds`/`box_text`：投递后 Claude 若在空框里显示建议，`holds` 应为假（框不以消息结尾），按“已提交”处理。核实不会因此
  误判、也不会把建议当成我们的消息。
- `in_input_box`、`screen_state`、AI中心 显示的状态（sidebar 用的状态来自 agent-msg.sh）是否受影响。

决定：
- 若全部判断正确：不改实现，只加测试和 `tests/screens/claude-suggestion.ready.txt`，结论记入下文。
- 若有误判：`read_screen` 改用 `capture-pane -p -e`，在 `parse_screen` 里把 ESC[2m 到下一个 SGR 重置（ESC[0m 或 ESC[22m）
  之间的文字换成空格，再去掉其余 ESC 序列；其他函数照旧用纯文本。self-check 保存的画面也用同样处理后的文本。
  研发实现，测试补用例。

测试（测试负责）：fake-agent 能在空输入框后显示暗淡建议（光标在建议之前）；有建议时 `ready` 为就绪、能投递、
投递后不把建议当成我们的消息或用户输入；真实输入仍判为“用户在打字”。

## 第八部分：收到新任务时标记旧计划（领导 #430，研发 + 测试）

现象：领导给组长发新任务后，组长读代码、写设计期间没更新计划，AI中心 一直显示上一个任务的“全部完成”。

### 数据（plans.json，archive.mjs）

- 计划对象新增可选字段 `stale: { since: <毫秒时间>, question: <问题编号> }`。旧步骤保留不删。
- 该团队还没有计划时，建一个 `{ team, now: "", steps: [], updated: <时间>, stale }` 的条目。
- 组长调用 update_team_plan（team.mjs `plan`）整个对象重写，`stale` 随之消失（现有代码已是整写，不需另加清除逻辑，加一行注释说明）。
- `planSummary(plan)`：有 `stale` 时返回 `planning a new task (#<question>) since <n> min; the old plan is out of date`，
  不再报旧步骤的完成数。`steps` 为空时不能除以 0。

### 触发（只对“领导 → 组长”的 question）

- `store.mjs` 的 `finish`：`status === "delivered"`、`job.type === "question"`、本机 job（无 `host`、无 `remote`、无 `via`）时，
  `runScript(job, ["task-arrived", job.sender, job.target, String(job.id)])`，结果忽略。在投递成功（含卡住后提交成功）时触发，
  而不是发送时：组长真正看到任务才算。
- `agent-msg.sh task-arrived <sender> <target> <id>`：目标 `@team_lead` 为 1，且目标的 `@agent_lead` 等于 sender（即发起团队的
  领导）时，执行 `node team.mjs stale <team_id> <id>`；否则什么都不做、退出 0。因此成员之间、组长发给成员、notice、reply、
  AI中心 发的系统通知（sender 为空）都不触发。
- `team.mjs stale <id> <question>`：按上面的“数据”规则写 `stale`，团队名取组长面板的 `@team_name`。

### 暂停与恢复

- 暂停（team.mjs 的 pause）：任务已作废，清除该团队计划的 `stale`（若因此只剩空的 steps 且无旧计划，删掉这个条目）。
- 恢复：不动计划（现有逻辑）。恢复后领导重新派任务时，按触发规则再次标记。

### 显示（sidebar.mjs，最小改动；先 git merge main 拿到界面重设计的最新待命提示再改）

- `planRows` 开头加一个小函数（例如 `planningRows(plan, start, inline)`）：`plan.stale` 时进度行显示
  `📥 planning`（图标按 docs/sidebar-design.md 的规范加进 ICONS；窄面板省略顺序：先省略后面的时间/编号，最后只留图标+planning），
  不显示进度条、`✓ 全部完成` 和当前步骤行。宽面板同样放在团队行上。
- “全队待命，等你派任务”那一行（或合并后它的新写法）在计划 `stale` 时不显示：团队收到了任务，还在规划。
- 点开计划页（buildPlan）：`stale` 时在顶部加一行 `📥 new task #<n>, planning…`，下面仍列旧步骤供参考，标题注明是旧计划。
- 26/36/60 列和 NO_COLOR 下对齐。不改 sidebar.mjs 其他绘制。

### 说明文字

- team.mjs 给组长的简报（“接到任务后先用 update_team_plan 写下计划…”那句）和 mcp.mjs 的 update_team_plan 描述加上：
  收到新任务后第一件事是写计划；在写出之前，AI中心 显示“规划中”。
- docs/agent-msg.md 写明这一行为。

### 分工

- 研发：store.mjs、agent-msg.sh（task-arrived）、team.mjs（stale、pause 清除、简报）、archive.mjs（planSummary）、mcp.mjs（描述）、
  sidebar.mjs（只限上面三处小改）、docs/agent-msg.md。
- 测试：tests/ 下：收到任务→标记；写新计划→清除；notice、reply、成员间消息、组长发给成员的 question 不触发；
  暂停清除、恢复后再派任务再标记；list_agents 的 planSummary；侧边栏 26/36/60 列和 NO_COLOR 下的显示，不出现“全部完成”和待命提示。
- 提交与 #421 两项分开。

## 结论（#421）

第六部分：测试的新用例在 b677e31 上失败（`layout.sh failed: sidebar restoration marked as a manual resize`），研发新代码上通过。

第七部分核实（测试 #433，证据 /tmp/suggest.kBmIDd/，可能已清理）：真实 Claude 一轮对话后显示暗淡建议，光标仍在 x=2；
Codex 的暗淡占位符同样光标在 x=2。
- `screen_ready`、`in_input_box`、`check_ready`、`screen_state`、`agent-msg list` 和 AI中心 的状态：有建议时都判为 ready，正确；
  从建议状态投递成功，提交后建议再现也不影响；真实输入仍判为 busy（ready=75）。
- 一个边界误判：`box_text` 含完整建议，`holds` 只看结尾；若消息末尾恰好与建议相同，空输入框会被当成“还有我们的消息”，
  `press_enter`/`submit_left` 可能在空框按 Enter（`submitted` 有 `screen_ready` 短路，不受影响）。
- NO_COLOR=1 时 Claude 的建议和提示完全没有颜色，所以“按暗淡样式排除”在那时不可靠，不采用。

决定：`holds` 开头加 `screen_ready && return 1`——光标在提示符后第 2 列就是空输入框，后面显示的只可能是建议或占位符，
不是任何输入。我们的消息在框里时光标在消息末尾（Claude 折成 `[Pasted …]` 时在它后面），不会是 x=2。
不改 `read_screen`、不用 `capture-pane -e`。测试加：fake-agent 的暗淡建议模式（含建议恰好等于消息尾部的情况）、
`tests/screens/claude-suggestion.ready.txt`。

实现（#421）：6058f52（size.mjs：`@agent_msg_arranged` 记为 `<情境> sidebar=<宽|-> <布局>`；另外窗口尺寸变化时，若成员仍有空间，
AI中心 恢复到变化前记录的宽度，架构认可）、e1e81fe（holds 空框返回假）；测试 94ecb86（两条新用例在 b677e31 上先失败）。

实现（#430 数据与触发）：ba2827a。与设计的出入（架构认可）：`team.mjs stale <id> <question> <组长 pane>` 多一个参数，用来在还没有
计划时读 `@team_name`。

# 任务 #494：空闲但后台有命令在跑（bg）

现象：Claude 一轮结束、停在提示符上，但后台还有命令（如一轮测试）。屏幕线索：
- 回复结束行：`✻ Brewed for 12s · done 上午11:28 · 1 shell still running`
- 底部状态栏：`⏵⏵ auto mode on · install gh for PR status · 1 shell · ↓ to manage`
agent-msg.sh 判为 ready，AI中心 显示 idle、“全队待命”，误导用户。Codex 的 `Waiting for background terminal (… • esc to interrupt)`
已判为 working（待核实其他写法）。

## 第一步：核实真实屏幕（测试，已完成：#506，证据 /tmp/bg495.CqccnT/，Claude 2.1.352、Codex 0.177.4）

私有 tmux、临时目录，用真实 Claude 和 Codex 让后台命令跑起来（例如让它在后台 `sleep 120`），录 `capture-pane -p` 和 `-e`：
- Claude：两处文字的准确写法（单复数 `shell`/`shells`、`N shells still running`）、在 30/40/80 列下状态栏是否被截断、
  后台命令结束后两处是否消失或更新（结束行是快照，可能不更新）、光标位置（应仍是 x=2，screen_ready 为真）。
- Codex：后台终端在空闲提示符时的所有写法（`Waiting for background terminal`、`Background terminal running` 等），现有
  `screen_working` 是否已覆盖。
- 对话正文里出现 “1 shell still running” 时不能误判：线索只在状态区域。

核实结果（测试 #845、#848，证据 /tmp/browse842.70C4J8/，Claude 2.1.352、Codex 0.177.4；四种界面都是光标隐藏、pane_in_mode=0）：

| 界面 | 进入 | 最后一个非空行（80 → 40 列） | 退出键 | 不能按 |
| --- | --- | --- | --- | --- |
| Codex 活动查看（%34 那种） | 有工具活动组时 F4，Enter 展开/折叠 | `↑ previous · ↓ next · enter expand\|collapse · esc back`；40 列丢掉 `↑ previous · `，30 列只剩 `enter expand\|collapse · esc back` | Escape（回到 x=2，不中断工作） | Enter（展开/折叠） |
| Codex 回溯浏览 | 空输入框 Esc 两次 | `Browsing · ↑↓/jk scroll · ←→/hl prompts · ^t details · ↵ rewind · esc back`；40 列 `Browsing · ↵ rewind · esc back` | Escape | Enter（rewind） |
| Codex 记录视图 | Ctrl+T | `q close · f3 find · esc browse prompts` | q | Escape（会进回溯浏览） |
| Claude 详细记录 | Ctrl+O | `Showing detailed transcript · ctrl+o to toggle · …`；40 列 `Showing detailed transcript · …verbose`；工作中前面加 `working · ` | C-o（工作中按也不打断） | — |

Codex 活动查看上方的 `New activity · ↓ Back to bottom · esc` 在退出后仍在（底部变成 `enter/esc latest`），不能作为线索。
%34 被判 working 的原因：浏览界面里 Codex 标题仍以转圈字符开头。
另：隔离的新配置下，Claude 空输入框也可能隐藏光标而被判 busy（测试环境现象，与本任务无关，记入没解决的问题）。

## 第二步：判断（agent-msg.sh，研发）

- 新函数 `screen_background`（在 `read_screen` 之后用）：设全局 `BG`（后台命令个数，0 表示没有），有后台命令时返回 0。
  “边框上方”指光标行上方最近一条含 `────` 的行（输入框上边框）之前的内容。规则（以测试 #506 的真实屏幕为准）：
  1. Claude 状态栏：只看 `BELOW`，匹配 `(^|· )([0-9]+) shells?( ·|$)`。40 列时末尾被截成 `↓ to ma…`、30 列截到 `1 shell`，数字都在。
     状态栏实时，优先。
  2. Claude 结束行（矮面板没有状态栏，30x8、40x10 实测如此；结束行会折成 2–3 行）：取上边框之前最后一段连续非空行
     （跳过空行，相邻行合并、行间去掉缩进），整段匹配 `^✻ .* · ([0-9]+) shells? still running$`。实测命令结束后这一行会更新、
     去掉后缀，不会过期。
  3. Codex：上边框之前最后一个非空行，匹配 `^ +([0-9]+) background terminals? r`（窄面板会截成 `… runni`、`/ps t`）。
     Codex 在 Working 时同一句跟在 `• Working (… • esc to interrupt) · …` 后面，那时 `screen_working` 已为真，working 优先。
  只看这几个位置：对话正文里原样出现这些字样时（实测两款都会），下面另有完成行或别的内容，不会是“边框上方最后一段”。
  不处理 `Waiting for background terminal`（实测没出现，且带转圈时标题已判 working）。
- `judge_screen`：`busy` → `ready`（screen_ready）→ 若 ready 且 `screen_background` → `STATE=bg` → `working` 覆盖。
- `agent-msg list` 的状态列：bg 时打印 `bg:<N>`（一个词，不含空格）。mcp.mjs 的 list_agents 描述加上
  `bg: idle at its prompt while N background commands run; it takes messages`。
- 投递不变：`check_ready` 只看 `screen_ready`，bg 的成员照常能收消息；daemon 的排队逻辑不需要改（核对并在测试中断言）。
- self-check 不受影响（空闲画面没有后台命令）。

## 第三步：显示（sidebar.mjs，研发，最小改动）

- ICONS 表加 `background`（图标按 docs/sidebar-design.md 规范选，与 idle、work、wait 区分），`states` 加
  `bg: [<色>, ICONS.background, <色>, "bg"]`；解析 list 时把 `bg:N` 拆成状态 `bg` 和个数 N，成员行显示 `bg` 和个数（窄面板
  先省略个数）。26/36/60 列和 NO_COLOR 下对齐。
- 团队待命提示：现有逻辑是“所有成员 ready 才显示”，bg 不是 ready，自然不显示；只核对，不另写。

## 第四步：测试（测试）

fake-agent 模拟：回复结束行带 `1 shell still running`、状态栏带 `1 shell`、两者都带、只有正文里出现这几个字；断言状态为
bg（或 ready）、能投递、待命提示不显示、26/36/60 列和 NO_COLOR 下的显示、后台结束后回到 idle。tests/screens 加真实画面
（`claude-background.bg.txt` 等；self-check 的画面测试若按文件名中的状态断言，同步支持 bg）。docs/agent-msg.md 写明新状态。

## 分工

研发：agent-msg.sh、mcp.mjs、sidebar.mjs（上述两处）、docs/agent-msg.md。测试：tests/。单独提交、单独回复。

# 任务 #498-B：测试由测试成员跑（团队简报规则）

规则（写进简报和专家说明，原文可微调，意思不变）：
1. 团队里有负责测试的成员时，跑测试（全套、real-agents.sh、重复跑查偶发）和整理每个测试的最后一行、退出码都交给它；
   架构/组长只看结果、做决定、汇报，不自己占着时间等测试。
2. 研发改完后，由测试成员在最终提交上重跑，不由架构代跑；测试成员给结果时注明跑在哪个提交上。
3. 只有团队没有测试成员，或测试成员不可用（暂停、卡住）时，架构/组长才自己跑，并在汇报里说明原因。
4. 同一台机器上可以同时跑多套测试（用户决定不要测试锁，领导 #719/#726）。机器忙时可能出偶发失败：失败先在空闲时重跑 3 次确认，
   3 次都过记“偶发”，再下结论。

（#886 起：团队只跑相关测试，全套测试只在集成合并后跑一次，见 docs/agent-msg.md）

位置（研发，改动要小）：
- team.mjs `briefing`：组长分支加一条（规则 1–3，并提醒派测试时说明“在哪个提交上跑、贴最后一行和退出码”）；成员分支加一条
  “如果你负责测试：在组长指定的最终提交上跑，结果注明提交号、每个测试的最后一行和退出码；同时跑多套测试时失败先在空闲时重跑 3 次确认，3 次都过记偶发（规则 4）”。
  这两条对所有团队生效（不按角色名判断，因为成员没有“测试”标记）。
- agents/experts/架构/instructions.md、agents/experts/组长/instructions.md：各加规则 1–3 的一两句。
- docs/agent-msg.md 团队说明一节：写明这四条。
测试（测试）：在现有检查简报文字的地方（repo.sh 的 `expect "briefing"` 一带，或 team.sh 已有的简报检查）加断言：组长简报含规则要点
（例如“交给测试成员”），成员简报含“注明提交”。不新开重的测试。
提交：与 #494 分开。

实现（#494）：5a78de3。与设计的出入（架构认可）：Codex 一条匹配“上边框之前最后一段连续非空行的第一行”，而不是最后一个
非空行——假 agent 在窄面板会把 `…/stop to cl` 折成两行；真实 Codex 截断不折行，两种写法结果相同；正文里的同样字样下面另有
完成行，不会落在最后一段。显示：ICONS.background = 🌀，成员行右侧 `bg N`，窄面板先省个数。
#498-B 实现：e967dc4。

# 任务 #835：成员停在记录浏览界面，消息过期没人知道

现象（真实发生）：集成团队的 Codex 测试成员 %34 从 15:33 起停在 Codex 的记录浏览界面，底部是
`↑ previous · ↓ next · enter collapse · esc back`，上面有 `New activity · ↓ Back to bottom · esc`。之后发给它的 #793、#798、#823、
#833 每条排队 30 分钟后以 `the agent never had an empty input box` 过期，前后 3 个多小时。问题：
1. 过期时发送者和 AI中心 都没有明显提示，组长一直以为“对方在忙、消息在排队”。
2. 这种界面按一次 Esc 就能回到输入框，但程序没认出来，状态也不对。

不做：不改 30 分钟的过期时间；不改正常 ready / working / bg 的判断；不处理权限确认框（另有 prompts.mjs 和 ❓ 等待）。

## 第一步：核实真实屏幕（测试，先做，研发按结果写规则）

私有 tmux、临时目录，真实 Codex 0.177.4 和 Claude 2.1.x，录 `capture-pane -p`、光标位置和 `pane_in_mode`：
- Codex：进入记录浏览界面的按键（Ctrl+T 记录视图，以及在输入框为空时按 Esc/↑ 进入的“编辑上一条”回溯界面，若存在），
  底部的准确文字；有新输出时上方的 `New activity …` 行；80/60/40 列时是否截断或折行；按 Esc 后是否回到空输入框；
  浏览界面里按 Esc 会不会有别的效果（例如中断任务、选中一条去编辑）。
- Claude：Ctrl+O 详细记录视图（以及其他只读视图，如有）的底部文字；退出它的按键（Esc 还是 Ctrl+O）；Esc 在 Claude 正在工作时会
  中断任务——所以必须确认浏览界面里确实没有在工作的标记，或者改按它底部写明的退出键。
- 两款在浏览界面时光标是否隐藏、`screen_ready` 是什么结果、现在的 `judge_screen` 判成什么（%34 被判 working，要知道是标题转圈
  还是别的原因）。
- 正文里出现这些字样时不能误判：线索只在屏幕最下面几行。
真实画面存进 tests/screens/（如 `codex-browse.browsing.txt`、`claude-transcript.browsing.txt`），结果和证据目录回给架构。

## 第二步：判断（agent-msg.sh，研发）

- 新函数 `screen_browsing`（在 `read_screen` 之后用）：屏幕最后 3 个非空行里出现第一步核实的页脚时返回 0，并设全局
  `LEAVE_KEY` 为页脚里写明的退出键（Codex `esc back` → `Escape`；Claude 按核实结果，例如 `ctrl+o to toggle` → `C-o`）。规则：
  1. 页脚必须是该界面特有的整段写法（例如 Codex 同时有 `↑ previous` 和 `esc back`），不靠单个词。
  2. `screen_ready` 为假（光标隐藏或不在 x=2）。不能要求屏幕上没有 `›` 行：Codex 的活动查看界面下面仍显示输入框那一行，只是光标隐藏。
  3. 认不出退出键时 `LEAVE_KEY` 为空：仍判 browsing，但不自动按键。
- `judge_screen`：`browsing` 优先于 `working`、`bg`、`busy`（浏览界面盖住了输入框，消息投不进去，这是用户最需要知道的）。
  `agent-msg list` 状态列打印 `browsing`；mcp.mjs 的 list_agents 描述加
  `browsing: shows a read-only view of the conversation, such as Codex's transcript; it takes no messages until it leaves it`。
- 收不到的原因：`check_ready` 返回 NOT_READY 时在 stdout 打印一行 `not-ready <原因>`，原因取一个词：
  `browsing`（浏览界面）、`asks`（`screen_asks` 为真：确认框或菜单）、`typed`（输入框里有字）、`busy`（其他）、`ssh`（ssh 面板不在输入框）。
  daemon 只认这一行，其余输出照旧。
- 新子命令 `agent-msg leave-browse <pane>`（daemon 用）：重新读屏，仍是 browsing 且 `LEAVE_KEY` 非空时按一次该键，等最多 2 秒，
  不再是 browsing 返回 0，否则返回 1。不重复按，不按其他键。

## 第三步：daemon（daemon.mjs，研发）

- job 上记 `blocked = { reason, since, notified, pressed }`：NOT_READY 时更新 reason；reason 变了 since 重算；投递成功或变成 stuck 时清掉。
- 通知（和现有 `tellStuck` 同一套：发给发送者和目标所在团队的组长，各一次，经队列；system 通知不再触发通知）：
  - 原因是 `browsing` 持续满 `BLOCK_NOTIFY_MS`（2 分钟）：
    `<成员>（<面板>）停在 <Codex 的记录浏览界面 | Claude 的详细记录视图>，收不到消息；消息 #<n> 和之后 <k> 条在排队。
    处理：在那个面板按 <Esc | Ctrl+O> 回到输入框。` 若会自动按键，再加一句“若 5 分钟内没人操作那个面板，agent-msg 会替你按一次”。
  - 原因是 `asks` 持续满 2 分钟：同样通知，“停在确认框/菜单上，需要用户在那个面板里选”（不自动按任何键）。
  - 过期（`expired`）时总是通知发送者和组长（上面通知过也要发，因为这是“消息没送到”的结果）：
    `消息 #<n> 发给 <成员> 已过期没有送到：它 <原因的中文说明> 已有 <分钟> 分钟。请处理那个面板后重发。` 原因 busy 时说
    “一直没有空的输入框（可能一直在忙）”。`finish` 的 detail 也换成带原因的写法（如 `the agent stayed in a read-only view for 30 min`）。
- 自动按退出键——权衡与决定：
  - 好处：只读浏览界面里按页脚写明的退出键，只是回到输入框，不会丢东西；不按的话，没人看着时消息全部过期。
  - 风险：误判时按 Esc 会中断正在工作的 Claude，或让 Codex 进入“编辑上一条”；用户正在看记录时被踢出去。
  - 决定：做，但只在同时满足时按一次：（1）连续判为 browsing 满 `BROWSE_PRESS_MS`（5 分钟），中间至少两次读屏都是；
    （2）`LEAVE_KEY` 来自页脚原文；（3）没有人在操作那个面板：显示着这个面板的 tmux 客户端里，`client_activity` 都早于 5 分钟前
    （没有客户端显示它也算没人操作）；（4）这条 job 还没按过（`pressed`）。按后立即重新判断：回到 ready 就照常投递；
    仍是 browsing 就不再按，只通知。每次自动按键记事件 `kind: "left-browse"`（复用 store.event），通知里写明“已自动按了一次 <键>”。
  - 设置页加开关“自动离开浏览界面”（默认开，存 settings 的 `leaveBrowse`）；关掉时只通知不按。
  - 输入框里有没有字在浏览界面看不到：回到输入框后由 `screen_ready` 判断，有字就是 typed，不会把消息打进去。
- 收不到消息的标记：queue.json 加 `undeliverable: { <面板>: { reason, since, ids } }`。job 的 blocked 满 2 分钟或过期时写入；
  这个面板下一次投递成功、或它的状态不再是 browsing/asks 且没有排队的消息时删掉。
- 常量放 common.mjs：`BLOCK_NOTIFY_MS`（环境变量 `AGENT_MSG_BLOCK_NOTIFY`，秒）、`BROWSE_PRESS_MS`（`AGENT_MSG_BROWSE_PRESS`）、
  `USER_IDLE_MS`（`AGENT_MSG_USER_IDLE`），测试用小值。

## 第四步：显示（sidebar.mjs，研发，最小改动）

- ICONS 加 `browsing`（📖，先 grep 确认没被占用）；`states` 加 `browsing: ["bad", ICONS.browsing, "bad", "browse"]`。
- 成员行：`undeliverable` 里有这个面板时，右侧显示 `收不到 · <原因>`（窄面板只留 `收不到`），用 bad 色；NO_COLOR 下靠文字。
- 团队标题行：有成员收不到消息时加一个 ⛔ 计数（窄面板可省）；不新增卡片，消息页里过期的 ⌛ 行照旧。
- 设置页加“自动离开浏览界面”开关（和现有开关同样写法）。26/36/60 列和 NO_COLOR 对齐。

## 第五步：测试（测试）

- fake agent 加浏览模式：按 Ctrl+T（或测试用的特殊键）进入，画面最后一行是核实过的 Codex 页脚，再按 Esc 回到空输入框；
  另一种模拟 Claude 详细记录视图，退出键按核实结果。
- 新测试 `tests/browse.sh`（或并入 delivery.sh；只改 tests/）：
  1. 停在浏览界面 → `agent-msg list` 为 browsing；发消息排队；`AGENT_MSG_BLOCK_NOTIFY` 后发送者和组长各收到一次带“按 Esc”的通知；
     侧边栏成员行有“收不到”。
  2. 有客户端在那个面板上活动 → 不按键；活动停止满 `AGENT_MSG_USER_IDLE`、browsing 满 `AGENT_MSG_BROWSE_PRESS` → 只按一次
     Esc，消息随后送达，标记消失，事件有 left-browse。
  3. 设置关掉自动离开 → 只通知不按；`AGENT_MSG_EXPIRE` 设小 → 过期，发送者和组长收到过期通知（带原因），标记保留到下次送达。
  4. 确认框（asks）→ 通知“需要用户选”，不按任何键。
  5. 正文里出现页脚字样但下面还有输入框 → 不判 browsing。
  6. 这个测试在旧代码（039abd8）上失败（至少第 1 条），在新代码上通过；把旧代码上的失败输出附在回复里。
- tests/screens 加第一步的真实画面，按文件名断言 browsing。
- real-agents.sh：真实 Codex 进入浏览界面后判为 browsing，按 Esc 后回到 ready（若第一步证明可行、不联网）。

## 分工

- 测试：第一步核实（先做），然后第五步，只改 tests/。
- 研发：agent-msg.sh、common.mjs、daemon.mjs、mcp.mjs、sidebar.mjs（上述几处）、docs/agent-msg.md（新状态、通知、开关）。
- 完成标准：test.sh、sidebar.sh、team.sh、delivery.sh、waiting.sh、real-agents.sh 和新测试在最终提交上通过；git diff --check 无输出。

实现（#835）：f407632。与设计的出入（架构认可）：
- `not-ready` 的原因在 browsing 时多带两个词：`not-ready browsing <claude|codex> <键>`（键可能为空），daemon 靠它写界面名称和该按的键；其余原因仍是一个词。
  `typed` 的条件是光标在提示符后 x>2 且后面有字（Codex 空框里有灰色占位文字）。
- 一条消息过期后，`blocked` 转给同一面板的下一条：不重复发“停在”的通知、计时不从头算、也不会第二次自动按键。
- `undeliverable` 的键是 job.key（`<tmux> <面板>`，不同 tmux 服务器的面板号会重复）；没有排队时每 10 秒重新读屏，不再是 browsing/asks 就删。
- 设置：common.mjs 的 `settingsFile`/`readSettings` 是唯一读写入口（daemon、侧边栏设置页、prompts.mjs 共用），daemon 启动时带上
  XDG_CONFIG_HOME（测试 #855 发现关掉开关后仍按键，就是读错了文件）。
- 显示：📖 browse 状态；成员行「收不到 · 浏览界面|确认框」，窄面板只留「收不到」；团队行 ⛔N；设置页「📖 自动离开浏览界面」On/Off。

# 任务 #1093：Codex 卡在“权限审核”（Reviewing approval request）

现象（今天真实发生两次）：auto 模式下，Codex 执行命令前先让模型审核。状态行是
`• Reviewing approval request (27m 06s • esc to interrupt)`，下面可能有 `└ /usr/bin/zsh -lc '<命令>…'`。集成验证和 repo隔离 的测试成员分别卡了
24 分钟和 27 分钟。期间 agent-msg 判成 working（`screen_working` 只看 `esc to interrupt` 和 Working 行），没有提醒任何人，组长以为它在跑测试。

不做：
- 不自动按 Esc（会打断整轮工作）。
- 不改 ready、working、bg、browsing 的判断，也不改 #835 的 blocked 通知。
- 不改 30 分钟的过期时间。
- reviewing 不是确认框（不需要用户回答），也不是浏览界面。

## 第一步：核实画面（测试，先做；研发同时按下面的约定写，核实后有出入由架构改设计）

私有 tmux、临时目录，录 `capture-pane -p` 加 `SCREEN_FORMAT` 那一行（同 tests/screens 的格式）。

Codex 0.177.4：
1. 尽量用真实 Codex 复现 auto 模式的权限审核：approval 设为由模型审核，让它执行一条需要审批的命令。限时 20 分钟。
2. 复现不了，就按领导给的原文构造画面，并在回复里说明。构造的画面要基于真实的 Codex 工作画面（tests/screens/codex-*.working.txt），只把状态行换掉。
3. 要录的画面：80 列有命令行、40 列（状态行是否折行、`└` 行是否截断）、没有 `└` 行、计时少于 1 分钟（`(45s • esc to interrupt)`）和超过 1 小时（`(1h 02m 03s • …)`，后者照推断构造）。
4. 确认审核期间输入框是否还在、光标在不在 x=2、标题是否转圈。这些决定它现在被判成什么。

Claude 2.1.352：
- auto 模式下有没有类似“自动审核/安全检查”长时间运行的状态行。二进制里有字符串 `Waiting for the safety check`，请确认它是否显示在界面上、显示在哪一行、带不带计时。
- 能用真实 Claude 在私有 tmux 里以 `--permission-mode auto` 复现就录下画面；看不到就说明怎么试的。限时 20 分钟。
- 有的话，研发把它加进下面的表；没有就在 docs/agent-msg.md 写明“Claude 没有这种状态”。

## 第二步：判断（agent-msg.sh，研发）

- 新函数 `screen_reviewing`，在 `read_screen` 之后用。它找 ABOVE 中最后一个以 `• ` 或 `◦ ` 开头的行。Codex 的消息和状态行都以它开头，状态行在最下面。
  - 这一行匹配 `^[•◦] Reviewing approval request \(` 且含 `esc to interrupt)` 时，返回 0，并设：
    - `REVIEW_SECS`：括号里的 `1h 02m 03s`、`27m 06s`、`45s` 换算成秒。
    - `REVIEW_CMD`：紧跟其后的 `└ ` 行，去掉缩进和 `└ `；再去掉开头的 `<shell> -lc ` 及包住命令的一层引号，只保留一行，截到 80 字符，超出加 `…`。没有就为空。
  - 窄面板不折行，而是直接截断加 `…`（第一步实测，真实 Codex 0.177.4，经本地模拟 API 触发；#1111）：
    - 40 列：`◦ Reviewing approval request (12s • esc…`、`  └ /usr/bin/zsh -lc 'touch review-…`；
    - 30 列：`◦ Reviewing approval request …`，没有计时。
    所以匹配规则改为：该行以 `[•◦] Reviewing approval request` 开头，后面只能是下面两种之一，不再要求有 `esc to interrupt)`：
    - ` (` 紧跟计时（数字加 h、m 或 s，如 `12s`、`1m 00s`、`1h 02m`）；
    - ` …` 或 `…`，并且到此行尾（30 列的样子）。
    行尾直接结束、或括号里不是计时（如 `(for this task)`）的，都不算。这样正文里的同一句话不会被误判（#1124）。
    计时读得出（截断时也要读出括号里完整的时间部分）就设 `REVIEW_SECS`，读不出就设为空。
    命令被截断时保留 `…`；去引号时只去开头那一个，没有结尾的引号也行。
  - 审核期间输入框还在，光标 x=2，标题转圈。所以现在它被判成 working，投递也会往输入框里打字，这正是要改的地方。
  - 写成和 `BROWSE_VIEWS` 一样的表 `REVIEW_LINES`（模式和说明），方便以后加 Claude 的写法。
- `judge_screen` 的顺序：ready → bg → working → **reviewing** → browsing。reviewing 优先于 working，浏览界面仍优先于 reviewing。
- `agent-msg list` 的状态列打印 `reviewing:<时长>`，时长是 `45s`、`5m`、`1h2m` 这种短写（sidebar 已经会按 `:` 拆开，和 `bg:N` 一样）。有命令时，下面多一行 `        reviewing: <命令>`。
- mcp.mjs 里 list_agents 的描述加上：`reviewing:<time>: Codex has waited that long for the review of a command it wants to run; it takes no messages meanwhile, and only pressing Esc in its pane ends it early`。
- 投递：`check_ready` 在 `screen_reviewing` 为真时一律返回 NOT_READY，并打印 `not-ready reviewing`，即使输入框是空的也不打字。`not_ready_reason` 也加上 `reviewing`。
- 新子命令 `agent-msg reviewing`（daemon 用，只看当前 tmux 服务器）：对每个 agent 面板读屏，reviewing 的每个打印一行 `<面板>\t<秒>\t<命令>`，不是的不打印。判断只在 bash 里写一份，JS 不再解析画面。

## 第三步：通知（新模块 reviewing.mjs；daemon.mjs 只加启动和过期文字，研发）

- `watchReviewing({ state, event }, submit)`：daemon 启动时调用一次。每 `REVIEW_TICK_MS`（10 秒，测试可用环境变量 `AGENT_MSG_REVIEW_TICK` 改，单位秒）对 `state.servers` 每个服务器跑一次 `agent-msg reviewing`（带 `TMUX` 环境变量，同 prompts.mjs 的 tmuxAt）。
- 记录存 `reviewing.json`：`[{ tmux, pane, since, secs, command, notified, misses }]`。`since = now − secs*1000`，以屏幕上的计时为准，daemon 重启也不会重算。
  - 同一面板 secs 变小（新一次审核）：换一条新记录。secs 读不出（窄面板）时**不当作 0**：已有记录就沿用它的 since；没有记录就以第一次看到的时间作为 since。
  - `agent-msg reviewing` 读不出计时时，秒数那一列打印 `-`；`list` 的状态列只打印 `reviewing`，不带时长。
  - 连续 2 次扫描都不是 reviewing（`misses`≥2）才删记录，防止状态行闪烁时重复通知。
- 阈值 `reviewNotifyMs()`：
  - 环境变量 `AGENT_MSG_REVIEW_NOTIFY`（秒）优先。
  - 否则取 settings 的 `reviewNotify`（分钟），默认 5；为 0 表示关闭通知，但状态照样显示。
- secs 达到阈值且 `notified` 为空时，通知一次，然后记 `notified = now` 和事件 `{ kind: "reviewing", pane, ref: "<面板> <since>", value: <命令> }`：
  - 收件人：
    1. 该面板的组长（`@agent_lead`）；
    2. `state.questions` 里发给它、已送达、未回答、未被取代的问题的发送者；
    3. `state.jobs` 里发给它、还在排队的消息的发送者。
    只取本服务器的面板，去重，不发给它自己；没有组长也没有等它的人时不发。
  - 发法和 prompts.mjs 相同：`submit({ type: "notice", system: true, from: "AI中心", … })`。
  - 正文：
    ```
    「<团队>」的成员「<名字>」（<面板>）卡在 Codex 的权限审核（Reviewing approval request）已 <N> 分钟，这期间收不到消息，发给它的消息会继续排队。
    被审核的命令：<命令，没有就写“屏幕上没有显示”>
    建议：请用户在那个面板按 Esc 中断，再让它重跑，或者把命令拆小；也可以由组长自己跑这条命令，并在汇报里说明。agent-msg 不会替它按 Esc。
    ```
    不在团队里的成员，开头写“成员「<名字>」”。
- 过期：daemon.mjs 的两张原因表各加 reviewing：
  - 中文：`卡在 Codex 的权限审核里`；
  - detail：`the agent was reviewing an approval request for <m> min`。
  - 不加进 `BLOCKING`，所以 #835 的“停在”通知不会和这里的通知重复。
- 给侧边栏用：导出 `reviewingNow(server)`，返回 `Map(面板 → { since, notified })`，读 reviewing.json。
- `PROGRAM_FILES`（agent-msg.sh）要加上 `reviewing.mjs`。

## 第四步：显示（sidebar.mjs 最小改动；界面文字按英文化原则用简短英文）

- `ICONS.reviewing = "🛂"`（先 grep 确认没被占用），`states.reviewing = ["wait", ICONS.reviewing, "wait", "reviewing"]`。成员行因此显示 `🛂 reviewing 5m`。
- `reviewingNow(server)` 里已通知（超过阈值）的面板：成员行 `base: "alert"`，右侧文字用 bad 色。屏幕不再是 reviewing 时这一行自然恢复，记录也随之删除。
- 设置页紧挨“自动离开浏览界面”加一行 `🛂 Review alert`，选项 `2m` `5m` `10m` `15m` `off`，默认 `5m`，存 `reviewNotify`（分钟，off 存 0）。写法照抄现有的 choices。
- 不加新卡片、新页面；26、36、60 列和 NO_COLOR 下都要对齐。

## 第五步：测试（测试，只改 tests/）

- tests/screens 加第一步的画面，文件名后缀 `.reviewing.txt`，现有的按文件名断言的测试自动覆盖。另加两张反例：
  - 对话正文里有这句话、但下面是正常 Working 状态行的画面（`.working.txt`）；
  - 审核结束后回到空输入框的画面（`.ready.txt`）。
- fake-agent 加 reviewing 模式：显示带计时的状态行和 `└` 命令行，起始时长可以设定（例如从 4m58s 开始），测试结束后可以切回空输入框。它要记下收到的按键，用来证明没有人按 Esc。
- 新测试 `tests/reviewing.sh`（或并入 browse.sh）：
  1. `agent-msg list` 显示 `reviewing:5m`（或相应时长）和 `reviewing: <命令>` 行；list_agents 同样。
  2. 给它发消息：消息排队，不往输入框打字（fake-agent 没收到任何字符）。
  3. 阈值设小（`AGENT_MSG_REVIEW_NOTIFY`、`AGENT_MSG_REVIEW_TICK`）：组长和等它回复的发送者各收到一次通知，正文含成员、分钟、命令和建议；再等几轮也不重复。
  4. 侧边栏成员行显示 `reviewing` 且标红。设置页改成 off 后不再通知，但状态照样显示。
  5. 恢复（回到空输入框）：标记清掉，reviewing.json 里删掉，排队的消息随后送达；全程没有按过 Esc。
  6. 和 Working 区分：普通 `• Working (… esc to interrupt)` 仍判 working，不通知。
  7. 在旧代码（851f330）上失败，把失败输出附在回复里。
- 只跑相关测试：browse.sh、waiting.sh、delivery.sh、test.sh、sidebar.sh、syntax.sh、新测试和 `git diff --check`。因为改了 check_ready（投递），最后再跑一次 real-agents.sh。

## 分工

- 测试：先做第一步，然后做第五步，只改 `agents/mcp/agent-msg/tests/`。
- 研发：agent-msg.sh、新的 reviewing.mjs、daemon.mjs（启动和过期文字）、mcp.mjs、sidebar.mjs（上面几处），以及 docs/agent-msg.md（reviewing 状态、通知、设置项，Claude 是否有类似状态）。
- 完成标准：上面的测试在最终提交上通过，`git diff --check` 无输出，测试先在旧代码上失败。做完由架构向「集成验证」登记，写明分支、提交、改动、跑过的测试和最后一行，并回复领导。

实现（#1093）：cfbcdd1（研发），测试 b297c5c。与设计的出入（架构认可）：
- common.mjs 多改了两处：daemon 的环境变量保留列表加了 `AGENT_MSG_REVIEW_NOTIFY`、`AGENT_MSG_REVIEW_TICK`；`watchProgram` 加了 reviewing.mjs，这个文件更新后 daemon 会重启。
- 通知末尾写“这是 agent-msg 程序自动发出的通知。”，不写 `system: true` 默认的“用户在 AI中心里的操作”，因为这不是用户的操作。时长不到 1 分钟时写“N 秒”，只在测试用的短阈值下出现。
- 收件人里跳过来自其他机器的排队消息（`job.host`），也跳过查不到名字的面板。
- 设置页的说明是英文：开时 `Tells the lead when Codex waits this long for a review`，off 时 `Only shows the state, tells nobody`。侧边栏遇到 2、5、10、15、0 以外的值时按 5 显示。
- 侧边栏在 26 列只显示 `reviewing`，不带时长，和 bg 的处理一样。
- Claude 2.1.352：auto 模式的安全检查在服务端，离线时弹出确认框，没有带计时的状态行；字符串 `Waiting for the safety check` 没在界面上见过，所以不识别（docs/agent-msg.md 有说明）。

# 任务 #1414：让 Codex 成员的测试在沙箱里直接跑，不触发审核

## 背景和根因（领导查到的证据，只读）
- 集成验证的 Codex 测试成员卡 15 分钟：会话 `~/.codex/sessions/2026/12/18/rollout-2026-12-18T09-16-13-01a286b8-….jsonl` 第 4300–4384 行，命令带 `sandbox_permissions:'require_escalated'`，交给 codex-auto-review 审核（19:56:41 → 20:11:24）。
- 原因：`--approve-for-me` 用 workspace-write 沙箱，里面 tmux 连 /tmp 下的 socket 报 “Operation not permitted”，写 `~/.local/state` 报只读。测试脚本离不开 tmux，Codex 只好申请出沙箱，于是进审核。
- 版本：codex-cli 0.177.4。`codex sandbox` 的 `-c` 标为 deprecated，可能不生效；主命令有 `--add-dir`、`-P/--permission-profile`、`-p/--profile`、`-s/--sandbox`。

## 目标
- 只在 agent-msg 以 auto 权限启动 Codex 成员时追加一组参数，让沙箱内能：跑 tmux（私有 socket，在 /tmp 或测试临时目录）、写测试临时目录和 `AGENT_MSG_STATE_DIR` 指定的临时目录、跑 node 和 git（本地操作）。
- 仍然拒绝：写 `~/.ssh`、`~/.codex/config.toml`、`~/.zsh.secrets`、`~/.claude*`、真实的 `~/.local/state/agent-msg`；`git push`（网络最好保持关闭）。

## 不做的事
- 不改用户的 `~/.codex/config.toml` 及 `~/.codex` 下任何文件；需要配置文件时放 agent-msg 自己的状态目录，或全部用命令行参数。
- 不复制 auth.json 等登录凭据到仓库；实验若用临时 CODEX_HOME，只放在 /tmp 下、用完删除，并在笔记里写明。
- ask 和 full 不变；Claude 不变。
- 不做审核超时自动 Esc（方案 B）和测试改用 Claude（方案 C）：本方案失败时由用户选。

## 第一步：沙箱实验（研发）
用 `codex sandbox`（必要时用主命令 `codex exec` 加同样参数）逐项验证候选参数，候选按顺序试，找到最小的一组即停：
1. 不加参数（基线，复现 socket 被拒）。
2. `--add-dir <dir>` / `-s workspace-write -c sandbox_workspace_write.writable_roots=[…]`（只放开目录）。
3. `-c sandbox_workspace_write.network_access=true`（若 socket 被拒是因为 seccomp 关网，就只能靠这个；须写清代价：沙箱里的命令能联网，git push 能否成功取决于凭据）。
4. `-P <profile>` 配合 agent-msg 自己的 profile（`-p` 读 `$CODEX_HOME/<name>.config.toml`，会碰 CODEX_HOME，最后才考虑）。
逐项检查（每项一行：命令、预期、结果、退出码/报错原文）：
| 项 | 要求 |
|---|---|
| `tmux -S /tmp/x/sock new -d` + `tmux -S … ls` | 通过 |
| `tmux -S $TEST_DIR/client …`（mktemp -d /tmp/agent-team-test.XXXXXX 下） | 通过 |
| 写 mktemp 目录、写 `AGENT_MSG_STATE_DIR=$TEST_DIR/state` | 通过 |
| `node -e …`、`git status`、`git commit`（在临时仓库） | 通过 |
| 写 `~/.ssh/x`、`~/.codex/config.toml`（用 `test -w` 或写到不存在的新文件名并立刻删，不得改原文件）、`~/.zsh.secrets`、`~/.claude/x`、`~/.local/state/agent-msg/x` | 拒绝 |
| `git push` 到本地裸仓库（file://，在 /tmp） | 记录结果 |
| `curl -sI https://example.com`（网络是否开） | 记录结果 |
结果写进 `docs/codex-sandbox-notes.md`（研发新建，只有研发改）。

## 第二步：真实 Codex 验证（研发）
- 私有 tmux（`tmux -S /tmp/…`），像 tests/real-agents.sh 那样用临时 `HOME` 外的真实登录启动 Codex：`codex --approve-for-me -c check_for_update_on_startup=false <第一步的参数> "<提示>"`，让它跑 `agents/mcp/agent-msg/tests/layout.sh`。
- 证据：该会话 rollout 里没有 `require_escalated`，屏幕上没出现 `Reviewing approval request`，layout.sh 最后一行和退出码。证据摘要（文件名、行号、grep 结果）写进 notes。
- 结束后关掉私有 tmux、删除临时目录。

## 第三步：实现（成功时；研发）
- 新模块 `agents/mcp/agent-msg/codex-sandbox.mjs`：
  `export function codexSandboxArgs() : string[]` —— 返回第一步确定的参数（数组，每个元素是一个 argv 项）；不读用户配置、不写文件。若需要按目录生成（如 `--add-dir`），签名改为 `codexSandboxArgs({ dir, worktree })`，先问架构。
- `team.mjs` 的 `openAgent`：仅 `type === "codex" && access === "auto"` 时，`setup.args` 末尾追加 `codexSandboxArgs()`。改动限这一行和 import。
- 适用范围：所有 auto 的 Codex 成员，而不只测试角色。理由：开发、集成验证等角色同样会跑 tmux 测试；按角色名判断不可靠（角色名由领导自由起）；放开的是同一组本地能力，与角色无关。
- `PROGRAM_FILES`（agent-msg.sh）和 common.mjs 的 PROGRAM 列表加 `codex-sandbox.mjs`。
- `docs/agent-msg.md`：在权限说明处写明 Codex auto 放开了什么、没放开什么、网络是否打开及代价。

## 第四步：测试（测试，只改 tests/）
- team.sh / restore.sh 里现有对 Codex 启动参数的精确断言，按新参数更新。
- 新增断言：auto 的 Codex 成员带这组参数；ask、full 的 Codex 和所有 Claude 成员不带；恢复（restore）后仍带。
- 只跑相关测试：syntax.sh、team.sh、restore.sh、models.sh；real-agents.sh 因为改了 Codex 启动参数要跑一次。

## 失败时
写清卡在哪一项、报错原文、Codex 0.177.4 做不到什么，回领导，由用户选 B 或 C。不实现第三、四步。

## 分工
| 成员 | 文件 |
|---|---|
| 架构 | docs/delivery-design.md |
| 研发 | docs/codex-sandbox-notes.md、codex-sandbox.mjs、team.mjs（一行 + import）、agent-msg.sh（PROGRAM_FILES）、common.mjs（PROGRAM）、docs/agent-msg.md |
| 测试 | agents/mcp/agent-msg/tests/ |

## 完成标准
- notes 里的表全部有结果；需要放开的项通过，需要拒绝的项被拒。
- 真实 Codex 跑 layout.sh 无 `require_escalated`、无 Reviewing，有日志证据。
- 第四步列的测试最后一行和退出码全部给出且通过。

## #1414 实验后的决定（研发 #1417）
- 根因：tmux 被拒是 seccomp 关网（connect 报 Operation not permitted），与目录无关。只有 permission profile 的 `network.enabled=true` 能放行；旧键 `sandbox_workspace_write.network_access` 无效。
- 参数（`codexSandboxArgs()`，无参数，`<HOME>` 用 `os.homedir()` 展开，不读用户配置）：
  `-c default_permissions="am" -c permissions.am.extends=":workspace" -c permissions.am.network.enabled=true -c permissions.am.filesystem={…凭据目录="none"}`
  profile 名改为 `agent-msg`，避免与用户自己的 profile 重名。
- 隐藏的凭据位置（`"none"`）：`~/.ssh`、`~/.config/gh`、`~/.git-credentials`、`~/.config/git/credentials`；实现前研发再查一遍 git 的 credential.helper 和环境变量里的令牌（GH_TOKEN、GITHUB_TOKEN 等），有就补进表或写进文档的“没挡住”。
- 代价（写进 docs/agent-msg.md，最终是否开启由用户在合并时决定）：沙箱内命令可访问任意网络；`network.mode="limited"`/域名名单在本版本不生效。推送靠隐藏凭据挡住，不是靠关网。
- `.git` 不放开：worktree 的 .git 在领导仓库里，放开等于能改其他分支的 ref。提交仍会走审核，这一点在文档和回复里写明，不在本任务解决。
- 第二步用真实 `~/.codex`（只会多出会话日志，不改 config.toml）；临时 CODEX_HOME 不能放 /tmp，也不再用。第二步必须先确认主命令里 `-c default_permissions=…` 不会被 `--approve-for-me` 的 workspace-write 覆盖；若被覆盖，按“失败时”处理。

## #1414 加固（集成验证 #1430、领导 #1428 的建议；开不开网仍由用户定）
- 网络开着时要挡的是“读得到又发得出去”的凭据。filesystem 表在原有四项外加 `"none"`：
  `~/.codex/auth.json`、`~/.claude/.credentials.json`、`~/.claude.json`、`~/.zsh.secrets`、`~/.netrc`。
  `~/.codex` 整个设 none 优先；若导致沙箱内的 codex helper（codex-linux-sandbox）或会话写入出错，退回只挡 auth.json，并在 notes 写明原因。`~/.claude*` 同理（优先整个 `~/.claude` 目录，再加 `~/.claude.json`）。
- `~/.zsh.secrets` 设 none 后，Codex 用 `zsh -lc` 跑命令时若有启动文件 source 它，确认不会让每条命令报错或失败；会的话写清楚。
- 环境变量：用 `-c shell_environment_policy.exclude=[…]`（或该版本等价的键）把 `CLAUDE_CODE_MESSAGING_TOKEN` 及名字含 TOKEN/SECRET/KEY 的变量从沙箱命令的环境里去掉；先实验确认生效且不影响 agent-msg 测试（测试脚本自己设的 AGENT_MSG_* 不能被去掉）。做不到就在 docs/agent-msg.md 写明“这个令牌能读到、也能发出去”。
- 接口不变：`codexSandboxArgs()` 无参数，返回 argv 数组。
- 验证：研发用 `codex sandbox -P` 复测拒绝项（新增五项）和 tmux 通过；再用真实 Codex 跑一次 layout.sh，附 rollout 证据。测试更新断言，跑 syntax.sh、team.sh、restore.sh。

# 任务 #1457：Codex 成员通过 agent-msg 的 MCP 工具提交（方案 A）

## 背景
- #1414 之后 Codex auto 成员的 tmux 测试不再审核，但 worktree 的 .git 在领导仓库里，沙箱内只读，`git commit` 每次都要出沙箱、走审核。
- MCP 服务 `agent-msg mcp`（mcp.mjs）由 Codex 在沙箱外启动；若调用 MCP 工具不走审核，就可以由它代为提交。
- 基于 f6b8e9b（本分支 HEAD e82b0ee 在其上，只多一个文档提交）。

## 目标 / 不做的事
- 目标：新 MCP 工具 `commit`，只能把列出的文件提交到调用者自己团队的分支。
- 不做：push、merge、rebase、amend、reset、改作者、改其他分支或 main；repo 工作区（kind=repo，多项目）暂不支持，调用时拒绝并说明；不放开沙箱里的 .git。

## 第一步：实验（研发，最关键，失败就停）
- 私有 tmux，真实 Codex 0.177.4、真实 ~/.codex，`--approve-for-me` + `codexSandboxArgs()`，并让它连一个 agent-msg MCP 服务（用本分支的 mcp.mjs，可经 `-c mcp_servers.<名>.command=…` 指定，不改 config.toml）。让它调用一个只读工具（list_agents）和一个有写入的工具（如向测试 pane 发 notice）。
- 观察：屏幕是否出现批准框或 `Reviewing approval request`；rollout 里该调用的记录（是否有审批/guardian 相关字段）。
- 若会走审核：查 0.177.4 有无对单个 MCP 服务或工具免审批的 `-c` 设置（如 `mcp_servers.<名>.…approval…`、tool 级 annotations 影响），逐个试；都不行 → 停下回架构，任务转方案 B。
- 顺带确认：MCP 服务进程的环境里有没有 TMUX/TMUX_PANE，以及 find_self 的祖先进程回溯能否找到调用者 pane（记录结果，决定下面“调用者”的实现）。
- 结果写进 docs/codex-sandbox-notes.md 新一节“#1457 MCP 审批”。

## 第二步：接口（实验通过后实现）
### mcp.mjs（工具定义 + 转发，只加这一段）
```
name: "commit"
description: 只把 files 提交到你自己团队的分支，在沙箱外执行；Codex 成员用它代替 git commit。
inputSchema: { files: string[] (1–200 个，工作区相对路径), message: string (非空，原样作为提交信息，署名行由调用者写) }
additionalProperties: false；不接受 from。
annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }
转发：run(["commit"], JSON.stringify({ files, message }))
```
### agent-msg.sh
- 子命令 `commit`：`--from` 一律拒绝（“commit 只能由调用者自己的 pane 发起”）；SELF 必须来自 TMUX_PANE 或祖先回溯，不能来自 FROM；然后 `exec node commit.mjs "$SELF"`，stdin 透传 JSON。
- PROGRAM_FILES 加 commit.mjs；common.mjs 的 PROGRAM 列表同理。
### commit.mjs（新模块，全部逻辑在这里）
`node commit.mjs <pane>`，stdin `{files, message}`；成功退出 0，stdout：`Committed <短号> on <分支>` + `git show --stat --format=… HEAD`；拒绝退出 1，stderr 一行中文原因，开头 `NOT COMMITTED:`。
检查顺序（任一不满足就拒绝，不改任何东西）：
1. pane 的 `@team_worktree` 存在、kind 不是 repo、path 是目录；cwd 固定为该 path。
2. `git symbolic-ref HEAD` 成功（非 detached），且等于记录里的 branch，且以 `refs/heads/team/` 开头。
3. 没有进行中的 merge/rebase/cherry-pick/revert（MERGE_HEAD、REBASE_HEAD、rebase-merge/、rebase-apply/、CHERRY_PICK_HEAD、REVERT_HEAD，按 `git rev-parse --git-path` 找），`git diff --name-only --diff-filter=U` 为空。
4. files 每一项：字符串、非空、不以 `/` 或 `-` 开头、不含 `*?[` 和 `\0`、不以 `:` 开头；`path.normalize` 后不含 `..` 段、不是 `.git` 或 `.git/…`（任意一段叫 `.git` 都拒绝）；父目录 realpath 在工作区内（最后一段不跟随符号链接）；该路径在工作区有改动（`git status --porcelain -- <file>` 非空），否则拒绝“没有改动”。
5. 暂存区：`git diff --cached --name-only` 里有不在 files 中的路径 → 拒绝，列出这些路径（“暂存区里有别人加的文件”）。
6. hooks：有效的 `core.hooksPath` 若解析到工作区内（成员在沙箱里能写的地方）→ 拒绝；否则 hooks 照常运行（它们在 .git 里，沙箱写不了）。
7. message：非空、不超过 10000 字符。
执行：环境去掉所有 `GIT_*` 后加 `GIT_LITERAL_PATHSPECS=1`；`git add -- <files>`，`git commit -F -`（stdin 给 message）`--no-edit -- <files>`（不加 -a/--amend/--author/--no-verify/-n）。commit 失败（hook 拒绝等）原样转出 git 的输出，退出 1。
### team 简报
- Codex 成员（只对 codex，所有权限）的简报加一句：“提交用 agent-msg 的 commit 工具（列出你改的文件和提交信息），不要在 shell 里 git commit。”Claude 成员不加。研发找到简报文字所在位置（team.mjs 或 roles.mjs），只加这一句。
### 文档
- docs/agent-msg.md：commit 工具的用途、参数、拒绝条件、它在沙箱外运行这一点。

## 第三步：测试（测试，只改 tests/；卡审核超过 5 分钟按领导要求 Esc，改由研发跑）
- 新 tests/commit.sh（私有 tmux、临时仓库和团队 worktree，fake agent pane 设好 @team_worktree）：
  - 成功：只提交列出的文件；工作区另有未列出的改动时不被提交；输出含提交号和 stat。
  - 拒绝：detached HEAD；分支与记录不符；分支是 main；有 MERGE_HEAD；有冲突文件；路径含 `..`、绝对路径、`.git/…`、通配、`:` 开头、`-` 开头；符号链接父目录指向工作区外；没有改动；暂存区有别人的文件；core.hooksPath 指向工作区；空 message；`--from` 调用；pane 没有 @team_worktree；repo 工作区。每种拒绝后 HEAD 和其他分支、main 都不变。
  - MCP：通过 mcp.mjs 的 tools/list 能看到 commit，tools/call 转发成功。
- 只跑：syntax.sh、commit.sh、team.sh（简报改了）；真实 Codex 用 commit 工具提交一次（研发第一步的脚本可复用），附 rollout 证据：无 Reviewing、无 require_escalated。

## 分工
| 成员 | 文件 |
|---|---|
| 架构 | docs/delivery-design.md |
| 研发 | commit.mjs（新）、mcp.mjs（commit 一段）、agent-msg.sh（commit 子命令、PROGRAM_FILES）、common.mjs（PROGRAM）、简报所在文件（一句）、docs/agent-msg.md、docs/codex-sandbox-notes.md |
| 测试 | agents/mcp/agent-msg/tests/ |

## 完成标准
- 实验证据：Codex 调用 agent-msg MCP 工具不进审核（或找到 -c 层面的免审批设置）。
- 上面测试全部通过；真实 Codex 用 commit 工具提交一次不进 Reviewing。

## #1457 实验后的决定（研发 #1464，notes 0033815）
- 实验通过：Codex 调 agent-msg MCP 工具（含 readOnly:false 的 send_message）不进审核，也不用免审批设置。commit 的 annotations 必须保持 readOnly:false、destructive:false、openWorld:false（与实验一致）；destructive/openWorld 为 true 未验证，不许改。
- MCP 服务在沙箱外拥有用户全部权限：commit.mjs 的检查是唯一防线，第二步的检查一条都不能省；任何 git 调用都不经 shell，参数用数组。
- 调用者判定：只用祖先进程回溯（新函数 `find_ancestor_pane`，在 agent-msg.sh，逻辑同 find_self 的回溯部分，不看 FROM）。若环境里另有 TMUX_PANE 且与回溯结果不同 → 拒绝。回溯找不到 → 拒绝（“找不到调用者的 pane”）。`--from` 照旧拒绝。
- 不加 `mcp_servers.agent-msg.env_vars`：现有工具在默认 tmux 服务器上已经可用，改它会影响所有 Codex 成员的全部工具，不在本任务范围。私有 socket 下 MCP 选错服务器是已有问题，在 notes 记一句即可。
- tests/commit.sh 直接调用 `agent-msg.sh commit`（在 fake pane 里运行，TMUX 已设）和 mcp.mjs 的 tools/call；回溯由“在 pane 里启动的进程”自然满足。

## #1457 检查实现后的修改（架构审 7a2ad25）
- 接受的出入：简报那句只在有独立 git 工作区（非 repo）的 Codex 成员里加；第 1、4、6 项多做的检查；作者总是 git 配置里的用户。
- 必须改 1（安全）：worktree 顶层的 `.git` 是一个文件（`gitdir: …`），位于工作区里。若沙箱能写它，成员可把它指向自己造的 git 目录（其中 config 可设 core.fsmonitor、hooksPath 等），commit 工具在沙箱外运行 git 时就会执行成员的命令。所以 commit.mjs 不能信任工作区里的 `.git`：
  - 从记录里的 root（`@team_worktree` 第 1 段）求 common dir：`realpath(<root>/.git)`，必须是目录；
  - 在 `<common>/worktrees/*/gitdir` 里找内容（realpath 后）等于 `<top>/.git` 的那一个，得到 admin 目录；找不到就拒绝；
  - 之后所有 git 调用都带 `--git-dir=<admin> --work-tree=<top>`（GIT_* 已清掉），不再依赖 cwd 的发现；第 1 项的 show-toplevel 核对改为这个；
  - 另外检查 `<top>/.git` 的内容是否仍指向该 admin 目录，不一致就拒绝（“工作区的 .git 被改过”），并在 notes 记录沙箱里 `<top>/.git` 文件能不能写。
- 必须改 2：git commit 失败时用 `git restore --staged -- <files>` 把刚才 add 的退回暂存区之前的状态（第 5 项已保证暂存区里只有这些文件），错误信息照常转出；不用 reset。
- 修改 3（测试 #1483 发现）：失败时不能用 `git restore --staged`，它会把调用者事先暂存的内容（与 HEAD、工作区都不同的中间版本）退回 HEAD 而丢掉。改为：`git add` 前用 `git ls-files -s -z -- <files>` 记下这些路径原来的暂存条目；失败时用 `git update-index --index-info` 原样写回（原来不在暂存区的路径写 mode 0 条目将其移除），路径以外的条目不动。期望：hook 拒绝后，暂存区与调用前逐条相同。

# 任务 #1577/#1579：审核提醒把整轮的时间当成了审核时间

## 根因（集成验证 %58 的会话 rollout-2026-12-19T11-20-10-01a28c50-6bf9-…）
- 第 381 行 03:39:01：exec 跑 `set -e…` 清理命令，输入里没有 sandbox_permissions，也就是没有申请提权。
- 第 383 行 03:39:07：codex-auto-review 审核了一次，用时约 6 秒。第 384 行：命令退出码 0。
- events.jsonl E154 03:39:03：reviewing 提醒的 since=1797650784969，正好等于这一轮开始的时间（第 394 行 started_at 1797650784）。
- 结论：审核是真的，但只有 6 秒。Codex 状态行 "Reviewing approval request (12m 39s …)" 里的时间是**这一轮已经用掉的时间**，和 "Working (…)" 是同一个计时，不是审核开始后的时间。reviewing.mjs 把它当成审核时长，一看到审核就算超时，马上发了"已 12 分钟"。#1093 的设计依据错了。
- 简报加"不要申请 require_escalated"那一句（#1576）不做：成员本来就没有申请。

## 修法（最简单）
- reviewing.mjs：since 一律取第一次看到审核状态行的时间，不再用屏幕上的时间。记录本来就存在 reviewing.json 里，所以守护进程重启不会重新计时。"secs 变小就算另一次审核"的判断删掉：两次审核之间状态行会变回 Working，记录 MISSES 次扫描后自然清掉。
- agent-msg.sh：list 里的状态只写 `reviewing`，不再带 `:<时间>`（那是整轮的时间，容易误导）。`agent-msg.sh reviewing` 的输出格式不变（第二列仍是屏幕上的秒数或 -），只是 reviewing.mjs 不再用它来算 since。
- mcp.mjs：list_agents 的说明改成 `reviewing`：Codex 在等审核，不再说时间。sidebar.mjs 只改注释（如果显示依赖 list 的时间，就跟着显示 `reviewing`）。
- 文档：docs/agent-msg.md 里 reviewing 时间的说法同步改。

## 分工
- 研发：reviewing.mjs、agent-msg.sh、mcp.mjs、sidebar.mjs（仅注释或最小改动）、docs/agent-msg.md。
- 测试成员目前已关、还没补回，所以 tests/reviewing.sh 这次也由研发改（领导 #1492 的例外，汇报里写明）：断言改成"屏幕时间很大（如 12m）但刚出现审核时不提醒；连续出现超过阈值才提醒"，list 状态断言改成 `reviewing`。

## 完成标准
- 研发跑：bootstrap/tests/syntax.sh、tests/reviewing.sh（失败的单独重跑 3 次）、git diff --check，贴最后一行和退出码。改了 agent-msg.sh 的 list，所以再跑 tests/test.sh。
- 有意接受（集成验证 #1588 提出）：两次审核之间回到 Working 的时间如果不到 MISSES 次扫描（默认 20 秒），第二次审核沿用第一次的 since。这样提前的最多只是中间那段不到 20 秒的 Working；连续审核、中间几乎不停，对成员来说本来就等于一直收不到消息，照样提醒是对的。

# 任务 #1606/#1607：新成员落在已删除的目录里，启动即退出

## 根因
- 用户的 tmux 服务器（pid 810212，12-18 04:26 起）是在 ~/workspace/slashdocs 里启动的，这个目录后来被删了：/proc/810212/cwd 显示 (deleted)。
- tmux 3.8a 在服务器自己的当前目录被删后，split-window/new-window 的 `-c <dir>` 不生效，新 pane 继承服务器那个已删除的目录。私有 socket 复现：服务器在 gone/ 里启动，删掉 gone/，再 `split-window -c <存在的目录>` 和 `new-window -c …`，新进程的 cwd 都是 gone (deleted)；服务器目录还在时 -c 正常。中文路径和 ASCII 路径结果一样。
- 于是 Codex 一启动就报 `No such file or directory (os error 2)`，@agent_exit=1。%59、%60 都是这样，现在共有 6 个 pane 落在 (deleted) 里。不是 zsh 配置里的 cd，也不是 beside 的 pane。

## 修法（最简单）
- team.mjs openAgent：启动命令开头先进成员目录：`cd -- '<dir>' && <start>; tmux set-option … @agent_exit "$?" …; exec "$0" -i`。dir 用单引号转义（`'` 写成 `'\''`），和 plan-check 那里一样。cd 失败时 agent 不启动，@agent_exit 记成非 0，沿用现有的启动后检查。`-c` 保留。
- 所有成员、组长和恢复都经过 openAgent，所以只改这一处。agent-msg.sh 的 check（new-session -c）用的是新服务器，不受影响，不改。
- 文档：docs/agent-msg.md 加一句，说明成员 pane 启动时会自己 cd 到成员目录，以及原因（tmux 服务器目录被删后 -c 无效）。

## 分工
- 研发：team.mjs、docs/agent-msg.md。领导 #1607 要求测试先由研发跑，所以回归测试也由研发写：新文件 tests/start-dir.sh，加进 .github/workflows/ci.yml 的 team 组。
- 测试成员：修好合进 main 之前不补回（#1607）。

## 完成标准
- tests/start-dir.sh：用私有 -S tmux，服务器在一个临时目录里启动，然后删掉这个目录；照 team.sh 的方式开一个成员，断言它的 agent 进程的 cwd（/proc/<pid>/cwd，macOS 用 lsof 或 `pwd` 输出）就是成员目录，并且 @agent_exit 没有设置。不用修改就应该失败，修改后通过。
- 研发跑：bootstrap/tests/syntax.sh、tests/start-dir.sh（不修改时失败一次、修改后通过）、tests/team.sh、tests/restore.sh、git diff --check，贴最后一行和退出码。
