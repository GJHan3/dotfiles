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
  - `window_panes === "1"`：连续 `QUIT_ROUNDS` 轮都是 1 才退出（这个行为暂时保留，待用户确认）。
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
