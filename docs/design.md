# 设计：AI中心侧边栏（任务 #206）

## 目标

1. 调整大小（拖边框、缩放终端、换设备连接、客户端附加/脱离）、tmux 查询瞬时失败、SIGHUP 都不会让侧边栏退出。
2. AI中心是一个全局开关：打开后，用户切到的每个窗口都有侧边栏；关闭后所有窗口都没有，新窗口也不再出现。

只有用户主动操作才关闭：状态栏 `🤖 AI中心`、`prefix + a`、侧边栏边框上的 `✕`、侧边栏里按 `q`。

## 不做的事

- 不改 sidebar.mjs 的绘制和样式（另一个团队在重做），只动 refresh()、quit()、resize/信号处理及新加的小函数。
- 不在后台窗口一次开很多侧边栏：只给用户正在看的窗口开。

## 一、尺寸变化不关闭（sidebar.mjs）

根因以测试的复现为准，见文末“复现结论”。改法的原则：

- `refresh()` 整体用 try/finally 保证一定会再 `setTimeout(refresh, …)`；一轮出错只跳过这一轮。
- resize 回调里的 `draw()` 出错时不退出，等下一次 resize/refresh 再画（用一个 `safeDraw()` 包住，不改 draw 本身）。
- 判断“该不该退出”放进一个小函数 `shouldQuit(info)`，计数连续轮次：
  - `display-message` 返回 null：只有连续 `QUIT_ROUNDS`（=3）轮失败**并且** `tmux has-session`/`display-message -t own` 也失败（面板真的没了）才退出。
  - 窗口里只剩侧边栏时**不退出**（用户确认，任务 #276）。改为 `markAlone(alone)`：只剩它时把面板选项 `@pane_name` 设为 `🤖 AI中心 · q 收起`（标签行和窗口名都看得到），有别的面板后恢复为 `🤖 AI中心`；只在状态变化时调用 tmux。不改绘制。关这个窗口：`prefix + &`、状态栏窗口 ✕（close.sh window）照常 kill-window，侧边栏收到 SIGHUP 后核实面板已不在而退出；q/✕ 收起全部 AI中心，这个窗口随最后一个面板一起关掉。会话的最后一个窗口只剩侧边栏时，会话会一直在，直到用户按 q 或关掉窗口/会话。
- SIGHUP：不直接退出；检查自己的面板（`$TMUX_PANE`）是否还在，不在才退出。SIGTERM 照旧退出。
- 不再给 stdout 写 EIO/EPIPE 时崩溃：stdout 的 `error` 事件若是面板已不在则退出，否则忽略。
- 宽度恢复（`restoreWidth()`）：refresh 的查询里顺带取 `#{pane_width}`、`#{window_width}`。看到 `pane_width < 12` 就记下“被挤窄过”；之后 `window_width >= 56` 时宽度不是 36 就 `resize-pane -x 36` 并清掉标记（tmux 放大窗口时会先把新宽度分给侧边栏，所以不能只在 <12 时恢复）。没被挤窄过的（用户自己拖的）不受影响。
- 面板换了进程（`#{pane_pid}` 不是本进程或其父进程，例如 reloadAfterUpdate 的 `respawn-pane -k` 后旧进程收到 SIGHUP 但 pane id 仍在）立即退出，否则旧进程不退、每轮再 respawn 一次。

## 二、全局开关（agent-msg.sh、tmux/.tmux.conf）

### 状态

- tmux 全局用户选项 `@agent_msg_sidebar_on`（`set -g`，值 `1` 或不设）。
- `.tmux.conf` 不得设置或清除它，因此 `source-file` 重新加载后状态不变。

### agent-msg.sh 的函数（替换现有 toggle_sidebar）

| 函数 | 作用 |
| --- | --- |
| `open_sidebar <window>` | 该窗口没有侧边栏就开一个（原来 toggle_sidebar 的打开分支，保存布局、split-window -d -h -f -l 36）。已有则什么都不做。加锁防重复：`mkdir "${AGENT_MSG_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-msg}/sidebar-<window_id去掉@>.lock"`（锁超过 10 秒视为残留，删掉重来） 失败就返回，结束后删除；打开后再查一次，若有两个以上侧边栏面板，杀掉较新的。没地方开时安静返回 1，不打印到 tmux。 |
| `close_sidebar <window>` | 原来 toggle_sidebar 的关闭分支（杀面板，能恢复布局就恢复）。 |
| `toggle_sidebar [window]` | 全局开关。若该窗口已有侧边栏：`set -gu @agent_msg_sidebar_on`，对所有会话所有窗口里的侧边栏执行 close_sidebar。否则（包括开关为 1 但本窗口的侧边栏被外部关掉或自行退出）：`set -g @agent_msg_sidebar_on 1`，`open_sidebar <window>`。这样用户点一次总能看到变化。 |
| `follow_sidebar <window>` | 钩子调用。全局开关为 1、窗口是 attached 会话里的当前窗口 `#{&&:#{window_active},#{session_attached}}`、窗口没有 `@agent_msg_no_sidebar` 时才 `open_sidebar`。任何失败都安静退出 0。 |

命令：`agent-msg sidebar [window]` → toggle_sidebar（不变）；新增内部命令 `agent-msg sidebar-follow <window>` → follow_sidebar。
组队申请处（现在第 941 行）改为调用 `open_sidebar`，不改变全局开关。

### ✕ 和 q 的语义

`✕` 和 `q` 都等于全局关闭（与点 `🤖 AI中心` 相同），用户已确认。理由：全局开着时只关当前窗口的，切走再切回又会被钩子打开，用户会觉得关不掉。实现上二者已调用 `agent-msg sidebar`，无需改。

### tmux 钩子（.tmux.conf）

```tmux
set-hook -g session-window-changed { if -F "#{@agent_msg_sidebar_on}" { run-shell -b "$HOME/.local/bin/agent-msg sidebar-follow #{window_id}" } }
set-hook -g client-session-changed  { …同上… }
set-hook -g client-attached         { …同上… }
set-hook -g after-new-window        { …同上… }
```

开关为关时不启动任何 shell。按钮亮/暗：`@sidebar_open` 改为 `#{@agent_msg_sidebar_on}`。

### 文件分工

- 研发：`agents/mcp/agent-msg/sidebar.mjs`（只限上述区域）、`agents/mcp/agent-msg/agent-msg.sh`、`tmux/.tmux.conf`、`docs/agent-msg.md`、`docs/shortcuts.md`。
- 测试：`agents/mcp/agent-msg/tests/` 下的文件。
- 架构：本文件。

## 完成标准

- tests/test.sh 新增并通过：
  - 反复 resize-window（含 36 列以下、1-3 行再放大）、resize-pane 拖边框、客户端附加/脱离、换大小不同的客户端后，侧边栏仍在且进程存活。
  - 模拟一次 tmux 命令瞬时失败（例如临时用一个第一次失败的 tmux 包装放进 PATH）不退出。
  - 其他面板都关掉、只剩侧边栏：数轮后关闭；`q` / `agent-msg sidebar` 关闭。
  - 全局打开后：切换窗口、新建窗口、切换会话时出现侧边栏且每窗口只有一个；全局关闭后所有窗口都没有，新窗口也没有；`source-file` 重新加载配置后状态不变。私有 tmux 需加载与 .tmux.conf 相同的钩子。
- `./bootstrap/tests/syntax.sh`、`tests/test.sh`、`team.sh`、`restore.sh` 全部通过，`git diff --check` 无输出。

## 复现结论

测试在私有 tmux（tmux 3.8a、node 27）里复现，脚本在测试的 scratchpad（repro.sh、run1-11.sh）：

- 调整大小本身**不会**让进程崩溃：resize-window 到 1x1/120x1 再放大、window-size 各值切换、真实客户端缩放/脱离/换大小重连、resize-pane 拖边框（含鼠标）、各视图挤到 1 列，全部存活，stderr 为空。draw 的宽度计算有防护。
- 能让侧边栏退出的只有 quit() 的三条静默路径（exit 0、无栈，面板直接消失，与用户看到的一致）：
  - (c) `display-message` 失败一次：用只让它失败一次的 tmux 包装放进 PATH 即复现。远程/卡顿时 tmux 命令超时或出错就会走到这里。
  - (d) `window_panes` 为 1：杀掉相邻面板即退出。
  - (e) SIGHUP：`kill -HUP` 立即退出。
- (b) refresh 抛异常后不再 setTimeout、未处理 rejection 使进程退出：机制成立，未找到真实触发输入，一并防住。
- 另有两种“看起来关了”：① 窗口缩到 36 列以下时侧边栏被压到 1 列，某些顺序下放大后仍是 1 列（由上面的宽度恢复解决）；② 侧边栏只属于一个窗口，换设备连接进到别的窗口或会话就看不到（由第二项全局开关解决）。

---

# 设计：小面板里消息卡在输入框（任务 #250）

## 目标

1. 投递后确认消息真的提交了；没提交就按正确方式重试，仍不行就通知发送者和领导，不能静默卡住。
2. 没有客户端连着时，新开的团队窗口不会只有 80x24。

不做：不改 `.tmux.conf` 的全局 `window-size`/`default-size`；有客户端时的布局不变。

## 一、投递后确认（agent-msg.sh 的 deliver / left_box）

现状：`deliver` 粘贴后按 Enter，`left_box` 判断“光标所在行不再含消息末尾 6 个字符”就算已提交，否则再按一次 Enter，还不行就通知用户。
根因以测试复现为准（见文末“#250 复现结论”）。改法待定。

## 二、无客户端时团队窗口的尺寸（新模块 size.mjs）

- 新文件 `agents/mcp/agent-msg/size.mjs`，导出：
  - `fitTeamWindow(tmux, pane)`：pane 所在会话 `#{session_attached}` 为 0 时，对其窗口 `resize-window -x 200 -y 50`（常量 `TEAM_WIDTH=200`、`TEAM_HEIGHT=50`；tmux 会把该窗口的 window-size 设为 manual），并设窗口选项 `@agent_msg_fixed_size 1`。有客户端时什么都不做。
  - `followClients(tmux)`：列出所有 `@agent_msg_fixed_size` 为 1 的窗口；其会话 `session_attached > 0` 时，`set-option -wu window-size`、`set-option -wu @agent_msg_fixed_size`，再 `resize-window -A`（若需要）让它重新跟随客户端。
- `team.mjs` 只加一行：`openMembers` 里每开一个成员、`select-layout` 之前调用 `fitTeamWindow`（这样 layout 按 200 列算）。恢复团队时开的领导窗口同理（只在 `new-window`/`new-session` 后加一行）。
- `daemon.mjs` 只加一行：在已有的定时 tick 里调用 `followClients`（失败忽略）。
- `agent-msg.sh` 的 `PROGRAM_FILES` 加上 `size.mjs`（远程安装要带上）。

