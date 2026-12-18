# AI中心侧边栏界面设计

只由架构修改。实现与本文不符时，以本文为准；需要改设计，先找架构。

基线：`main`（已合并到 436c99c）。另一团队的三项改动已经在基线里：状态词英文化（idle/work/wait 等）、设置按钮在 Agent 标题行、最近消息默认折叠（▸/▾ 和失败数）。本设计在它们之上，不重做。

用户已确认：整体设计、领导头衔用 owner、codex 名字颜色偏蓝、机器页一台一行；图标用 emoji（只用稳定占 2 列的），按钮和状态文字用英文。

## 1. 目标和不做的事

目标
- 按钮、开关一眼能看出能点、点了会怎样、现在开还是关；去掉颜色也能分辨。
- 每一类东西配一个 emoji，成套、含义好猜；按钮和状态用英文短词；区块标题、说明、出错原因可保留中文。
- 宽度按显示列计算，不再错位：只用 `Emoji_Presentation=Yes` 的 emoji。
- 各页面统一标题、缩进、间距；36 列好看，宽面板（≥50 列）不散，窄时按固定顺序省略，图标最后省。
- 支持 `NO_COLOR`。

不做
- 不改功能、数据文件、消息协议，不改 `act`/`rightAct` 的行为和按钮所在的左右侧。
- 不加动画，不改刷新方式（仍是只在画面变化时重画）。
- 不改 tmux 状态栏、`agent-msg.sh`、`team.mjs` 等其他文件。
- 不处理 256 色降级（tmux 自己会把 RGB 降下来）。

## 2. 文件和分工

| 文件 | 负责人 | 内容 |
|---|---|---|
| `docs/sidebar-design.md` | 架构 | 本文 |
| `agents/mcp/agent-msg/markdown.mjs` | 开发 | 色表新增项、`wrapText`、`plain`/`plainColors`、`line()` 处理空色值 |
| `agents/mcp/agent-msg/sidebar.mjs` | 开发 | 全部界面改动 |
| `docs/agent-msg.md` | 开发 | 文中提到的按钮名、图标同步改成新的 |
| `agents/mcp/agent-msg/tests/*` | 测试 | 更新断言、补用例 |
| 意见 | 界面审美 | 只提意见，验收时看实际界面 |

## 3. 接口（markdown.mjs 新增导出）

```js
// NO_COLOR 存在且非空时为 true。
export const plain = Boolean(process.env.NO_COLOR);

// 把 color 表里每一项的 38;2;r;g;b、48;2;r;g;b、38;5;n、48;5;n 去掉，只留 1、4、7。
// 结果为空串的项保留为空串。plain 为 true 时，markdown.mjs 自己在定义完 color 后调用一次；
// sidebar.mjs 在它的 Object.assign(color, …) 之后再调用一次。
export function plainColors(): void;

// 按 wrapParts 的规则折行：行首不放，。、；：！？）》」』”’… 这些标点，英文词不拆开（超过整行宽度的词才拆）。
// hang 是第二行起的缩进列数。返回字符串数组，每行宽度 ≤ width。
export function wrapText(text: string, width: number, hang = 0): string[];
```

`line()`：色值为空串时不能输出 `\x1b[;m`。plain 时 `floor` 为空，`draw()` 里拼出的底色同理。

`wrap()` 保留不变（全文页、目录页当前路径仍逐字折行）。界面里的说明文字、职责、目标、专家说明一律用 `wrapText`。

`cells()` 不改：界面审美已验证本文所有 emoji 在 `cells` 和 tmux 3.8a 里都是 2 列。不带 U+FE0F 的文字样式字符（🏛 ⚙ ✎ ♛ ⚠ ✋ 等）在两边都算 1 列，但外层终端可能画成 2 列，所以禁止使用。

## 4. sidebar.mjs 内部约定

### 4.1 图标表

所有 emoji 集中在 sidebar.mjs 顶部一张表里，其他地方只引用 `ICONS.xxx`，不在代码里直接写 emoji（用户自己的窗口名、团队名除外）：

