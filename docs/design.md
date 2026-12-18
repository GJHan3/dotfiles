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