### 文件分工（#250）

- 研发：`size.mjs`（新）、`team.mjs`/`daemon.mjs` 各一行、`agent-msg.sh`、`docs/agent-msg.md`。
- 测试：`agents/mcp/agent-msg/tests/` 下文件（含 `fake-agent.mjs`：模拟“第一次 Enter 不生效”）。

## 完成标准（#250）

- tests：小面板（40x10、30x8）下投递成功；假 agent 第一次 Enter 不生效时重试成功；一直不生效时发送者和领导各收到一次通知、后续消息不被误判为“用户在打字”而永久排队；无客户端时开团队窗口宽 ≥200；有客户端时开团队窗口尺寸跟随客户端；客户端连上后固定尺寸解除。
- syntax.sh、test.sh、team.sh、restore.sh 通过，git diff --check 无输出。

## #250 复现结论（部分，任务暂停时为止）

测试用真实 codex 0.177.4、Claude Code 2.1.352，经私有 daemon 用 `agent-msg tell` 投递约 390 字节、5 行的通知，每 50ms 录屏（脚本 /tmp/claude-1000/s/710963138383/scratchpad/deliver/，失败证据 frames-x30.txt）：

- claude 80x24/40x10/30x8、codex 80x24/40x10（单独占一个窗口）：都投递成功。
- **codex 30x8：复现**，status=failed，一次 Enter 都没按。粘贴后 Codex 输入框滚到消息末尾，开头的 `[agent-msg 通知 #3]` 滚出可见屏；`deliver` 里 `capture-pane | grep -qE 'agent-msg|Pasted'` 找不到，直接 `die "the text was not accepted"`，**之前没有 notice**。消息整条留在输入框，之后 `screen_ready` 一直为 false，后续消息永久排队——与领导看到的现象一致。
- 推测：领导那边 40x10 的团队窗口有边框和标签行，Codex 输入框实际可用高度更小，落进同一分支。未在“分屏 + pane-border-status”布局下验证。
- 未做：Enter 的替代方式（多等、C-m、间隔两次、临时 -Z 放大）、`left_box` 误判、“Working (7s)”的含义。
- 注意：Codex 在没信任的目录会弹信任框，`projects.trust_level` 不能用 `-c` 覆盖；测试用已信任的目录和 `codex -s read-only`。

暂停时研发的“二、团队窗口尺寸”未提交改动存于 /home/hanguangjiang/.local/state/agent-msg/worktrees/dotfiles-cce5443e/team-250-wip.patch 和 team-250-size.mjs。

---

# 设计：成员类型规则 + 成员确认框（任务 #229 + #233）

一起设计、一起测试，**分两个提交**：A（#229）先提交，B（#233）后提交。

## A. 成员类型规则（#229）

用户规则：架构和开发优先 claude，其他角色优先 codex。理由保留：另一种类型的 agent 检查更容易发现问题。

### 模块 `agents/mcp/agent-msg/roles.mjs`（新）

```js
export const DEVELOPERS = /架构|研发|开发|实现|architect|develop|implement|engineer|coder/i;
export const OTHERS = /测试|审查|审美|评审|组长|验证|test|review|qa|lead|coordinat/i;
// 名字优先：名字像开发 → claude；名字像其他已知角色 → codex；名字说明不了时再看职责。
export function typeForRole({ name = "", role = "" }) → "claude" | "codex"
//   DEVELOPERS.test(name) ? "claude" : OTHERS.test(name) ? "codex" : DEVELOPERS.test(role) ? "claude" : "codex"
export function installedTypes(path = process.env.PATH) → Set<"claude"|"codex">   // 同步查 PATH 里的可执行文件
export function memberType({ asked, expertType, member, installed }) → type
//   1. asked（领导或用户给的）照用，不回退；
//   2. 否则 expertType（专家的 type）或 typeForRole(member)；
//   3. 第 2 步得到的默认值若未安装、另一种已安装，则用另一种（codex 没装 → claude）。
```

### 接入点（最小改动）

- `team.mjs` `checkMembers`：把 `const type = (BUILT_IN.includes(known?.name) && asked) || known?.type || asked;` 换成调用 `memberType(...)`，`installed` 在函数外算一次。其余不动（team.mjs 另一团队在改）。
- 自动加入的架构：`agents/experts/架构/expert.json` 保持 `claude`；组长、界面审美、代码审查的 `expert.json` 改为 `"type": "codex"`。
- `mcp.mjs`：`propose_team` 说明加一句规则；`members[].type` 说明改为“可省略：省略时按角色选，架构/开发/研发类用 claude，测试、审查、界面审美、组长等其他角色用 codex；另一种类型检查更容易发现问题；codex 没装时用 claude”。
- `agent-msg.sh` 的 `PROGRAM_FILES` 加 `roles.mjs`（以及 B 的 `prompts.mjs`）。
- 文档：`docs/agent-msg.md` 组队部分、`agents/experts/README.md`。

### 检查项

三个 Codex 专家的专长说明（写进 Codex 配置档 developer_instructions）和技能（界面审美 `skills/ui-aesthetics-review` 链接进专家的 CODEX_HOME/skills）在真实 Codex 下确实能加载；加载不了的写进回复。

## B. 成员确认框（#233）

### B1 感知：模块 `agents/mcp/agent-msg/prompts.mjs`（新）

- `daemon.mjs` 只加一行：启动时 `watchPrompts(store)`；它自己 `setInterval(PROMPT_TICK_MS=3000)`，对 `state.servers` 每个 tmux 服务器执行。
- 每轮：`tmux list-panes -a` 取有 `@agent_lead` 的面板（团队成员），`capture-pane -p`，判断是否停在确认框上（函数 `findPrompt(screen)`）：
  - 编号菜单：与 agent-msg.sh `screen_asks` 相同的正则 `^ *(❯|›|>) [0-9]+\. `；
  - **无编号菜单**（Claude 的信任框 “❯ No, exit / Yes, I trust this folder”）：有一行以 `❯ ` 开头、且画面有 `enter to confirm` 页脚（不分大小写）。只靠 `❯ ` 不行，Claude 的输入框也是它。
  - agent-msg.sh 的 `screen_asks` 同步加上无编号菜单的判断，两边用 tests/screens/ 的画面保证一致。
- 对话框 = 去掉空行后的可见画面（最多 12 行）；`id` = 对话框文字去掉光标标记（❯/›）后的 sha256 前 8 位，这样光标移动不改变编号；`options` = 菜单行列表（有编号用编号，无编号按出现顺序从 1 编号），以及当前选中的是哪一行。
- 同一面板同一 `id` 连续出现 ≥ `PROMPT_WAIT_MS=5000` 才通知，且只通知一次；消失后删除记录，再出现重新计时。记录存 `prompts.json`（state 目录）：`{ tmux, pane, id, team, member, leader, text, options, since, notified }`，供 answer 核对。
- 通知：经守护进程已有的 submit（`type: "notice", system: true`，发给成员的 `@agent_lead`），内容：团队、成员名和面板、对话框关键几行、选项、确认框编号 `id`、处理方法（AI中心“待处理”里点它去那个面板回答；当前设置允许时可用 `answer_prompt`）。侧边栏“待处理”照旧。

### B2 不弹出：继承已信任的钩子、预先登记团队工作区的目录信任

调查结论（研发 #293，codex 0.177.4 实测 + openai/codex 源码）：

- Codex 钩子信任存在**用户层** config.toml：`[hooks.state."<钩子文件路径>:<事件>:<组序号>:<handler 序号>"] trusted_hash = "sha256:<hex>"`。hash = 对 `{event_name, matcher?, hooks: [handler]}`（handler 补默认 `timeout=600, async=false`）做 key 排序、紧凑 JSON 的 SHA-256；路径不参与 hash，但参与 key，且不解析软链接。判定只看 key 对应的 hash 是否相同，与 cwd、git 根、项目信任无关。
- 因此**专家**的 CODEX_HOME（experts.mjs `codexHome`，hooks.json 是指向 ~/.codex 的链接）里，同样内容的钩子 key 变成 `<专家目录>/hooks.json:…`，每个专家目录第一次启动都会弹 “Hooks need review”。按新的类型规则组长、界面审美、代码审查都是 Codex 专家，这会经常发生。非专家的 Codex 成员用真实 ~/.codex，不受影响。
- 项目信任：Codex 和 Claude 的 git worktree 都**自动继承主仓库的信任**；主仓库没被信任时，Codex 的信任框写明 “Trusting will apply to the repository root”。`-c` 无法写含点的 key，只能写 config.toml。

决定：

1. **钩子继承（做）**：`experts.mjs` 加小函数 `hookHash(event, matcher, handler)` 和 `inheritHookTrust(home)`，在 `codexHome()` 末尾调用。对真实 config.toml 里每条 `"<real>/hooks.json:<ev>:<g>:<h>"`，按算法从**当前** `<real>/hooks.json` 重算同一位置钩子的 hash；只有与记录的 `trusted_hash` 完全相同、且 `"<home>/hooks.json:<ev>:<g>:<h>"` 还不存在时，才在真实 config.toml **末尾追加**这一条（值相同）。不重写文件、不改已有条目；写前写后都按 key 字符串检查，避免重复；只对 agent-msg 自己建的专家目录这样做。这与用户在该目录点 “Trust all” 时 Codex 写入的内容完全一样。内容不同或新出现的钩子照常弹框。
2. **目录信任（不预先登记）**：worktree 已继承主仓库的信任，主仓库已信任时无需写任何东西；主仓库未被信任是用户尚未做的决定，不替用户登记（Codex 的信任还会作用到整个仓库根）。此时由 B1 通知领导、用户处理。
3. 不用 `--dangerously-bypass-hook-trust` 等全局跳过。

### B3 领导代确认

- 设置：`team.json` 的 `"prompts": "notify" | "low" | "all"`，默认 `notify`。
  - 侧边栏设置页加一个小函数 `promptRows()`（三个选项，复用已有的 `choices`/`saveSettings`），只加这几行。
  - 命令 `agent-msg prompt-answers notify|low|all`：给用户在终端用；与 `reset` 一样，从 agent 面板运行就拒绝。MCP 不提供修改它的工具。