```js
const ICONS = {
  session: "💼", currentSession: "🚀", window: "🪟", hereWindow: "📍", team: "👥",
  idle: "🟢", work: "⏳", wait: "🔔", unknown: "❔",
  plan: "📋", todo: "⬜", doing: "⏳", done: "✅", blocked: "⛔",
  git: "🌿", dir: "📂", subdir: "📁", up: "🔼", role: "🎯", expert: "🎓",
  machine: "💻", on: "🟢", off: "⚪", connecting: "⏳", error: "❌",
  sent: "✅", queued: "⏳", expired: "⌛", failed: "❌",
  question: "❓", reply: "💬", notice: "📢", user: "👤",
  settings: "🔧", add: "➕", remove: "➖", back: "🔙", copy: "📎", edit: "📝",
  reset: "🔄", resume: "🔁", refuse: "🚫", open: "🚀",
  ask: "🔒", auto: "🤖", full: "🔓",
  lead: "⭐", arch: "📐", owner: "👑",
  proposal: "📨", idleTeam: "💤", checked: "✅", unchecked: "⬜", limit: "💬",
  prompts: "🙋", lowRisk: "🤝",
};
```

测试会检查表里每一项都满足 `/^\p{Emoji_Presentation}$/u`，并且 `widthOf` 为 2。

### 4.2 图标对照表

全部通过三项验证：a) `Emoji_Presentation=Yes`；b) `widthOf` = 2；c) 私有 tmux 3.8a 里光标移动 2 列。

| 旧 | 新 | Code point | 含义 |
|---|---|---|---|
| 🚀 | 🚀 | U+1F680 | 当前会话（不变） |
| 📁 会话 | 💼 | U+1F4BC | 其他会话 |
| 🪟 | 🪟 | U+1FA9F | 窗口（不变） |
| 🪟 当前窗口 | 📍 | U+1F4CD | 当前窗口，加 here 底色和 here 文字 |
| 👥 | 👥 | U+1F465 | 团队（不变） |
| ● | 🟢 | U+1F7E2 | idle |
| ◐ | ⏳ | U+23F3 | work |
| ○ | 🔔 | U+1F514 | wait，等你处理（行用 alert 底色） |
| · | ❔ | U+2754 | 未知状态 |
| 📋 | 📋 | U+1F4CB | plan（不变） |
| ○ 步骤 | ⬜ | U+2B1C | todo |
| ◐ 步骤 | ⏳ | U+23F3 | doing |
| ✓ 步骤 | ✅ | U+2705 | done |
| ⚠ | ⛔ | U+26D4 | blocked |
| 🌿 | 🌿 | U+1F33F | git 独立工作区（不变） |
| 📂 | 📂 | U+1F4C2 | 工作目录（不变） |
| 📁 子目录 | 📁 | U+1F4C1 | 目录页的子目录（不变） |
| ↑ 上一级 | 🔼 | U+1F53C | 上一级目录 |
| ✎ 职责 | 🎯 | U+1F3AF | 职责（只在成员卡；树里的职责行不加图标） |
| 🎓 | 🎓 | U+1F393 | 专家（不变） |
| 💻 / U+F233 | 💻 | U+1F4BB | 机器 |
| 已启用 | 🟢 on | U+1F7E2 | 机器开关：开 |
| 未启用 | ⚪ off | U+26AA | 机器开关：关 |
| 正在连接… | ⏳ connecting | U+23F3 | 连接中 |
| 出错 | ❌ error | U+274C | 不能连接 |
| ✓ sent | ✅ | U+2705 | 消息已送达 |
| … queued | ⏳ | U+23F3 | 排队中 |
| ✗ expired | ⌛ | U+231B | 过期 |
| ✗ failed | ❌ | U+274C | 失败 |
| 提问 | ❓ | U+2753 | 提问 |
| 回复 | 💬 | U+1F4AC | 回复 |
| 通知 | 📢 | U+1F4E2 | 通知 |
| 用户 | 👤 | U+1F464 | 用户 |
| ⚙ 设置 | 🔧 Settings | U+1F527 | 设置页 |
| ＋ | ➕ | U+2795 | 添加：Member / Lead / Machine |
| ✕ 删成员 | ➖ | U+2796 | 删除成员（卡片顶边） |
| ← 返回 | 🔙 Back | U+1F519 | 返回 |
| 复制全文 | 📎 Copy | U+1F4CE | 复制 |
| 改 / 改名字 / ✎ 输入路径 | 📝 Edit / 📝 Rename / 📝 Type path | U+1F4DD | 编辑 |
| 清零 | 🔄 Reset | U+1F504 | 清零计数 |
| 恢复 | 🔁 Resume | U+1F501 | 恢复团队 |
| 拒绝 | 🚫 Refuse | U+1F6AB | 拒绝申请 |
| 打开 N 个 | 🚀 Open N | U+1F680 | 打开团队 |
| ✋ 询问 | 🔒 ask | U+1F512 | 权限：照常询问 |
| 🤖 自动 | 🤖 auto | U+1F916 | 权限：自动（不变） |
| 🔓 完全 | 🔓 full | U+1F513 | 权限：完全（不变） |
| 成员确认框 | 🙋 | U+1F64B | 设置页“成员确认框”标题（集成时补） |
| 只通知 | 📢 Notify | U+1F4E2 | 确认框：只通知领导（复用 notice） |
| 低风险 | 🤝 Low risk | U+1F91D | 确认框：领导可代答低风险的（集成时补） |
| 全部 | 🔓 All | U+1F513 | 确认框：领导可代答全部，选中时警告色（复用 full） |
| ★ | ⭐ | U+2B50 | lead，组长 |
| 🏛 | 📐 | U+1F4D0 | arch，架构 |
| ♛ Leader | 👑 | U+1F451 | owner，打开团队的领导 |
| 组队申请 | 📨 | U+1F4E8 | 组队/加人申请 |
| 💤 | 💤 | U+1F4A4 | 全队待命（不变） |
| ✓ 选中成员 | ✅ | U+2705 | 复选：选上 |
| （无） | ⬜ | U+2B1C | 复选：没选 |
| ✓ 专家选中 | ✅ | U+2705 | 列表选中项（加 onCard 底色） |

不加 emoji 的按钮：`Review`、`Cancel`、`Pause`、`Pick`、`Change`、`Connect`、`Use this`、`Leader dir`、`Home`、`! Pause`、`! Delete`、`! Delete?`。危险按钮不放 emoji。

保留的 1 列符号：`▌` 标题条、`▎` 消息卡竖条、`▸ ▾` 折叠、`▓ ░` 进度、`├ └ │ ─` 树线、`…` 省略、`·` 宽面板填充。

文字对照：查看并决定→`Review`；拒绝→`🚫 Refuse`；打开 N 个→`🚀 Open N`；打开（不可用）→`🚀 Open`（次要样式）；取消→`Cancel`；树里的暂停→`Pause`；确认框的暂停→`! Pause`；删除/确认删除？→`! Delete`/`! Delete?`；恢复→`🔁 Resume`；改→`📝 Edit`；清零→`🔄 Reset`；改名字/改团队名→`📝 Rename`（成员卡里是名字后的 📝）；选专家/更换→`Pick`/`Change`；选这里→`Use this`；领导的目录/主目录→`Leader dir`/`Home`；确定连接→`Connect`；复制全文→`📎 Copy`；已复制→`✅ Copied`；复制失败→`❌ Copy failed`；重新开始→`new`；暂停于→`paused`；没有（等待回复）→`none`；没有 agent→`no agents`；不用专家→`none`；滚轮查看更多 ↓/↑→`v more`/`^ top`；↑ N 条更新的→`^ N new`；↗ 窗口 n 面板 m→`-> n.m`（link）。设置页 `Team`/`Other` → “同一团队”“其他”。

### 4.3 用法规则

- emoji 只放在行首（这一行是什么）或按钮里。右侧状态列一律英文词（idle/work/wait/?/here/current/on/off/error/now/时间），不和 emoji 混在同一列。机器页右侧开关整列都是“emoji + 英文词”，也是一致的。
- emoji 后固定空 1 格；同一层级的行都有 emoji，名字从同一列开始。
- 树里的职责行不加图标，dim 文字，缩进对齐到名字。
- 头衔：宽度 < 44 列时只显示 emoji（`⭐📐👑`），≥ 44 列时显示 `⭐lead 📐arch 👑owner`；颜色 dim，不用 wait 色。
- 颜色只表示语义：`wait` 只用于“等你处理”；emoji 的颜色来自字体，不再额外着色。

### 4.4 按钮

所有按钮经过同一个函数生成，不再在各处手写 `["onButton", " 打开 "]`：

```js
// kind: "primary" | "secondary" | "danger" | "warn" | "on" | "off"
// icon: ICONS 里的 emoji 或 ""；act: 一行里有多个按钮时，part 自己的点击动作。
// 返回 part：[style, text] 或 [style, text, act]。
const button = (kind, label, { icon = "", act } = {}) => …
```

- 文字：彩色模式 ` ${icon && icon + " "}${label} `，plain 模式 `[${…}]`，宽度相同，点击区域不变。
- 样式：primary=`onButton`，secondary=`offButton`，danger=`dangerButton`（新增：加粗 27,29,43 字，底 255,117,127，label 以 `! ` 开头），warn=`warnButton`（只用于选中的 full），on/off 是机器和 git 隔离的开关（`🟢 on` / `⚪ off`）。
- 主按钮在右、次要按钮在左，保持现状。
- 窄时按钮的省略见 4.7。