- MCP 工具 `answer_prompt`：参数 `{ member: 名字或面板, prompt: 通知里的确认框编号, choice: 选项编号 }`。经 `agent-msg.sh answer-prompt` → `node prompts.mjs answer`：
  1. 发起者必须是该成员的 `@agent_lead`（团队的领导），否则拒绝。
  2. 设置为 `notify`：拒绝，“只有用户能处理，请告诉用户”。
  3. 重新截屏：对话框还在且 `id` 与记录一致，否则拒绝“对话框已变化或消失”。
  4. 分类 `classify(text, pane)`：
     - `trust-dir`：Codex（“Folder access … Trust this folder?”）/ Claude（“Accessing workspace … Yes, I trust this folder”）的信任框，且面板目录在该团队自己的工作区（`@team_worktree` 的根）内，且所选是“信任/是”的选项，且框里**没有**写明信任会作用到更大的目录（Codex 的 “apply to the repository root”）——那等于替用户信任主仓库，一律交给用户；
     - `hooks-same`：钩子确认框，且用 B2 的 `hookHash` 确认该成员 CODEX_HOME 里每个钩子都在真实 config 里有相同内容的已信任记录（即继承本该生效的情况），且所选是 “Trust all and continue”；
     - 其他一律 `other`。
     `low` 只允许前两类；`all` 全部允许。拒绝时说明原因并提示交给用户。
  5. 按键：**不用数字键**（真实 Codex 的更新提示按数字会直接确认，Claude 的信任框没有编号）。从截屏得到当前选中行和目标行，发相应次数的 `Up`/`Down`，重新截屏确认光标已在目标行（不在就报告失败、不按 Enter），再发 `Enter`；3 秒内对话框消失或变成别的对话框算成功，否则报告失败并通知用户。
  6. 每次代确认（成功或按键失败）追加一行 `prompt-answers.jsonl`：`{ time, team, member, pane, summary, choice, by, level, result }`，并用 `notice` 通知用户（`all` 档同样通知）。侧边栏设置页在 `promptRows()` 下显示最近 3 条。

### 文件分工（A + B）

- 研发：`roles.mjs`（新）、`prompts.mjs`（新）、`experts.mjs`（hookHash、inheritHookTrust）、`team.mjs`（checkMembers 一处）、`daemon.mjs`（一行）、`mcp.mjs`、`agent-msg.sh`、`sidebar.mjs`（只加 `promptRows()` 和调用它的一行）、`agents/experts/{组长,界面审美,代码审查}/expert.json`、`agents/experts/README.md`、`docs/agent-msg.md`。
- 测试：`agents/mcp/agent-msg/tests/` 下文件（含 `fake-agent.mjs`：启动时和工作中的确认框；Codex 风格编号菜单、Claude 风格按数字直接确认、Claude 无编号信任框）。

## 完成标准（A + B）

- A：`typeForRole` 单元测试（架构/研发/开发/前端开发 → claude；测试/审查/界面审美/组长 → codex；名字中性看职责）；不给 type 时的默认；PATH 里没有 codex 时回退 claude；给了 type 照用；四个专家的类型（架构 claude，其余三个 codex）；`list_experts` 能看到。
- B：假 agent 启动时和工作中的确认框，领导各只收到一次通知，消失后再出现重新通知；三档：`notify` 全拒、`low` 只允许团队工作区信任框和相同钩子、`all` 全允许且通知用户；非领导调用被拒；agent 面板运行 `prompt-answers` 被拒；按键后对话框消失的检查（用方向键移动、光标不在目标行时不按 Enter；含无编号菜单）；钩子继承只对内容相同的生效、不重复追加、内容改过的不继承（临时 HOME/CODEX_HOME 模拟，hash 用研发 #293 的 python 算法交叉核对）。
- `syntax.sh`、`test.sh`、`team.sh`、`restore.sh` 通过，`git diff --check` 无输出。

---

# 设计：清理“等待回复”清单（任务 #390）

基线：本分支 66b43e9，不合并 main。单独提交。

## 核实的原因（daemon.mjs）

1. 只有“暂停”（team.mjs `pause`）调用 daemon 的 `drop` 清掉相关问题和待发消息；在“可恢复的团队”里删除（team.mjs `forget`）、关窗口、关面板、面板消失都不清。
2. 问题只有对方回复了**这个编号**才算 `answered`；换编号回复后旧问题永远开着，10 分钟后还会提醒用户（`remind`）。
3. 问题 24 小时（`KEEP_QUESTIONS_MS`）才过期。

## 改法

### 1. 删除团队时清（team.mjs `forget`，一处）

`forget(id)` 删除存档前，按存档里每个成员（和领导）的 `server`、`pane` 分组，对每个服务器发一次已有的 `{ action: "drop", tmux, panes }`。daemon 不在时不启动它（用 `request`，失败忽略）。关窗口、关面板、面板消失由第 3 项处理。待发消息的目标在提交时已解析成面板，“团队:成员名”的目标也被面板匹配覆盖。

### 2. 换编号回复后关掉被取代的旧问题（store.mjs / daemon.mjs）

- 一条回复（`job.type === "reply"`）送达、其问题 Q 标记 `answered` 时：同一 `tmux`、`sender === Q.sender`、`target === Q.target`、`created < 这条回复的 created`、仍开着（`delivered && !answered && !superseded`）的其他问题，标 `superseded = now`。
- `superseded` 的问题：不在侧边栏“等待回复”里显示，`remind` 不提醒，`type: auto` 选 `replyTo` 时不选它（`isOpen` 加 `!question.superseded`）；但如果对方之后仍回复它的编号，照常送达并记 `answered`。
- `agent-msg status` 里“open questions”同样排除 `superseded`。

### 3. 定期清掉面板已不在的问题（daemon.mjs + agent-msg.sh）

- agent-msg.sh 新内部命令 `agent-panes`：打印当前 tmux 里**正在运行 agent** 的面板 id（复用 `agent_kind` / `KIND_FORMAT`），一行一个。
- daemon 已有的每 `AGENT_MSG_CHECK`（默认 60 秒）一轮里，对每个服务器跑一次 `agent-panes`（失败则跳过这一轮，不清任何东西）：该服务器的问题和未在投递中的待发消息，若 **target** 不在列表里，或 **sender** 是面板 id（以 `%` 开头）且不在 `list-panes -a` 的全部面板里，就删掉。sender 是用户自己的 shell 时只要面板还在就保留。`tmux === "ssh"` 和远程（`host`/`remote`）的不动。
- 小函数 `dropGone(tmux, agentPanes, allPanes)` 放在 daemon.mjs（或新的小模块 `waiting.mjs`），便于单元测试。

### 4. 用户手动清空

- 命令 `agent-msg clear-waiting`：与 `reset` 一样，从 agent 面板运行就拒绝（`only the user may clear the waiting list`）。发 daemon 新 action `{ action: "clear-waiting", tmux }`：该服务器所有开着的问题标 `cleared = now` 并从清单删除；不动待发消息。daemon 不在时直接成功（清单本来就空）。
- 侧边栏：在“等待回复”标题行右侧加一个按钮，只在有问题时显示，两次点击确认（与删除可恢复团队的做法一样）：第一次显示 `! Clear?`，再点才运行 `agent-msg clear-waiting`；放在小函数 `clearWaitingButton()` 里，只加它和调用它的一处。
- 新界面规范（main 的 docs/sidebar-design.md）：危险按钮不放 emoji、以 `! ` 开头、`dangerButton` 样式、plain 时 `[! Clear]`。本分支没有 `ICONS`/`button()`/`dangerButton`，先用现有的 `warnButton` 样式和文字 ` ! Clear ` / ` ! Clear? `，集成团队合并时换成 `button("danger", "! Clear")`。

### 文件分工

- 研发：`daemon.mjs`、`store.mjs`、`agent-msg.sh`、`team.mjs`（forget 一处）、`sidebar.mjs`（clearWaitingButton 和一处调用、等待列表排除 superseded）、`docs/agent-msg.md`；需要时新建 `waiting.mjs`。
- 测试：`agents/mcp/agent-msg/tests/` 下文件。

## 完成标准

- 测试：删除可恢复团队后相关问题消失；直接关窗口、杀面板后（下一轮检查，测试可把 `AGENT_MSG_CHECK` 设小）问题和待发消息消失；换编号回复后旧问题标 superseded、不再显示、不再提醒，之后仍可回复它的编号；面板还在的问题不受影响（含 sender 是用户 shell 的）；agent 面板运行 `clear-waiting` 被拒；侧边栏按钮点两次后列表清空，点一次不清。
- `syntax.sh`、`test.sh`、`team.sh`、`restore.sh`、`repo.sh`通过，`git diff --check` 无输出。
- 与设计不同、已接受：面板还在但没有 agent 时，只删 created 超过 5 分钟（STARTING_MS）的，免得刚组队、成员还在启动时排队的任务被删；dropGone 签名为 dropGone(state, tmux, agentPanes, allPanes, now)，放在 waiting.mjs。

# 设计：bootstrap 可选软件、半路退出、缺 zsh 提示（任务 #771）

## 目标
1. Tailscale 默认不装：默认安装和 `--update` 都不装、不加 apt 源、不启用 tailscaled；已装的机器不卸载不动。`--only tailscale` 只装它（依赖照常展开）；新增 `--with NAMES` 在默认集合之外加装；`--skip tailscale` 照常可用。
2. 主流程任何一步失败都不能让 bootstrap 在 `set -e` 下直接退出：记失败、继续，最后有完整汇总、非零状态。
3. 没有 zsh 时明确提示默认 shell 没改和怎么装；`--link` 下也提示。

## 不做的事
- 不卸载已装的 tailscale，不改它的服务状态。
- 不改 tools.tsv 的八列格式。
- 不在本机做真实安装，不动用户系统。

## 1. 可选软件
- 新清单 `bootstrap/optional.tsv`：注释行 `# tool|reason`，每行一个默认不装的软件名和一句原因（tailscale|Private network; install on machines that need it）。常量 `OPTIONAL_MANIFEST="${BOOTSTRAP_DIR}/optional.tsv"` 定义在 bootstrap.sh。
- `bootstrap/lib/manifest.sh`：
  - `tool_optional NAME`：NAME 在 optional.tsv 里返回 0。
  - `validate_manifests` 增加：optional.tsv 每行 2 列、不重复、名字在 tools.tsv 里。
  - `validate_tool_filters` 同样检查 `WITH_TOOLS`。
  - `expand_tool_dependencies`：ONLY 非空时，先把 WITH 并入 ONLY 再展开（`--only a --with b` = 只管 a、b）；ONLY 为空时，对 WITH 里的软件展开依赖，依赖若本身是可选的就加进 WITH（默认的依赖本来就选中）。SKIP 始终优先。
  - `tool_selected NAME`（唯一判断入口，平台代码不改）：在 SKIP → 否；ONLY 非空 → 是否在 ONLY；否则可选且不在 WITH → 否；其余 → 是。
  - `list_manifest_tools`：加一列 DEFAULT，可选的显示 `no`，其余 `yes`（放在 PLATFORM 后）。
  - `print_install_plan`：计划末尾对未选中的可选软件打印一行 `Not installed by default: tailscale (add with --with tailscale)`（只列当前平台适用且未被选中的）。