分段选择（ask/auto/full，`choices`）：每段是一个按钮，选中为 primary（full 为 warn），其余 secondary，段间 1 格；plain 时选中段写 `[🤖 auto]`，其余 ` 🔒 ask `。`LEVELS` 去掉中文名，名字就是 ask/auto/full，图标见 ICONS，说明文字保留中文。

### 4.5 色表（sidebar.mjs 顶部）

- 新增 `dangerButton`；`dangerCard: 48;2;60;34;44`（暂停确认框底色）。
- `here` 改为 `48;2;30;54;72`。
- `codex` 改为 `38;2;100;200;230`，和 `on` 区分开。
- 之后 `if (plain) plainColors();`。

### 4.6 标题、返回、版式

- `heading()`：去掉 `◆ `，第 1 列画 `▌`（title 色），标题从第 2 列开始；页面标题可以带 emoji（`▌🔧 设置`、`▌📨 组队申请`、`▌💻 选择要互联的机器`）。
- `back`：`🔙 Back`，次要按钮样式。
- 区块内容从第 2 列开始；按钮和状态词右侧留 1 格。
- 区块之间空 1 行，标题和内容之间不空行；卡片之间只靠阴影 `▀`。
- 线框只用于要做决定的地方：组队申请卡、成员卡、确认框（暂停、机器连接）、展开的可恢复团队。
- 组队页和成员卡的字段用 emoji 作标签（👥 团队名、👑 领导、📂 目录、🌿 git、🎯 职责、🎓 专家），正文从 emoji 后同一列开始，折行对齐到这一列；“默认”保留中文标签。
- 路径只占一行：家目录换成 `~`，放不下时从中间省略成 `~/…/倒数第二级/最后一级`，仍放不下再截断左边。新增 `shortPath(dir, width)`。
- 宽于等于 50 列：树里窗口行和 agent 行用 dim 色 `·` 填空白（`fill: "·", fillStyle: "dim"`）；职责接在名字后面同一行，超长截断；说明文字折行宽度最多 56 列。

### 4.7 窄面板省略顺序

宽度不够时依次省略，直到放下：

1. 右侧时间（1m ago、07:06）
2. 职责只留 1 行，末尾加 `…`
3. 头衔的英文词（36 列时本来就只显示 emoji）
4. `current` / `here` 文字（🚀 📍 和 here 底色还在）
5. 机器后缀 `· host`
6. 计划的当前步骤行（📋 进度行保留）
7. 带 emoji 的次要按钮只留 emoji（`🔧 Settings`→`🔧`，`➕ Machine`→`➕`，`📝 Edit`→`📝`，`📎 Copy`→`📎`）；主按钮和危险按钮至少留一个英文词（`🚀 Open 3`→`🚀 Open`，`! Pause` 不变）
8. 名字截断加 `…`

任何宽度都保留：行首 emoji、名字的第一个字、右侧状态词、主按钮和危险按钮的文字。

### 4.8 各区块

- **Agent 树**（`build` 内 `tree`）：会话行 `🚀`/`💼` + 名字 + `─` 填到右边，当前会话右侧 `current`；窗口行 `🪟`，当前窗口 `📍` + here 底色 + 右侧 `here`；团队窗口 `👥`，右侧 `Pause` 次要按钮（rightAct 不变）；agent 行 `🟢/⏳/🔔/❔` + 名字 + 头衔 emoji，右侧状态词；wait 行 alert 底色；没有职责时 `+ role`（link，点击行为同现在的“✎ 写职责”）。
- **计划行**（`planRows`）：`📋 ▓▓░░░ 1/3`，右侧 `blocked`(bad) / `stale`(wait) / 时间；下一行是当前步骤 `⏳/⛔ 步骤`；全队待命 `💤 全队待命，等你派任务`（wait）。
- **计划页**（`buildPlan`）：步骤前用 ⬜/⏳/✅/⛔。
- **组队申请卡**（`build`）：wait 框，首行 `📨 组队申请 名字`，右侧 `N 人`；按钮 `Review`（primary）。
- **组队页**（`buildTeam`）：见第 6 节；`isolation` 为 `🌿 git 独立工作区` + 开关。底部 `🚫 Refuse`（secondary）/ `🚀 Open N`（primary，缺东西时 secondary 的 `🚀 Open`）。
- **成员卡**（`memberCard`）：7 行（职责折成 2 行时）。首行 `✅`/`⬜` + 名字 + 头衔 + `📝`（part 自己的 act：改名字）+ 右侧 `type >`（次要，替换 ⇄）；`🎯` 职责；`📂` 路径（`shortPath`）；`🎓` 专家（右侧 `Pick`/`Change`）；权限 `choices`；选中档位说明。卡片顶边右侧 `➖`（删除）。架构卡：第二行 dim “团队自带，不能删除”，没有 🎓 行和 ➖。没选上的成员名字 dim、卡片用普通底色。不再有空行和单独的“改名字”行。
- **设置页**（`buildSettings`）：见第 6 节。
- **机器页**（`machineCard`/`buildMachines`）：一台一行 `💻 名字` + 右侧开关（`🟢 on`/`⚪ off`/`⏳ connecting`/`❌ error`）；出错时下一行缩进写原因；待确认的那台展开成 card 底线框（`连接 💻 名字？`、说明、`Cancel` / `Connect`）。点行的行为不变。
- **其他机器区块**（`build`）：`💻 名字`，右侧英文词 `on`/`error`/`…`/`no agents`。
- **专家列表**（`buildExperts`）：`🎓 名字`，选中项整行 onCard 底色、右侧 `✅`；“不用专家”写 `none`；说明用 `wrapText`。
- **目录页**（`buildBrowser`）：`Leader dir`、`Home`、`🔼 ..`、`📁 名字`、底部 `📝 Type path` / `Use this`。
- **可恢复的团队**（`closedTeamRows`）：收起 `👥 名字 👑+N`，右侧 `🔁 Resume`；展开见第 6 节。
- **暂停确认**（`pauseRows`）：dangerCard 底或 wait 框，`Cancel` / `! Pause`。
- **等待回复 / 排队中 / 最近消息**：卡片首行 `状态 emoji #id 类型 emoji 类型名`，如 `✅ #5 💬 回复`；等待回复和排队卡片首行 `❓ #4 路由`；失败数 `❌ N`。
- **全文页**（`buildMessage`）：`🔙 Back`、`📎 Copy`、`✅ Copied` / `❌ Copy failed`；首行左边 `💬 回复 #5`（类型 emoji + 中文类型名），右侧状态 `✅ sent` / `⏳ queued` / `⌛ expired` / `❌ failed`（emoji + 英文词）。
- **计划页**的“目标/当前”标签、“团队加人申请”“组队申请”等区块标题保留中文；页面标题前加 📨。

### 4.9 NO_COLOR

plain 时所有 ANSI 颜色去掉，只留加粗/下划线/反显。emoji 的颜色来自字体，不受影响，也不去掉。按钮靠 `[ ]`，主按钮加粗，危险按钮有 `!`；只靠颜色区分的 emoji（🟢/⚪、❌）后面一律跟英文词；wait 行有 🔔 和 wait；当前窗口有 📍 和 here。线框和阴影保留。

## 5. 完成标准

1. `./bootstrap/tests/syntax.sh`、`agents/mcp/agent-msg/tests/test.sh`、`team.sh`、`restore.sh` 全部通过；`git diff --check` 无输出。
2. sidebar.mjs 里 emoji 只出现在 `ICONS` 表；不再有 🏛 ⚙ ✎ ♛ ⚠ ✋ U+F233 和旧的中文按钮文字（区块标题、说明文字除外）。
3. 测试新增并通过：
   - `ICONS` 每项满足 `Emoji_Presentation` 且 `widthOf` 为 2。
   - 36 列下 Agent 树、成员卡、组队页、设置页、机器页每行显示宽度等于面板宽度，右框线和右侧状态列对齐。
   - 60 列下树行用 `·` 填充，职责在同一行，头衔带英文词。
   - `NO_COLOR=1` 下屏幕没有 `38;2`/`48;2`，按钮显示为 `[🚀 Open 3]`、`[🟢 on]` 等，点击它们行为不变。
   - wait 状态显示 🔔 和 wait，未知状态 ❔；暂停确认按钮是 `! Pause`，删除第二次点击前为 `! Delete?`。
   - 成员卡不超过 7 行（职责 2 行时）；长路径只占一行并含 `…`；`wrapText` 行首没有中文标点、英文词不被拆开。
   - 原有点击用例（打开/拒绝/恢复/暂停/选择机器/设置/复制/改名字）换成新文字后仍通过。
4. 架构对照本文逐节检查；界面审美在 36 列和 60 列各看一遍实际界面无异议。

## 6. 草图（36 列，已按显示宽度对齐）