- `bootstrap/lib/core.sh`：
  - 全局 `WITH_TOOLS=""`（bootstrap.sh 里与 ONLY/SKIP 一起声明）。
  - `parse_args` 支持 `--with NAMES` 和 `--with=NAMES`，不隐含 `--update`；`--link` 不能和 `--with` 同用（报错文字加上 --with）。
  - usage 加一行：`--with NAMES     Also install optional tools that are skipped by default (see --list).`
- 不在参数解析或平台代码里出现 tailscale 字样（network.sh、ubuntu.sh、macos.sh 里已有的 `tool_selected tailscale` 保持不变，它们自动跟着 tool_selected 走）。
- `bootstrap/workflow.sh` 收尾提示：已装（`need_cmd tailscale || -d /Applications/Tailscale.app`）照旧；没装时不再调用 print_missing_command_warning，改为 `print_status_header INFO "Tailscale is optional"` + 一句“Not installed by default.” + `print_command_hint "Install:" "./bootstrap.sh --only tailscale"`。

## 2. 不再半路退出
- `configure_git_identity`：先判断 git 能用（`command_runs git --version`，并与 `git_identity` 一样处理 macOS 只有占位 git 的情况：macOS 上 `xcode-select -p` 失败视为不可用）；不可用且用户填了名字或邮箱时，`record_install_failure "Git identity" "git is not available"` 并 `print_warning`，用 print_command_hint 给出 `git config --global user.name "<name>"`（填了什么就提示什么），返回 0。git 可用但 `git config` 本身失败时同样记失败、不退出。
- 审查 `main` 里所有不在 `run_optional_step` 里、在 `set -e` 下可能失败的调用（如 refresh_command_paths、ensure_npm_user_prefix、install_packages_*、install_manifest_npm_tools、install_lark_skills、link_dotfiles、set_default_shell_to_zsh、print_post_install_notes、warn_duplicate_installs、warn_outdated_tmux_server、print_phase_timings 以及它们内部直接执行的命令）。规则：要么保证不会失败（只读探测加 `|| true` 或 `|| return 0`），要么失败时 `record_install_failure` 后继续；不要用 `set +e` 整段关闭。逐项列在提交说明/回复里（函数名 + 怎么处理）。
- 前置检查（parse_args、validate_*、detect_os、--list、--dry-run）失败时立即退出是对的，不改。

## 3. 缺 zsh
- `workflow.sh` 新函数 `warn_missing_zsh`：打印 `print_warning "Default shell unchanged" "zsh is not installed, so the default shell was not changed."`，再按平台给命令：macOS `brew install zsh`，Ubuntu `sudo apt-get install zsh`，以及 `./bootstrap.sh --only zsh`。
- `set_default_shell_to_zsh`：先判断 zsh 是否存在，不存在时调用 warn_missing_zsh 后返回 0（不论是否交互）；其余逻辑不变。
- `--link` 模式：`main` 里 link_dotfiles 后，若没有 zsh，打印一行 `[INFO]`：链接已建，但没有 zsh，这些配置在装好 zsh 前不起作用，并给出安装命令（复用 warn_missing_zsh 的命令部分，可加参数区分 WARN/INFO）。
- 核实：links.sh 只链接 .zshrc/.zprofile 等 zsh 文件，不碰 bash 的 .profile/.bashrc/.bash_profile，所以没有 zsh 时 bash 登录不受影响；研发确认后写进回复。

## 4. 文档
- README.md：选项说明加 `--with`；软件列表、Tailscale 段落改为“默认不装，`./bootstrap.sh --only tailscale` 或 `--with tailscale` 加装”；第 69 行 `--skip tailscale,sshfs` 例子按新默认调整。
- CLAUDE.md 不改（结构没变；如研发认为 optional.tsv 应写进“项目结构”，可在 bootstrap 列表里加一行，由研发改）。