### Agent 树
```
╭─────────────────────────────────╮
│ 📨 组队申请 界面重设计-超长… 3 人│
│ 重新设计侧边栏界面，按钮卡片    │
│ 状态都更好看，图标尽量用英文    │
│                         Review  │
╰─────────────────────────────────╯
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀

▌Agent 6               🔧 Settings
 🚀 工作 ────────────────── current
 ├ 📍 0:claude                here
 │ └ 🟢 claude 👑             idle
 │      + role
 └ 👥 2:贪吃蛇               Pause
   📋 ▓▓░░░ 1/3             1m ago
      ⏳ 写蛇的移动和碰撞检测逻辑
   ├ 🟢 架构 ⭐📐             idle
   │    设计整体结构，划分模块和接口
   ├ 🟢 测试                  idle
   └ ⏳ 开发                  work
        写代码
 💼 很长的会话名字-backend-… ──────
 ├ 🪟 0:codex
 │ └ 🔔 codex                 wait
 └ 🪟 1:🎮游戏窗口
   └ ❔ agy                      ?

▌可恢复的团队 1
 👥 贪吃蛇 👑+3          🔁 Resume

▌其他机器               ➕ Machine
 💻 devbox                      on
 💻 lab                      error
    SSH 密钥登录失败

▌等待回复 1
▎❓ #4 贪吃蛇:架构 → 测试      now
▎请看一下 测试计划，这是一条很长…

▌最近消息 5                ❌ 1  ▸
```
团队全体 idle 时，团队行下面多一行 `   💤 全队待命，等你派任务`（wait 色）。

### 组队申请页
```
 🔙 Back

▌📨 组队申请              3 / 3 人
  👥 界面重设计-超长…    📝 Rename
  👑 claude
  默认    🔒 ask [🤖 auto] 🔓 full
  📂 ~/…/scratchpad/ui/项目
  🌿 git 独立工作区         ⚪ off
  重新设计侧边栏界面，按钮卡片状态
  都更好看，图标尽量用英文

  （成员卡 ×3）
 ➕ Member   ➕ Lead

  点名字选择或取消，点 ➖ 删除。每
  个成员都会消耗额度
 🚫 Refuse               🚀 Open 3
```

### 成员卡
```
╭───────────────────────────── ➖ ╮
│ ✅ 开发 📝             codex >  │
│ 🎯 按设计实现，只改             │
│    sidebar.mjs                  │
│ 📂 ~/…/scratchpad/ui/项目       │
│ 🎓 none                   Pick  │
│ 🔒 ask [🤖 auto] 🔓 full        │
│ 多数直接做，有风险时才问        │
╰─────────────────────────────────╯
╭───────────────────────────── ➖ ╮
│ ⬜ 测试 📝            claude >  │
│ 🎯 写测试                       │
│ 📂 ~/…/scratchpad/ui/项目       │
│ 🎓 代码审查             Change  │
│ 🔒 ask  🤖 auto [🔓 full]       │
│ 什么都不问，能改任何文件        │
╰─────────────────────────────────╯
╭─────────────────────────────────╮
│ ✅ 架构 ⭐📐 📝       claude >  │
│ 团队自带，不能删除              │
│ 🎯 负责整体设计：写设计文档，   │
│    划分模块、接口和每人负责的…  │
│ 📂 ~/…/scratchpad/ui/项目       │
│ 🔒 ask [🤖 auto] 🔓 full        │
│ 多数直接做，有风险时才问        │
╰─────────────────────────────────╯
```
（`[ ]` 只在草图里表示选中的那一档；彩色模式下选中段是 primary 底色，plain 模式下才真的显示 `[ ]`。）

### 暂停确认
```
 └ 👥 2:贪吃蛇               Pause
╭─────────────────────────────────╮
│ 👥 暂停「贪吃蛇」？             │
│ 1 人还没空闲，会被打断。关闭 3  │
│ 个成员，对话保留，以后在“可恢   │
│ 复的团队”里恢复                 │
│  Cancel                ! Pause  │
╰─────────────────────────────────╯
```

### 设置页
```
 🔙 Back

▌🔧 设置

  💬 消息上限
  两个 agent 之间，一段时间内最多
  互发几条消息。0 表示不限制
  计数时长        30 分钟  📝 Edit
  同一团队         不限制  📝 Edit
  其他              30 条  📝 Edit

  正在计数 0 对           🔄 Reset
  ✅ 已保存，下一条消息起生效

  👥 组队默认权限
  🔒 ask [🤖 auto] 🔓 full
  多数直接做，有风险时才问
```

### 机器页
```
 🔙 Back

▌💻 选择要互联的机器         1 / 4
  来自 ~/.ssh/config，点一行切换

 💻 devbox                   🟢 on
 💻 gpu-server-with-a-ve…   ⚪ off
 💻 build            ⏳ connecting
 💻 old-box               ❌ error
    SSH 密钥登录失败
```
待确认的那台展开成卡片：`连接 💻 lab？`、`需要时会在那里安装 agent-msg`、`Cancel` / `Connect`。

### 消息列表（展开）
```
▌最近消息 5                ❌ 1  ▾
▎✅ #5 💬 回复               07:06
▎贪吃蛇:测试 → 架构
▎ok

▎⏳ #4 ❓ 提问               07:06
▎贪吃蛇:架构 → 测试
▎请看一下 测试计划，这是一条很…

▎❌ #3 📢 通知               07:05
▎工作:claude → 贪吃蛇:开发
▎对方已关闭
```

### 可恢复团队（展开）
```
╭─────────────────────────────────╮
│ 👥 贪吃蛇    paused 12-18 07:07 │
│ 架构 ⭐📐                   new │
│ 测试                        new │
│ 接着原来的对话打开，每人消耗    │
│ 一点额度。没做完的任务要重新派  │
│  ! Delete            🔁 Resume  │
╰─────────────────────────────────╯
```

### 宽面板 60 列
```
▌Agent 6                                       🔧 Settings
 🚀 工作 ────────────────────────────────────────── current
 ├ 📍 0:claude ······································ here
 │ └ 🟢 claude 👑owner ······························ idle
 └ 👥 2:贪吃蛇  📋 ▓▓░░░ 1/3  1m ago                 Pause
      ⏳ 写蛇的移动和碰撞检测逻辑
   ├ 🟢 架构 ⭐lead 📐arch  设计整体结构，划分… ····· idle
   ├ 🟢 测试  写测试 ································ idle
   └ ⏳ 开发  写代码 ································ work
 💼 很长的会话名字-backend-service ────────────────────────
 └ 🪟 0:codex
   └ 🔔 codex ······································· wait
```

## 7. 设计决定记录