## 分工（文件不重叠）
- 研发：bootstrap.sh、bootstrap/optional.tsv（新）、bootstrap/lib/manifest.sh、bootstrap/lib/core.sh、bootstrap/workflow.sh、需要的 bootstrap/platforms/*.sh 和 bootstrap/custom/*.sh（只为第 2 项的退出问题）、README.md、CLAUDE.md。
- 测试：bootstrap/tests/smoke.sh；并负责跑所有检查。

## 完成标准
smoke.sh 新用例全部通过：
- `BOOTSTRAP_OS_OVERRIDE=ubuntu|macos ./bootstrap.sh --dry-run` 计划里没有 tailscale，末尾有 “Not installed by default” 那行；
- `--dry-run --only tailscale` 和 `--dry-run --with tailscale` 计划里有 tailscale 和 curl（两个平台）；`--with tailscale` 时其他默认软件也在；
- `--dry-run --skip tailscale` 退出 0；`--with nosuch` 报未知名字；`--link --with tailscale` 报错；
- `--list` 中 tailscale 的 DEFAULT 列是 no，git 是 yes；
- source 后把 git 定义成 `return 127` 的函数、设 GIT_NAME_ANSWER，`configure_git_identity` 返回 0、INSTALL_FAILURE_COUNT 加 1；
- 让 zsh 不可用（PATH 只含不带 zsh 的临时目录，或 command 包装）时 `set_default_shell_to_zsh` 输出含 WARN 和安装命令、返回 0；
- 收尾提示：没有 tailscale 时输出 `[INFO]` 而不是 WARN。
另跑：syntax.sh、`./bootstrap.sh --list`、`--dry-run --only tailscale`（本机和 BOOTSTRAP_OS_OVERRIDE=ubuntu/macos）、git diff --check。全部由测试成员跑，注明提交。

## 追加（领导通知 #774，同一任务）
A. 不再半路退出（扩大第 2 项）：
- `links.sh` 的 `link_dotfiles`：每次 `link_managed` 失败都 `record_install_failure "Link <目标>" "<原因>"` 并 `print_warning`（写明目标、原因和手动修法，如检查目录属主 `ls -ld <父目录>`），继续建其余链接；`--link` 模式最后照常 `print_bootstrap_result`，有失败返回非零。
- `installers/npm.sh` 的 `ensure_npm_user_prefix`：mkdir 等失败时记失败、返回 0，不让主流程退出。
- `main()` 里每个直接调用（refresh_command_paths、ensure_npm_user_prefix、ask_user_first、install_packages_*、install_manifest_npm_tools、install_lark_skills、link_dotfiles、configure_git_identity、set_default_shell_to_zsh、print_post_install_notes、warn_*、print_phase_timings）逐个确认，会退出的改为记失败、继续、汇总。
B. 不再静默跳过：
- `ask_git_identity`：git 不可用（含 macOS 没装命令行工具）时不问，打印一行说明会跳过、之后用 `git config --global user.name ...` 设；`configure_git_identity` 仍保留第 2 项的保护。
- `ensure_npm_user_prefix` 没有 npm 时：确认之后选中的 npm CLI 会 record_install_failure；若不会，补提示。
- `link_dotfiles` 里 yazi 插件：`tool_selected yazi` 但没有 `ya` 时 print_warning（插件没装、装好 yazi 后重跑 `./bootstrap.sh --link`）；没选 yazi 时仍静默。
- grep 全部 `|| return 0` 一类前提不满足就跳过的地方：凡是“用户选了这个工具却没装上/没配置上”的，都要 record_install_failure 或 print_warning，在汇总里看得到；没选的工具照旧静默。研发在回复中逐项列出。
- 测试（smoke.sh，BOOTSTRAP_SOURCE_ONLY=1 + 函数替身）：link_managed 对某个目标失败时 link_dotfiles 返回 0、其余链接照建、失败计数增加；ensure_npm_user_prefix 的 mkdir 失败不退出且记失败；git 不可用时 ask_git_identity 不读输入并打印跳过说明；选了 yazi 但没有 ya 时有 WARN。
- 与设计不同、已接受（研发 #778）：ensure_npm_user_prefix 同一原因只记一次失败（NPM_PREFIX_FAILED）；`npm config set prefix` 失败只 WARN（本次运行靠 NPM_CONFIG_PREFIX 仍生效）；修了 ubuntu.sh collect_apt_manifest_row 以 `a && b` 结尾、已装包让 set -e 退出的旧问题；ensure_codex_xauthority_bridge 失败由 link_dotfiles 记录。

# 设计：bootstrap 在 Ubuntu 20.04 上的兼容（任务 #808）

## 目标
- 在 ubuntu:20.04 容器里真实安装，得到每个已选工具的结果表；能修的换兼容来源，修不了的在 20.04 上明确跳过并 [WARN]，bootstrap 不失败退出。
- README 写支持的 Ubuntu 版本和 20.04 已知限制；CI 加一个 `container: ubuntu:20.04` 的 job。

## 不做的事
- 不在宿主机运行不带 --dry-run 的 bootstrap.sh 或 --link；不改宿主配置；不推送；不改写已有提交（在 86b9deb 之上追加提交）。
- 不为 20.04 写死版本号作为永久目标。

## 流程
1. 测试：容器真实安装 + 测试（结果表、原始报错）。容器约定：`docker run --name dotfiles-focal-<随机>`，仓库只读挂载到 /src 后 `cp -a` 到普通用户 dev 的 ~/dotfiles；dev 有免密 sudo（容器内）；前提只装 git curl ca-certificates sudo；`TZ`/`DEBIAN_FRONTEND=noninteractive`；非交互（stdin 非 tty）运行。用完 `docker rm -f`。
2. 架构：按结果表定每个问题的处理。
3. 研发：实现；测试在最终提交上复跑容器和宿主检查。

## 结构约定（修复怎么放）
- 版本信息：`bootstrap/lib/core.sh`（或 platforms/ubuntu.sh）新增通用函数 `os_release_version`（读 /etc/os-release 的 VERSION_ID）、`glibc_version`（`getconf GNU_LIBC_VERSION`，失败为空）、`version_at_least A B`；可被 BOOTSTRAP_UBUNTU_VERSION_OVERRIDE 覆盖以便 smoke 测试（只用于 dry-run/测试）。
- 需要某个最低系统才可用的工具：沿用“声明式清单”思路，新增 `bootstrap/requirements.tsv`：`tool|platform|requirement|value|fallback|reason`，例如 `neovim|ubuntu|glibc|2.32|skip|<原因>`。`tool_unsupported NAME` 读它；`tool_selected` 不变，安装入口（for_each 回调 / custom 入口）在 `tool_supported` 不满足时 `print_warning` + 不记失败（是已知限制）并跳过。fallback 取值只用通用的几种：`skip`、`apt`（改用 apt 包，包名放 value 后的列）、`musl`（Release 资产换 musl 名）。具体列由架构在看到结果表后定稿。
- dry-run 计划里对 20.04 上会被跳过/改用兜底的工具标注（例如 LABEL 后加 `(skipped on Ubuntu 20.04: <reason>)`）。

## 分工
- 测试：容器运行脚本放 `bootstrap/tests/ubuntu-focal.sh`（新，可重复执行：建容器、复制仓库、跑 dry-run/真实安装/健康检查/测试、输出结果表、删容器），以及 smoke.sh 新用例。
- 研发：bootstrap/ 下实现文件、README.md、.github/workflows/ci.yml。
- 架构：docs/design.md、结果表决策。

## 结果表后的决定（测试 #811，提交 5ea7912 上的容器运行）
20.04 真实安装：只有 node 和 neovim 本身装不上，其余失败（npm、codex、whiteboard-cli、lark-cli、lark-skills、agent-skills、syntax.sh 的 .mjs、agent-msg test.sh）都是缺 node 的连带结果。
- requirements.tsv 定稿为 4 列：`tool|requirement|minimum|fallback`。requirement 目前只有 `glibc`；minimum 是版本；fallback 是 `bootstrap/custom/` 里的函数名，或 `-` 表示只跳过并 [WARN]（不记失败，是已知限制，WARN 写原因和手动办法）。读取函数放 lib/manifest.sh：`tool_requirement_unmet NAME`（满足返回 1，不满足时把 fallback 放进全局 `TOOL_FALLBACK`）。glibc 版本取自 lib 的 `glibc_version`，可被 BOOTSTRAP_GLIBC_VERSION_OVERRIDE 覆盖（只用于测试/dry-run）。dry-run 计划行在 requirement 不满足时 LABEL 后加 `(glibc <x> < <min>: via <fallback>)` 或 `(skipped: needs glibc <min>)`。
- node：`node|glibc|2.34|install_node_official_tarball`（门槛以研发查到的 NodeSource 实际依赖为准）。兜底函数从 nodejs.org 官方 dist index 动态解析 NODE_TARGET_MAJOR（或满足 NODE_MIN_MAJOR 的最新版）的 linux-x64/arm64 tar.xz，装到 ~/.local/opt/node 并链接到 ~/.local/bin；若官方二进制本身也要求更高 glibc，则用 Node 项目的 unofficial-builds.nodejs.org 的 glibc-217 构建（同样动态解析）。不加 NodeSource 源。
- **修旧问题**：NodeSource 失败后“改用发行版 nodejs”的兜底仍会从 NodeSource 源拉包，必须先移除 NodeSource 源（或用 apt 的 `nodejs/<发行版>` 指定来源）再兜底。
- neovim：`neovim|glibc|<官方 tar 实际要求，测得 2.34>|install_neovim_compat`，兜底从 neovim 官方组织为旧 glibc 提供的构建（研发确认来源，如 neovim/neovim-releases）动态取最新版；找不到可信官方来源就用 `-`：跳过并 WARN。
- agent-mcp：没有 node 时不能静默打印 Added，要 record_install_failure（与 #771 的“选了却没装上要进汇总”一致）。
- ripgrep 11、fd 7 等 apt 旧版：只在 README 已知限制里说明，不处理。
- 测试成员现在就用官方 Node 二进制（脚本的测试专用 --node-tarball 选项，不改 bootstrap）补跑 agent-msg test.sh、team.sh 和 syntax.sh，尽早暴露 git 2.25 / tmux / python 问题；最终验收以 bootstrap 自己装的 node 为准。
- 已接受（研发 #814）：NodeSource 失败后删源再装官方二进制（发行版 nodejs 远低于 NODE_MIN_MAJOR，不当兜底）；node 门槛 glibc 2.34；通用入口 install_tool_or_fallback；CI 容器 job 额外装 zsh 和 setup-node（syntax.sh 需要）；修了 resolve_node_target_major 取到预发布（v27 alpha）的旧问题。
- git 2.25：agent-msg/repo-demo.sh 的 `-c init.defaultBranch=main`（2.28+）改为 init 后 `git symbolic-ref HEAD refs/heads/main`（研发）；tests/repo-fixture.bash 的 `git init -b main` 同样改（测试）。

# 设计：测试规则改为“团队只跑相关测试，全套只在集成合并后跑一次”（任务 #886）

用户原话：“各团队在自己分支上只跑跟自己改动相关的测试，不再跑全套；全套测试只在集成那一轮跑一次；推送后 GitHub CI 照常自动跑。”

## 规则文字（各处统一用这些意思，措辞可按上下文微调，但关键短语必须原样出现，测试会断言）
- 关键短语 K1：`只跑和本次改动相关的测试`；K2：`全套测试只在集成合并后跑一次`；K3：`推送后 GitHub CI 照常自动跑`。
- 组长/架构（team.mjs briefing 约 299 行）：
  “测试交给负责测试的成员跑，整理每个测试的最后一行和退出码；你和架构只看结果、做决定、汇报，不要自己占着时间等测试。在团队分支上只跑和本次改动相关的测试，不跑全套：改了哪个模块就跑对应的测试文件，改 bootstrap 跑 syntax.sh、smoke.sh 和对应的 --dry-run，一律加 git diff --check；派活时写明要跑哪几项、在哪个提交上跑、要贴最后一行和退出码。real-agents.sh 只在改了投递、屏幕识别或真实 agent 启动的代码时跑。全套测试只在集成合并后跑一次，推送后 GitHub CI 照常自动跑。研发改完后由测试成员在最终提交上重跑这几项。只有没有测试成员或它不可用（暂停、卡住）时才自己跑，并在汇报里说明原因。”
- 测试成员（约 304 行）：
  “如果你负责测试：只跑组长指定的、和本次改动相关的测试，不跑全套（全套测试只在集成合并后跑一次）；在组长指定的最终提交上跑，结果注明提交号、每个测试的最后一行和退出码。别的团队可能同时在跑测试，机器忙时可能出偶发失败：只对失败的那一项在机器空闲时重跑确认（最多 3 次，3 次都过记偶发，每次都失败才算真问题）。”
- 内置专家 架构/instructions.md、组长/instructions.md 的测试那一条：同上组长那条的意思（可简写，须含 K1、K2）。
- 集成（integration.mjs 说明、集成负责人/instructions.md、验证员/expert.json 的 description 和 role、验证员/instructions.md）：
  - 第 3 关改名“快检查”：在干净副本里只跑语法检查（项目的 syntax 脚本，如 bootstrap/tests/syntax.sh）和 `git diff --check <合入目标> <提交>`；分支自报的相关测试结果不重跑；不跑全套。
  - 第 5 关：全部分支合完后，在最终 integration 提交上跑一次全套（项目 CLAUDE.md/AGENTS.md/CI 写的那些，real-agents.sh 照旧在需要时跑）。同一轮里又登记新分支时，合进来后只在新的最终提交上再跑一次全套，不对中间提交各跑一次。须含 K2。
  - 偶发重跑：只重跑失败的那一项，最多 3 次。
  - integration.mjs 说明里写上 K3。
- docs/agent-msg.md：119 行一带和集成一节（约 260–275 行）同步，含 K1、K2、K3。
- 历史设计文档（delivery-design.md、integration-design.md、repo-isolation-design.md）不改正文，各在相关段落后加一行“（#886 起：团队只跑相关测试，全套测试只在集成合并后跑一次，见 docs/agent-msg.md）”。

## 分工
- 研发：agents/mcp/agent-msg/team.mjs、integration.mjs、agents/experts/{架构,组长,集成负责人,验证员}/ 下文件、docs/agent-msg.md、上述三份历史设计文档的注记。
- 测试：agents/mcp/agent-msg/tests/ 里断言旧文字的（repo.sh:68 断言“测试交给负责测试的成员跑”）随之更新；新增断言：组长/架构简报含 K1 和 K2，测试成员简报含 K1，集成说明（integration.mjs 导出的说明或集成负责人 instructions）含 K2 且不再含“单独跑全套”。放在已有的相关测试文件里（repo.sh、integration.sh 或 roles.sh，看简报和集成说明在哪个测试里能拿到）。

## 完成标准（本任务也按新规则，只跑相关项）
syntax.sh（bootstrap/tests/syntax.sh）、改了断言或新增断言的测试文件、integration.sh、roles.sh（专家文件改了）、`git diff --check`。不跑全套。

# 设计：修 CI 的 ShellCheck 和 Ubuntu 20.04 容器 job（任务 #914）

## 1. ShellCheck
- 本机用测试专用的临时 ShellCheck：从 koalaman/shellcheck 官方 GitHub Release 动态取最新版的 linux.x86_64 静态包，解到 scratch 目录，只通过 PATH 前置使用；不 sudo、不进 ~/.local/bin。
- 修掉 `shellcheck -S error` 报的全部问题；不改 syntax.sh 的判定。确需 `# shellcheck disable=SCxxxx` 时只加在那一行上并写原因。
- 文件边界：agents/mcp/agent-msg/tests/sidebar.sh 和 sidebar.mjs 属于界面重设计团队，若报错在那里，只记录，不改，回复里列出交给领导转。

## 2. focal 容器 job
- actions/setup-node 装的 Node（来自 actions/node-versions 的构建）在 glibc 2.31 上退出 127；bootstrap 自己的兜底（nodejs.org 官方 tar，必要时 unofficial-builds glibc-217）在 20.04 容器里已验证能跑（#828）。
- 改法：去掉 setup-node，改为在容器里运行 `./bootstrap.sh --only node`（走 requirements.tsv 的 install_node_official_tarball，版本动态解析），再 `echo "$HOME/.local/bin" >> "$GITHUB_PATH"` 并 `node --version`。这样 CI 同时验证了 20.04 上的 Node 兜底安装。注释写清为什么不用 setup-node。
- 若 `--only node` 在容器 root 下有问题（HOME、sudo），优先修 bootstrap 让它在 root 下也能工作，而不是在 CI 里绕开；无法修时再考虑直接 source 调用 install_node_official_tarball，并回复说明。
- 验证：本机 docker ubuntu:20.04 按 ci.yml 的步骤（root、DEBIAN_FRONTEND/TZ、先装前提再复制仓库）跑一遍：安装前提 → `./bootstrap.sh --only node` → syntax.sh → smoke.sh → `./bootstrap.sh --dry-run`；用完删容器。可以给 bootstrap/tests/ubuntu-focal.sh 加一个 `--ci` 模式复现这几步（测试成员的文件，由测试成员加）。

## 分工
- 研发：ShellCheck 报的源文件（除 sidebar.sh/sidebar.mjs）、.github/workflows/ci.yml、bootstrap/ 下实现（若需修 root 下的问题）。
- 测试：bootstrap/tests/ 下的测试脚本（syntax.sh 的判定不改；ubuntu-focal.sh 加 --ci）。

## 完成标准（相关测试）
带临时 ShellCheck 的 syntax.sh 通过（报告 warning 数）；smoke.sh；ubuntu-focal.sh --ci（容器内按 CI 步骤）通过；git diff --check。

## 追加：默认安装 GitHub CLI（领导 #918，排在 CI 修复之后）
- tools.tsv：`gh|brew|gh|gh|--version|macos|GitHub CLI|` 和 `gh|custom|github-release|gh|--version|ubuntu|GitHub CLI latest|`；Ubuntu 侧在 run_ubuntu_release_installers 里和 lazygit 等一样调用 `install_gh_ubuntu`（一行包装 install_github_release，与 install_tmux_ubuntu 同级）。dependencies.tsv：`gh|curl`。
- 资产：`gh_{version}_linux_amd64.tar.gz` / `gh_{version}_linux_arm64.tar.gz`，里面是 `gh_<v>_linux_amd64/bin/gh`；unpack_github_release 已用 find 找二进制，带目录的资产不用改。
- 通用能力扩展：install_github_release 支持可选的前置参数 `--checksums <资产名模板>`（同样替换 {version}），传给 unpack_github_release；后者下载该文件，取与资产名完全匹配的那行 sha256，用 `sha256sum`（Linux）或 `shasum -a 256`（macOS）校验下载的包，不匹配或找不到那一行就失败（不安装、不替换已有二进制）。不传时行为不变。gh 用 `--checksums "gh_{version}_checksums.txt"`。
- 已装判断：沿用 should_install_cmd / release_is_current（`gh --version` 输出 `gh version X.Y.Z (日期)`，现有正则能匹配）。本机已有官方 ~/.local/bin/gh：是最新时跳过；测试不得覆盖或删除它（真实安装只在容器里）。
- CI：ubuntu-install job 的 `--only` 列表和 “Run installed tools” 循环加 gh。
- README：软件列表加 gh，装完后运行 `gh auth login`。收尾提示（workflow.sh print_post_install_notes）加一条：有 gh 且 `gh auth status` 失败时 [NEXT] 提示 `gh auth login`。
- smoke.sh：--list 有 gh 两行；`--dry-run --only gh` 在 ubuntu/macos 下分别是 custom github-release 和 brew gh，且带 curl（ubuntu）；checksum 校验用替身（本地文件 + 假 checksums）测：匹配时安装、不匹配时失败且不替换已有二进制、找不到行时失败。
- 相关测试：syntax.sh（带 ShellCheck）、smoke.sh、--list、--dry-run --only gh（本机、ubuntu、macos）、git diff --check；容器里可加一次 `./bootstrap.sh --only gh` 真实安装验证。

## 改范围：不再支持 Ubuntu 20.04（领导 #934，用户决定“全部去掉，不再支持 20.04”）
本节替代上面 #808 设计和 #914 第 2 项（focal job）的内容；#808 那几节保留作历史，以本节为准。
- 删除：ci.yml 的 ubuntu-focal job；bootstrap/tests/ubuntu-focal.sh（含 --ci）；bootstrap/requirements.tsv、REQUIREMENTS_MANIFEST 及 validate_manifests 里的检查、tool_requirement_unmet、install_tool_or_fallback、dry-run 的 glibc 标注；lib/core.sh 的 glibc_version、os_release_version、version_at_least 和两个 OVERRIDE 变量（别处仍在用的保留并说明）；install_neovim_compat 和 neovim-releases；unofficial-builds glibc-217 路径（NODE_UNOFFICIAL_URL）；smoke.sh 里对应用例；README/AGENTS.md 里 20.04 的说明，README 改为“支持 Ubuntu 22.04 及以上”。
- 保留：node 版本解析只认正式版；agent-mcp 没有 node 时记失败；git symbolic-ref 写法和 /proc/PID/cmdline 的测试改动。
- 保留并收窄：NodeSource 失败后删掉它的源、改装 nodejs.org 官方 tar（install_node_official_tarball，去掉 glibc-217 部分）。理由：22.04+ 上 NodeSource 也会失败（网络、源或 key 出问题、新大版本的包暂缺），而发行版 nodejs 远低于 NODE_MIN_MAJOR，不能当兜底；官方 tar 是唯一能装上满足版本的办法。调用点只剩“NodeSource 失败”这一处，ubuntu.sh 里 node 和 neovim 恢复为直接调用原安装器。
- 其余照旧：SC1087 修复和 3 处 warning；gh 加进清单（含 --checksums）。
- 相关检查：syntax.sh（带临时 ShellCheck）、smoke.sh、--list、--dry-run（默认、--only node,neovim,gh；本机、ubuntu、macos）、git diff --check。不做真实安装。

# 设计：macOS bash 3.2 下 roles.sh 失败（任务 #979）
- 现象（CI run 50339012499，macOS）：roles.sh:26 `"$(roles "typeForRole({ name: '$name', role: '' })")"` 传给 node 的表达式变成 `typeForRole( role: '' )`。
- 做法：测试成员用 bash 3.2（docker 官方 `bash:3.2` 镜像，只拉这一个小镜像，用完删容器）复现并找根因；不改断言，把 agent-msg 测试里同类写法（`$( )` 里带 `{… , …}` 或中文变量的表达式）改为先赋给变量再传。这是测试文件的问题，只改 tests/。
- 若根因在被测程序（不是测试写法），停下告诉架构，转研发。
- 相关检查：roles.sh（bash 5 和 bash 3.2 各一次）、bootstrap/tests/syntax.sh、git diff --check；改了别的测试文件就加跑那几个。

# 设计：macOS 上 team.sh 失败（领导 #1098，run 50347504937）
- 现象：日志里 `./agents/mcp/agent-msg/tests/team.sh: line 720: previous�: unbound variable`，随后清理时报 `can't find pane: %2`，exit 1。
- 根因（产品无关，是 shell 写法在 macOS 上的问题）：macOS 的 bash 3.2 判断变量名用 libc 的 isalnum，macOS 的 libc 在 UTF-8 下把 0x80–0xFF 的单个字节当 Latin-1 字母（0xEF=ï、0xE2=â、0xE3=ã）。所以 `"#$previous）"` 里 `）` 的第一个字节 0xEF 被并进变量名，变成 `previous\xEF`，在 set -u 下报 unbound variable。Linux 的 glibc 不这样，所以本机和 Ubuntu CI 都通过。
- 修法：bash 脚本里变量后面紧跟非 ASCII 字符时一律写 `${var}`。grep 出的位置：
  - tests：team.sh:720、repo-cancel.sh:66/86/97、repo-fail.sh:52/66、repo.sh:60/109（测试成员）；
  - 产品：agents/mcp/agent-msg/repo-demo.sh:23/32/165/220/241/326/343（研发；用户在 macOS 上运行时同样会出错）。
- 防回归：bootstrap/tests/syntax.sh 增加一项检查——bash/sh 文件里 `$名字` 后面紧跟非 ASCII 字节就判失败，并打印文件:行（测试成员；这是收紧，不是放宽）。zsh 文件不在此列（zsh 有自己的多字节规则），但同样建议用 `${var}`。
- 相关检查：syntax.sh（新检查在修前应报出上面这些行）、team.sh、restore.sh、repo.sh、repo-cancel.sh、repo-fail.sh、tests/repo-demo.sh、git diff --check。

# 设计：macOS CI 的另外两处失败（领导 #1138，run 50352920648）
1. repo 组 `board\/buildroot on wrong branch`：tests/repo-large.sh:38 `"${REPO_PROJECTS/buildroot/board\/buildroot}"`。bash 3.2 在双引号里做 `${var/模式/替换}` 时不去掉替换串里的反斜杠，得到 `board\/buildroot`；bash 4.3+ 会去掉。测试写法问题，不是产品（repo.mjs 不经过 shell 替换）。同类：tests/repo-demo.sh:110 `${project/boards\//board\/}`（替换串同样带 `\/`）。修法：替换串放进变量，如 `local to=board/buildroot; "${REPO_PROJECTS/buildroot/$to}"`。防回归：syntax.sh 再加一项：bash 脚本里 `${名字/…/…}` 的替换部分含 `\/` 就失败。全仓库 grep 只有这两处，产品脚本里没有。
2. main 组 waiting.sh:196 “a replaced question was reminded”：AGENT_MSG_REMIND=3 秒，旧问题送达 3 秒后就到提醒时间；macOS 慢，回复新问题、把旧问题标 superseded 之前，提醒已经合理地发出。是时序问题，不是逻辑问题。修法：断言改为“标为 superseded 之后不再提醒”——`reminded` 为空，或早于 `superseded` 的时间；再等过一个提醒周期后，`reminded` 不变。这与产品承诺（被替换的问题不再提醒）等价，不是放宽；如果真有 superseded 之后的提醒，仍会失败。
- 相关检查：syntax.sh、repo-large.sh、tests/repo-demo.sh、waiting.sh（经 test.sh 或单独）、git diff --check。

# 设计：macOS 上 plans.sh 找不到 %2（领导 #1212，诊断 run 50365341181）
- 现象（bash -x 跟踪）：`member 架构`、`member 开发`、`member 测试` 都返回 `%2\n%4\n%3`；随后 `t send-keys -t '%2\n%4\n%3'` 报 `can't find pane: %2`，set -e 退出。
- 根因：tests/team-fixture.bash:104 `awk -v name="$1" '$2 == name'`。macOS 的 awk 比较字符串用 strcoll，测试设了 LC_ALL=en_US.UTF-8，而 macOS 的 UTF-8 排序规则把这些中文字符当成相等，所以三个中文名字互相“相等”，每个都匹配全部三行。Linux（C.UTF-8、gawk/mawk）不会。测试写法问题；产品里按名字比较的 awk 已经写了 `LC_ALL=C awk`（agent-msg.sh:168、402、403），不受影响。
- 修法：按名字比较的 awk 一律加 `LC_ALL=C`：tests/team-fixture.bash:104、tests/integration.sh:54（同样拿中文名比较，会在 macOS 同样失败）。不放宽断言。
- 防回归：syntax.sh 新增检查：agents/ 下的 bash 脚本里，`awk -v 变量=…` 且程序里有 `== 变量` 或 `!= 变量` 的行，必须带 `LC_ALL=C`。
- 相关检查：syntax.sh、plans.sh、layout.sh、restore.sh、integration.sh、git diff --check。
- 定案（测试 #1220 后）：检查不收窄。awk 用 `-v` 变量做 `==`/`!=` 比较的行一律加 `LC_ALL=C`，ASCII 值逐字节比较结果不变，而值会不会是中文从脚本上看不出来。所以另外 7 处也加：产品 agent-msg.sh:96、100、765、1192（研发）；tests/background.sh:8、browse.sh:15、repo-demo.sh:62（测试）。tests/repo.sh:125（中文标题）同类，接受。

# 设计：macOS 上 restore.sh “the archive is complete: got undefined 3”（领导 #1249，run 50373528191）
- 现象：restore.sh:127 暂停团队后 `sleep 3` 再读 teams.json，`paused` 没有，成员仍是 3 个。
- 根因（产品，丢失更新）：teams.json 的读改写没有互斥。`saveTeams`（archive.mjs:124，daemon 每分钟经 `team.mjs save` 调用，开团队等也调用）先 `loadArchive()`，再花时间 `ps`、找对话，最后按当时看到的 pane 重建整条团队记录（不带 `paused`）并写回。`pause`（team.mjs:~800）的顺序是 saveTeams → 写 `paused: true` → kill 成员。一个在 pause 之前开始、在它之后写回的 saveTeams（或 pause 写完、kill 之前开始的那次）会用没有 `paused` 的记录覆盖它。macOS 慢，时间窗更大，所以只在 macOS 出现；Ubuntu 也可能偶发。和模型功能无关（模型只是在 describe 里多了两个字段）。
- 修法（产品，研发）：
  1. archive.mjs 加 `withArchiveLock(fn)`：用 `teams.json.lock` 目录（mkdir 原子；超过 30 秒的旧锁视为残留并清掉），等锁最多 10 秒，超时抛错。导出它。
  2. `saveTeams` 的整个读、算、写放在锁里（锁内重新 `loadArchive()`，不用锁外读到的旧值）。
  3. `pause`：锁内 saveTeams 的逻辑完成后**先 kill 成员**，再在锁内读 archive、给这条加 `paused: true` 写回。成员不在了，之后的 saveTeams 看不到这个团队的 pane，只会原样保留记录（old 里的条目），不会再丢掉 `paused`。保持“一次 tmux 命令 kill 全部成员”。
     - 为避免 saveTeams 自己拿锁造成重入，抽出不加锁的内部函数 `saveTeamsLocked`，`saveTeams = () => withArchiveLock(saveTeamsLocked)`；pause 在一次 withArchiveLock 里调用 saveTeamsLocked 和检查，锁外 kill，再一次 withArchiveLock 写 `paused`。
  4. `forget`、`restore` 里对 archive 的读改写同样放进 withArchiveLock。
  - 告诉领导的消息、清掉计划标记、drop 请求的顺序不变。
- 测试（测试成员）：
  - restore.sh:127 的断言不放宽；把 `sleep 3` 换成按条件等待：等 teams.json 里 **id 为这个团队**的记录 `paused === true`（现在用 `const [team]` 取第一条，改成按 id 找），最多 20 秒。
  - 新增回归用例：暂停的同时在后台反复跑 `team.mjs save`（如 10 次、每次间隔 0.1 秒），暂停后这条记录仍是 `paused: true` 且成员 3 个。先在旧代码上确认会失败（或至少能复现覆盖；Linux 上若复现不了，在 saveTeams 里不能加延迟——就照实说明）。
- 相关检查：syntax.sh、restore.sh、team.sh、test.sh、git diff --check。

# 设计：macOS 上 layout.sh 侧边栏只剩 1 列（领导 #1291，run 50385672762）
- 现象：layout.sh:70 期望 204x50、侧边栏 10 列，实际侧边栏 1x49，成员占了其余 202 列。
- 根因（产品）：size.mjs `arrangeTeam` 在窗口尺寸变了之后，会把侧边栏设回 `@agent_msg_arranged` 里记下的旧宽度 `before`，用来撤销 tmux 改窗口大小时分给或拿走侧边栏的那部分宽度。但窗口很窄（18 列）时，daemon 每 3 秒一次的排版正好碰上，记下的是被挤扁的宽度 `sidebar=1`。窗口再变宽后，侧边栏进程的 restoreWidth 先把宽度设回（真实情况是 36，测试里用 `resize-pane -x 10` 模拟）。daemon 下一次排版时看到宽度和 before=1 不同，就把侧边栏又设回 1。restoreWidth 已经清掉了 squeezed 标记，不会再设一次，侧边栏就一直是 1 列。macOS 慢，窄窗口这一段更容易碰上 daemon 的那次排版，所以只在 macOS 出现。在 Linux 上让测试先等 daemon 排过 18x50 的窗口，就 100% 复现，输出和 CI 完全一样。用户把终端拉得很窄，3 秒后再拉宽，也会碰到。
- 修法（产品，研发）：
  1. size.mjs 导出 `SQUEEZED_WIDTH = 12`：侧边栏窄于它，就是被窄窗口挤扁的。
  2. `arrangeTeam` 只在 `before >= SQUEEZED_WIDTH` 时才设回 before；被挤扁的宽度不设回，宽度交给侧边栏自己的 restoreWidth。
  3. sidebar.mjs `restoreWidth` 里的 `width < 12` 改用从 size.mjs 导入的 `SQUEEZED_WIDTH`，两处用同一个阈值。在 size.mjs 开头的说明和 `arrangeTeam` 的注释里写明原因。
- 测试（测试成员，tests/layout.sh）：
  - 断言不放宽。把窗口拉回 204 之前（`client resize-window -x 204 -y 50` 那行之前），先按条件等待 `@agent_msg_arranged` 以 `18x50` 开头，最多 8 秒。这样 daemon 一定排过挤扁的窗口，把原来偶发的情况变成每次都会发生。
  - 在等到 `@agent_msg_arranged` 含 `204x50` 的循环之后、`resize-pane -x 36` 之前，再加一次 `check_grid work:small 4 204x50 attached 10`。daemon 排版之后侧边栏也必须仍是 10。
  - 先在旧代码上确认新用例会失败。
- 相关检查：syntax.sh、layout.sh 连跑 3 次、restore.sh（它先跑 layout.sh）、git diff --check。

# 设计：第十四轮 CI 的两处失败（领导 #1333，run 50396506835）
## 1. Real install (Ubuntu)：第二次 `--update` 后 agy 的 mtime 变了
- 结论：不是产品问题，是两次运行之间官方正好发布了新版本。
  - 第一次安装（21:56:07）下载了 123.7M 的包，装好后 `agy --version` 是 1.6.0（compare-versions 那张表里也是 1.6.0）。
  - 第二次运行（22:02:12）下载了 124.9M。现在的官方清单（AGY_MANIFEST_URL，查了 12 次都一样）是 1.6.1，它的包正好 124.904 MiB；在不联网的容器里运行这个包里的程序，`--version` 输出 1.6.1。
  - 所以第二次运行时清单已经是 1.6.1，release_is_current 拿 1.6.1 和已装的 1.6.0 比较，判为需要更新，这是对的。“健康且最新就跳过”没有被违反。
- 不改产品，也不改比较断言。重跑一次就会通过：现在两次运行都会拿到 1.6.1。
- 可选、需要领导或用户决定：把断言细化成“二进制变了，就必须是 `--version` 也变了”，以后正好碰上发布时不再误报。这会放松对“发布当天重复下载”的检查，所以先不做。

## 2. macOS team 组：evolve.sh 没有任何 fail 消息就以 1 退出
- 定位：CI 的 team 组按顺序跑 team、restore、integration、background、evolve。日志里 background 打印 passed 之后就没有 evolve 的输出，2 分钟后退出码 1。Ubuntu 上 evolve.sh 要跑 1 分 40 秒，所以是 evolve.sh 中途被 `set -e` 悄悄结束了。
- 最可能的一行：evolve.sh:268 `styled="$(t capture-pane -ept "$button" | grep -F '🌱')"`。
  - 前面 258–260 行关掉侧边栏再重开（`msg sidebar` 两次），然后 `button="$(sidebar)"`，没有等新侧边栏画出来。
  - `gone 'pending'` 在屏幕还是空白时也会立即通过。
  - 这时截屏里没有 🌱，grep 返回 1。这是一个赋值，所以 `set -e` 直接结束脚本，不打印任何东西。
  - macOS 上侧边栏重启慢，所以只在 macOS 出现。
- 修法（测试成员）：
  1. evolve.sh 第 260 行 `button="$(sidebar)"` 之后加 `wait_sidebar '🌱'`，和 232–233 行一样，先等新侧边栏画出来，再拒绝规则和检查。
  2. 第 268 行改成 `grep -F '🌱' || true`，没有匹配时由下一行的断言带着内容失败，不再悄悄退出。断言本身不变。
  3. team-fixture.bash 加 `trap '...' ERR`：被 `set -e` 结束时打印“脚本名: line N: exit S”，所有用 fixture 的测试以后都不会再悄悄失败。只是诊断。
- 相关检查：syntax.sh、evolve.sh 连跑 3 次、background.sh、git diff --check。

# 设计：第十五轮 CI 的两处 macOS 失败（领导 #1355，run 50402364081）
## 1. restore.sh:203 “the work tree was not made again”
- 根因（产品，竞争）：team.mjs `restore` 对每个成员并行调用 `ensureWorktree`（`Promise.all(saved.members…)`）。隔离组的架构和开发共用同一个工作区，于是两份 `git worktree prune` 和 `git worktree add` 同时跑在同一个仓库、同一个路径上：一个的 prune 会删掉另一个刚登记、还没检出完的工作区，另一个的 add 又因为路径已登记而失败。两个错误都被 `.catch(() => {})` 吞掉，结果目录不完整或没有。在 Linux 上用纯 git 复现：两份 prune+add 并行跑 30 次，有 2 次文件缺失；macOS 慢，更容易碰上。
- 修法（研发，team.mjs）：`restore` 先把成员的 worktree 规格去重，再用 `for … of` 依次 `await ensureWorktree(spec)`，不再并行。`ensureWorktree` 本身不变。
- 测试：restore.sh:203 的断言不变。这个竞争在 restore.sh 里只是偶发，不加新用例；修复后它就是确定的了。

## 2. sidebar.sh:255 “the sidebar process … is left after kill-session”
- 现象：新会话 four 里刚打开的侧边栏，kill-session 之后 15 秒进程还在。前面同一脚本里 kill-window、close.sh、q 三种关法都通过了。
- 侧边栏退出靠三条路：SIGHUP 时 paneGone() 为真就 quit；stdout 写失败时同样检查；refresh 每轮开头连续 3 轮 tmux 失败就检查。stdin 结束或出错没有处理。
- 本机（Linux）试验：kill-session 时 SIGHUP 在 tmux 删掉窗格之后才到，paneGone() 为真，进程立即退出。本机把 CPU 占满跑 sidebar.sh，也没能复现。
- 推断的 macOS 差别（没有 macOS 机器，未证实）：本机再试：忽略 SIGHUP 时，kill-session 后 stdin 触发 'end'，没有处理器，进程一直活着。所以侧边栏实际上只靠 SIGHUP 那一次检查退出。
  - 如果 macOS 上 SIGHUP 到达时窗格还在（和 Linux 的顺序不同），paneGone() 为假，这次 SIGHUP 就被忽略。
  - 剩下只有 refresh：刚启动的第一轮要跑 `agent-msg list --all`、loadMachines、daemon hosts，每个最长 20 秒，期间不会开始下一轮。所以 15 秒内没有任何路径让它退出。
  - 真实用户关掉会话后，也会留下孤儿 node 进程。
- 修法（产品，研发，sidebar.mjs）：
  1. `process.stdin.on("end")` 和 `process.stdin.on("error")`：都执行 `if (await paneGone()) quit();`。终端不在了，读就会结束，这一条不依赖信号顺序。
  2. SIGHUP：paneGone() 为假时，每 0.5 秒再查一次，最多 10 次（5 秒），窗格不在了就 quit。客户端离开时也会收到 SIGHUP，那时窗格一直在，多查几次也无妨。
  3. 不改 refresh 的超时。
- 测试（测试成员，sidebar.sh）：断言不变（15 秒内必须退出）。wait_ended 失败时多打印 `ps -o pid,ppid,stat,etime,args -p $pid`，下次 macOS 再失败时能看出进程状态。
- 相关检查：syntax.sh、sidebar.sh 连跑 3 次、test.sh（它调用 sidebar.sh）、git diff --check。
- 补充（本机满载跑 sidebar.sh 第 4 次失败在 152 行 “the sidebar ended after clients attached and detached”，pid 变了）：
  - 本机试过，tmux 对不存在的窗格 `display-message -p -t %99` 返回空输出、退出码 0。所以 `run` 返回 null，说明的是 tmux 命令本身失败了（负载下超时或启动失败），不是窗格不在了。
  - 现在 paneGone() 把 null 也当成“不在了”。客户端离开时的 SIGHUP 碰上一次失败的查询，侧边栏就会误退出。
  - 因此 quitWhenGone 只在查询成功、且结果显示窗格不在或已不是这个进程时才 quit。查询失败（null）就继续按 0.5 秒重查，10 次都失败（tmux 服务器多半已经没了）才 quit。refresh 里连续 3 轮失败再查的逻辑不变。

# 设计：共用的状态文件写入 state-io.mjs（领导 #1557，审查报告 22b929a 第 1 条）
## 目标和不做的事
- 目标：所有“临时文件 + rename”的写入改用一个函数，临时文件名每个进程不同；多个进程会“读-改-写”的文件加同一种锁。顺带修报告 §3 的 4 处：plans.json、team.json（设置）、rules.json/skills.json、Codex 专家 profile（experts.mjs:210）。
- 不做：不改文件格式、不改锁目录名（teams.json 仍用 `teams.json.lock`，升级途中新旧进程互斥照旧）、不给只有守护进程写的文件加锁（queue、history/events、ops、prompts、reviewing）、不改目录的 rename（experts.mjs:103/225/230、claude-trust.mjs:204 已有自己的临时名和检查）、不动 repo.mjs:491 和 integration.mjs:59（已是 pid 临时名，可改用 writeAtomic 也可不改，研发定，行为一样）。其他重构一律不做。

## 接口（新文件 agents/mcp/agent-msg/state-io.mjs，只依赖 node:fs 和 common.mjs 的 readJson）
```js
// Writes text to path through a temporary file of this process: `${path}.${process.pid}.tmp`,
// then rename. options as writeFileSync's (mode). Two processes never share a temporary file.
export function writeAtomic(path, text, options)
// The lock of a file is the directory `${path}.lock` (mkdir is atomic). One older than 30 s was
// left by a process that ended and goes; waiting more than 10 s throws
// `${basename(path)} is locked by another process`. Both return what fn returns.
export async function withFileLock(path, fn)    // waits with setTimeout(50); fn may be async
export function withFileLockSync(path, fn)      // waits with Atomics.wait(50); fn must be sync
// Under withFileLockSync: change(readJson(path, fallback)) and writeAtomic of the result
// (JSON.stringify(result, null, indent)); returns the result.
export function updateJson(path, fallback, change, { mode, indent } = {})
```
- 锁的常量和逻辑从 archive.mjs:31–51 原样搬来；`withArchiveLock(fn)` 保留为 `withFileLock(file("teams.json"), fn)`，错误文字保持“the archive of the teams is locked by another process”（研发可在 withFileLock 里接受可选的 message 参数）。
- 锁可嵌套但顺序固定：teams.json 在外、plans.json 在内（team.mjs pause 现在就是在 archive 锁内写 plans）。同一文件不要在锁内再锁一次（mkdir 锁不可重入，会等 10 秒后抛错）。
- common.mjs 加进 PROGRAM 清单：`state-io.mjs`；agent-msg.sh 的 PROGRAM_FILES 也加（两份清单本轮不合并）。

## 各处改法（研发）
| 文件:行 | 现状 | 改为 |
|---|---|---|
| archive.mjs:53 writeArchive、:66 writePlans | 固定 `.tmp` | writeAtomic；withArchiveLock 用 withFileLock |
| team.mjs plans 的读-改-写：pause（约 815，已在 archive 锁内）、remove（约 841）、plan()（约 859）、stale/task-arrived（约 864 起） | 无锁 | 每处 `loadPlans()…writePlans()` 包进 `withFileLockSync(file("plans.json"), …)`（中间没有 await，现状已确认）|
| team.mjs:182 writeOnce（model-once.json） | 固定 `.tmp`，无锁 | updateJson |
| sidebar.mjs:557 saveSettings、repo-settings.mjs:33 saveRepoSettings、sidebar-models.mjs:58 | 固定 `.tmp`，无锁 | updateJson(settingsFile, {}, …)；saveSettings 仍去掉 `free` |
| rules.mjs:51 saveRules，及每个 `loadRules()…saveRules()`（checkRound、propose 的 185–194 段、accept、reject、revoke、keep、edit） | 固定 `.tmp`，无锁 | saveRules 用 writeAtomic；每段读-改-写包进 `withFileLockSync(file("rules.json"), …)`；propose 里 await 在 load 之前，锁只包 185–194 的同步段 |
| skills.mjs:83 saveSkills，及每个 `loadSkills()…saveSkills()` | 同上 | 同上，锁 `file("skills.json")` |
| skills.mjs:339 checkSkillsRound（守护进程每轮结束调用） | load 和 save 之间有 `await runSelfcheck`（每个最多 10 秒） | 不能持锁等自检（会让 accept/reject 等 10 秒后抛错）：先在锁外读一次，对“在用、没改过、有 selfcheck、没有 user_input 步骤”的技能跑自检，得到 { id: 通过与否 }；再在 withFileLockSync 里重新 loadSkills()，按原逻辑走，用预先算好的结果代替 await。锁内才符合条件、锁外没算到的技能这一轮不跑自检，fails 不变。（研发 #1563 指出，架构同意）|
| team.mjs stale()（task-arrived） | load 和 write 之间有 `await show(...)` 取团队名 | 锁前先取好名字，锁内再 loadPlans…writePlans（#1563）|
| experts.mjs:210 Codex profile | 固定 `.tmp` | writeAtomic（整文件覆盖，不需要锁）|
| experts.mjs:91 codexHome（同一 Codex 专家被两个团队同时打开） | 先删再建 skills/、删旧链接再 symlink、把替换过的文件移到 diverged/，并发时 EEXIST/ENOENT（测试成员 #1565 在旧代码上 3 次复现 15 次 EEXIST） | 整个函数体包进 `withFileLockSync(dir, …)`（锁目录 `${dir}.lock`）。只有文件系统操作，持锁毫秒级；不改里面的逻辑 |
| models.mjs:87/143/149、ops.mjs:149、prompts.mjs:93、reviewing.mjs:30、retro.mjs:45、store.mjs:19/28、sidebar.mjs:1181 | 固定 `.tmp` | writeAtomic（不加锁）|
- 行为不变：写出的内容、mode、缩进都和原来一样。

## 回归测试（测试成员，只改 tests/ 和 .github/workflows/ci.yml）
- 新 tests/state-io.sh（node 段，不起 tmux）：
  1. writeAtomic：20 个子进程同时各写 50 次同一路径，没有 ENOENT，最后内容是某一次完整写入，目录里没有残留 `.tmp`。
  2. updateJson：20 个子进程各给同一文件的计数器加 1 共 50 次，最后正好 1000。
  3. 过期锁：预先建一个 mtime 早于 31 秒的 `x.lock`，updateJson 能拿到锁；新鲜的锁一直不放，withFileLockSync 约 10 秒后抛出含 “locked by another process” 的错误（等待用上限，不用固定 sleep 断言）。
  4. 设置：两组子进程同时分别调用 saveRepoSettings 和 sidebar-models 的保存（或直接 updateJson 改不同键，若前两者不便单独调用），两个键都在。
  5. rules/skills：并发调用 `rules.mjs accept`/`reject` 不同编号（用临时 AGENT_MSG_STATE_DIR 预置 rules.json），两条的状态都生效。
  6. plans：两个 `team.mjs plan` 不便单独起时，用 updateJson 在 plans.json 上并发写不同团队，两个团队都在（覆盖 writePlans 的同一函数）。
- experts-race.sh：加 Codex 专家并发准备同一 profile 的用例（对应 experts.mjs:210），没有 ENOENT，profile 完整。
- ci.yml：把 state-io.sh 加进 main 组。
- 相关检查：syntax.sh、state-io.sh、experts-race.sh、team.sh、restore.sh、evolve.sh、retro.sh、skills.sh、models.sh、sidebar.sh、test.sh、git diff --check。

## 分工
- 研发：state-io.mjs（新）、archive.mjs、team.mjs、sidebar.mjs、repo-settings.mjs、sidebar-models.mjs、rules.mjs、skills.mjs、experts.mjs、models.mjs、ops.mjs、prompts.mjs、reviewing.mjs、retro.mjs、store.mjs、common.mjs、agent-msg.sh（只加清单一项）。可选：repo.mjs、integration.mjs。
- 测试：tests/state-io.sh（新）、tests/experts-race.sh、.github/workflows/ci.yml。

## 完成标准
- `grep -n 'renameSync(.*\.tmp' agents/mcp/agent-msg/*.mjs` 除目录 rename 和 claude-trust 外为空。
- 上面的相关检查在最终提交上全部通过，贴最后一行和退出码。