- 领导头衔 `owner`（👑），避免和组长 `lead`（⭐）混淆。用户已确认。
- 设置页标签用中文“同一团队/其他”。
- `codex` 颜色改偏蓝，和“已开启”的 `on` 色分开。用户已确认。
- 机器页一台一行，确认和出错时才展开。用户已确认。
- 图标：先改成纯文字（614a6ee），用户要求保留图标并使用 emoji，改为本版。只用 `Emoji_Presentation=Yes` 的 emoji，集中在 `ICONS`。
- 成员卡的“改名字”改成名字后面的 📝，让权限一行放得下三个带 emoji 的选项。
- ⏳ 同时表示 work、doing、queued、connecting，都是“进行中”；右侧或后面始终跟英文词区分。
- 实现时确认（24117ee）：等待回复和排队卡片的首行用消息自己的类型 emoji（❓/💬/📢/👤），不固定用 ❓；机器停用过程中显示 `⏳ stopping`；未知状态右侧显示 `?`；成员卡名字后的 📝 是可点的图标而不是按钮，NO_COLOR 下也不加 `[ ]`；右侧按钮后面不再加空格，按钮自带的空格就是边距，和状态词右边对齐；part 的 act 会收到行号；宽面板下团队的 📋 进度放在团队行上。
- 验收后决定（界面审美 #221）：
  - 权限三档（`choices`）放不下时，没选中的档只留 emoji，选中的档保留“emoji + 英文词”，三档任何宽度都能点。
  - 成员卡首行放不下时，先把类型按钮缩成 ` claude `（去掉 `>`），再去掉卡内头衔；名字第一个字和 📝 永远保留。
  - NO_COLOR 下卡片阴影行画成空行（不画 ▀）。
  - 团队下面的顺序：团队行 → 📋 进度 → 当前步骤 → 💤 全队待命 → 成员。
  - 同一页同一类按钮一起缩：设置页三个 `📝 Edit` 按最窄的那行统一决定。
  - 被截断的多行文字（申请卡目标只显示 2 行）在最后一行末尾加 `…`；会话名截断后保留 `… ──`。
  - `shortPath` 从末尾往前尽量多保留几级；目录页当前路径在 `/` 处折行。
  - 确认卡只截机器名，保留 `？`。
  - `wrapText`：开括号和开引号（（「『“‘《 ([{）跟下一个字走，不留在行尾。
  - 计划行先省时间，再省当前步骤行。
  - 可恢复团队收起行写 `👑 + N 人`。
- 测试后决定（f19ab16）：展开的可恢复团队卡片里，右侧的时间和 `new` 贴着框线，和草图一致，暂不改；收起行的 `🔁 Resume` 只负责展开卡片，和改版前一样，真正恢复要点卡片里的 `🔁 Resume`；成员卡名字很长时，先把类型按钮缩短，再截断名字，这是 4.7 规定的顺序；未知状态 ❔ 在本地造不出来，没有测试。

## 8. 合并 main（d747005）后新增的界面

main 新增了 repo 工作区隔离（`repoIsolation()`、`syncRows()`、申请页的镜像行和同步卡片）和只剩侧边栏时的面板名（`markAlone()`）。它们按本文的规则重画，不保留旧样式。

ICONS 新增：

| 键 | Emoji | Code point | 含义 |
|---|---|---|---|
| `repo` | 📦 | U+1F4E6 | repo 工作区 |
| `mirror` | 🪞 | U+1FA9E | 本地镜像 |
| `sync` | 📥 | U+1F4E5 | 同步中 |
| `center` | 🤖 | U+1F916 | AI中心本身（面板名） |

三项都已验证 `Emoji_Presentation` 为真、`widthOf` 为 2。

- **repo 工作区隔离行**（`repoIsolation`）：和 git 隔离行同一种写法：`📦 repo 工作区`，右侧开关 `🟢 on` / `⚪ off`（`button("on"|"off")`），点行或开关都会切换。下面是说明文字（dim，`wrapText`，`noteWidth`），缩进对齐到图标后面。读不出工作区时，写一行 bad 色的 `❌ 读不出 repo 工作区：原因`。已经在工作区里的团队，写一行 on 色的 `📦 repo 工作区 名字`。
- **镜像行**：`🪞 镜像`，后面是 `shortPath(镜像)`；没选时写 dim 色的 `none`；镜像不对时路径用 bad 色。右侧是次要按钮：没选时 `Pick`，选了以后是 `Clear`（替换原来的“不用镜像”）。点行仍然打开目录选择页。提示文字缩进对齐到图标后面，用 `wrapText`。缺镜像时底部的提示改成“镜像不对，点镜像行重选或点 Clear”。
- **同步卡片**（`syncRows`）：放在树的最上面、组队申请卡的前面。卡片首行是 `📦 「团队名」`，右侧是状态词：`syncing`、`opening`（wait 色）或 `failed`、`canceled`（bad 色）。同步中时第二行是 `📥 步骤 进度`，步骤用英文短词 `init` / `sync` / `branch` / `open`；打开成员时第二行是 `⏳ 正在打开成员`。失败时写 `❌ 原因`，取消时写 `已取消`；然后是 dim 色的 `📂 工作区路径`（`shortPath`）和日志路径（`shortPath`）。按钮在卡片最后一行右侧：同步中是 `Cancel`（次要），失败或取消后是 `Close`（次要）。点击后的提示写在按钮上面一行。失败和取消时用 bad 框，其余用 wait 框。所有文字用 `wrapText`，36、26、60 列下都要对齐。
- **面板名**（`markAlone`）：`${ICONS.center} AI中心`，只剩侧边栏时加上 ` · q hide`。前半部分要和 agent-msg.sh 里 open_sidebar 设的名字一致。
- `refresh`、`quit`、信号处理、`restoreWidth` 都不改样式，照 main 原样保留。

### 8.1 验收后决定（界面审美 #345）

- **排版宽度上限 80 列**：`draw()` 把传给各页面的宽度限制为 `min(面板宽 - 1, 79)`。内容靠左，右边空着，用 floor 底色填满。只剩侧边栏、它铺满整个窗口时也是这样。鼠标判断右侧按钮时用这个排版宽度，不再用 `process.stdout.columns`。
- **repo 工作区说明**只留一句：“独立 repo 工作区，分支 team/名字，同步完才打开成员。”下面单独一行 dim 色的 `manifest @ branch`，用 `cut` 截尾加 `…`，不折行。URL 不显示。团队名短的时候（例如“贪吃蛇”），36 列下整段（开关行、说明、manifest 行）不超过 4 行；团队名很长时可以多折一行。
- **同步失败原因**：去掉 `repo sync 失败：`、`error:` 这类重复前缀，最多 3 行，被截断时最后一行末尾加 `…`（用 `clip`）。完整内容看日志。
- **同步卡片路径**：`syncing`/`opening` 只显示 `📂 工作区`；`failed`/`canceled` 再加日志行。
- **已取消**写成 `🚫 已取消`，和 📥 ⏳ ❌ 同列对齐。
- **镜像选择页**标题是 `🪞 选 repo 镜像`，不再套用“某人的工作目录”。
- **镜像行**：路径能放下 20 列以上时才显示“镜像”两个字，否则只显示 `🪞 路径`。
- 已知但没修：从 62 列缩到 60 列时，镜像行出现过一次重绘残影，下次重绘就消失了。
