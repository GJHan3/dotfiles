# AI中心侧边栏界面设计

只由架构修改。实现与本文不符时，以本文为准；需要改设计，先找架构。

基线：`main` 上另一团队的三项改动（状态词英文化 idle/work/wait 等、设置按钮挪到 Agent 标题行、最近消息默认折叠 ▸/▾ 和 `✗ N`）。本设计在它们之上，不重复做。

## 1. 目标和不做的事

目标
- 按钮、开关一眼能看出能点、点了会怎样、现在开还是关；去掉颜色也能分辨。
- 图标改用英文短词、字母或单宽符号，少用 emoji 和汉字；宽度按显示列计算，不再错位。
- 各页面统一标题、缩进、间距；36 列好看，宽面板（≥50 列）不散，窄时按固定顺序省略。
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

`line()`：色值为空串时不输出 `;` 和空的 SGR（`\x1b[m` 也可以，但不能出现 `\x1b[;m`）。plain 时 `floor` 为空，`draw()` 里拼出的底色同理。

`wrap()` 保留不变（全文页、目录路径仍可以用它逐字折行）。界面里的说明文字、职责、目标、专家说明一律用 `wrapText`。

## 4. sidebar.mjs 内部约定

### 4.1 按钮

新增一个函数，所有按钮都经过它生成，不再在各处手写 `["onButton", " 打开 "]`：

```js
// kind: "primary" | "secondary" | "danger" | "warn" | "on" | "off"
// 返回 part：[style, text] 或 [style, text, act]（act 用于一行里有多个按钮，见 choices）。
const button = (kind, label, act) => …
```

- 文字：彩色模式 ` ${label} `，plain 模式 `[${label}]`，两者宽度相同，点击区域不变。
- `danger` 的 label 由调用方写成 `! Delete`、`! Pause`、`! Delete?`。
- `on`/`off` 是开关：label 为 `● on` / `○ off`。
- 样式：primary=`onButton`，secondary=`offButton`，danger=`dangerButton`（新增：加粗 27,29,43 字，底 255,117,127），warn=`warnButton`，on=`onButton`，off=`offButton`。
- 主按钮在右、次要按钮在左，保持现状。

### 4.2 色表（sidebar.mjs 顶部）

- 新增 `dangerButton`，`dangerCard: 48;2;60;34;44`（暂停/删除确认框底色）。
- `here` 改为 `48;2;30;54;72`；当前窗口行第 1 列画 `▌`（`on` 色）。
- `codex` 改为 `38;2;100;200;230`，和 `on` 区分开。
- 头衔（lead/arch/owner）用 `dim`，不再用 `wait`。`wait` 只表示“等你处理”。
- 之后 `if (plain) plainColors();`。

### 4.3 标题和返回

- `heading()`：`◆ ` 去掉，第 1 列画 `▌`（`title` 色），标题文字从第 2 列开始。
- `back`：` < Back `，次要按钮样式。
- 滚动提示：`滚轮查看更多 ↓` → `v more`，`↑` → `^ top`；`↑ N 条更新的` → `^ N new`。

### 4.4 图标对照表

| 旧 | 新 | 含义 |
|---|---|---|
| 🚀 当前会话 | 无图标，会话名加粗，`─` 填到右边，最右 `current` | 会话分组 |
| 📁 其他会话 | 无图标，`─` 填到右边 | 会话分组 |
| 🪟 窗口 | 无图标，只写 `0:claude` | tmux 窗口 |
| 👥 团队窗口 / 可恢复团队 | `#` | 团队 |
| ★ | `lead`（dim） | 组长 |
| 🏛 | `arch`（dim） | 架构 |
| ♛ Leader | `owner`（dim） | 打开团队的领导（避免和 lead 混） |
| 📋 | `plan`（dim） | 团队计划 |
| ⚠ blocked | `!`（bad）`blocked` | 计划卡住 |
| 💤 全队待命 | `!`（wait）+ 原中文 | 等你派任务 |
| ○ wait | `!`（加粗 wait） | 等你处理 |
| ● idle / ◐ work | 不变 | 空闲 / 工作中 |
| · 未知状态 | `?` | 不认识的状态 |
| 🌿 | `git` | git 独立工作区 |
| 📂 | `dir` | 工作目录 |
| 📁 子目录（目录页） | `名字/` | 子目录 |
| ↑ 上一级 | `../` | 上一级目录 |
| ✎ 职责 | `role` | 职责 |
| ✎ 写职责，例如听谁安排 | `+ role`（link） | 添加职责 |
| ✎ 输入路径 | `Type path`（次要） | 手动输入路径 |
| 🎓 | `exp`；专家列表项不加图标 | 专家 |
| ✋ 询问 / 🤖 自动 / 🔓 完全 | `ask` / `auto` / `full` | 权限档位 |
| 💻 机器 / `\uf233` | `@名字` | 其他机器 |
| ⚙ 设置 | `Settings`（次要） | 设置页 |
| ＋ 选择机器 | `+ Machine`（次要） | 机器页 |
| ＋ 加一个成员 / ＋ 加专门的组长 | `+ Member` / `+ Lead` | 加成员 |
| ✕ 删除成员 | `x`（bad，卡片顶边） | 删除成员 |
| ⇄ 换类型 | `codex >`（次要） | 换下一种类型 |
| ← 返回 | `< Back` | 返回 |
| ↗ 窗口 n 面板 m | `-> n.m`（link） | 跳到 SSH 所在面板 |
| ◆ 区块标题 | `▌` | 区块 |
| ▓░ ✓ ✗ … | 不变 | 进度 / 消息状态 |

按钮文字：查看并决定→`Review`；拒绝→`Refuse`；打开 N 个→`Open N`（宽度不够时 `Open`）；打开（不可用）→`Open`（次要）；取消→`Cancel`；暂停→`Pause`（树里，次要）/`! Pause`（确认框，危险）；删除/确认删除？→`! Delete`/`! Delete?`；恢复→`Resume`；改→`Edit`；清零→`Reset`；改名字/改团队名→`Rename`；选专家/更换→`Pick`/`Change`；选这里→`Use this`；领导的目录/主目录→`Leader dir`/`Home`；已启用/未启用→`● on`/`○ off`；确认？→（展开确认框）；确定连接→`Connect`；正在连接→`connecting…`（dim，不是按钮）；复制全文→`Copy`；已复制→`Copied ✓`；复制失败→`Copy failed`；重新开始→`new`；暂停于→`paused`；没有（等待回复）→`none`；没有 agent→`no agents`；不用专家→`none`。

保留中文：区块标题、说明文字、出错原因、标签“团队/领导/默认/目录”、设置页条目。设置页的 `Team`/`Other` 改为“同一团队”“其他”，删掉解释它们的那半句。

### 4.5 版式

- 区块内容从第 2 列开始；`▌` 标题在第 1 列；按钮和状态词右侧留 1 格。
- 区块之间空 1 行，标题和内容之间不空行；卡片之间只靠阴影 `▀`。
- 线框只用于要做决定的地方：组队申请卡、成员卡、确认框（暂停、机器连接）、展开的可恢复团队。
- 标签列：`role`/`dir`/`exp`/`git` 和“团队/领导/默认/目录”统一占 5 列（标签 + 空白），正文和折行对齐到这一列。
- 路径只占一行：先把家目录换成 `~`，放不下时从中间省略成 `~/…/倒数第二级/最后一级`，仍放不下再截断左边。新增 `shortPath(dir, width)`。目录页的当前路径仍逐字折行。

窄于 36 列（`width < 35`）按此顺序省略，直到放下：①右侧时间 ②职责只留 1 行加 `…` ③`current`/`here` 文字 ④头衔缩成 `*` ⑤机器后缀 `· host` ⑥计划的当前步骤行。名字、状态词、按钮（至少一个英文词）任何宽度都保留。

宽于等于 50 列：树里窗口行和 agent 行用 dim 色 `·` 填空白（`fill: "·", fillStyle: "dim"`）；职责接在名字后面同一行，超长截断；说明文字折行宽度最多 56 列。

### 4.6 各区块

- **Agent 树**（`build` 内 `tree`）：会话行见对照表；当前窗口行 `here` 底 + `▌`；团队窗口行 `# 名字`，右侧 `Pause` 次要按钮（rightAct 不变），`here` 文字放到按钮左边；agent 行状态符号 `●/◐/!/?`，`wait` 行 `alert` 底，`!` 和 `wait` 加粗；头衔 dim。
- **计划行**（`planRows`）：`plan ▓▓░░░ 1/3`，右侧 `blocked`(bad，前加 `!`) / `stale`(wait) / 时间；`PLAN_MARKS.blocked` → `!`。
- **组队申请卡**（`build`）：首行 `! 组队申请 名字`，右侧 `N 人`；按钮 `Review`（主）。
- **组队页**（`buildTeam`）：见第 6 节草图；默认档位用 `choices`；`isolation` 改成 `git` 标签 + 开关 `● on`/`○ off`。
- **成员卡**（`memberCard`）：7 行，见草图。首行 `[x]`/`[ ]`（未选时名字 dim）、头衔、右侧 `type >`；`role`、`dir`（`shortPath`）、`exp`（右侧 `Pick`/`Change`）；权限行左边 `choices`，右边 `Rename`；最后一行是选中档位的说明；不再有空行。架构卡第二行 dim “团队自带，不能删除”，没有 exp 行和 `x`。
- **权限选择**（`choices`）：每段用 `button`，选中为 primary（full 为 warn），其余 secondary；plain 时选中写 `[auto]`，其余 ` ask `。`LEVELS` 去掉 emoji 和中文名，名字就是 ask/auto/full，说明文字保留中文。
- **设置页**（`buildSettings`）：见草图；`Edit`、`Reset` 次要按钮。
- **机器页**（`machineCard`/`buildMachines`）：一台一行：`@名字` + 右侧开关；只有待确认或出错的那台展开：确认用 `card` 底线框（`连接 @x？`、说明、`Cancel` / `Connect`），出错在下一行缩进写原因，开关为 `✗ off`（bad）。点行的行为不变。
- **专家列表**（`buildExperts`）：去掉 🎓；选中项整行 `onCard` 底、第 1 列 `▌`、右侧 `✓`；说明用 `wrapText`。
- **目录页**（`buildBrowser`）：`Leader dir`、`Home`、`../`、`名字/`、底部 `Type path` / `Use this`。
- **可恢复的团队**（`closedTeamRows`）：收起时 `# 名字  owner + N`，右侧 `Resume`；展开见草图。
- **暂停确认**（`pauseRows`）：`dangerCard` 底或 wait 框，按钮 `Cancel` / `! Pause`。
- **全文页**（`buildMessage`）：`< Back`、`Copy`、`Copied ✓`/`Copy failed`。
- **其他机器区块**：机器行 `@名字`，右侧 `on`/`off`/`…`/`no agents`。

### 4.7 NO_COLOR

plain 时：所有颜色去掉，只留加粗/下划线/反显；按钮靠 `[ ]`，主按钮加粗，危险按钮有 `!`，开关有 `●/○ on/off`，复选 `[x]/[ ]`，状态有符号加英文词，当前窗口有 `▌` 和 `here`，线框和阴影保留。没有任何地方只靠颜色表达状态。

## 5. 完成标准

1. `./bootstrap/tests/syntax.sh`、`agents/mcp/agent-msg/tests/test.sh`、`team.sh`、`restore.sh` 全部通过；`git diff --check` 无输出。
2. sidebar.mjs、markdown.mjs 里不再出现第 4.4 节左列的 emoji 和中文按钮文字（区块标题、说明文字除外）。
3. 测试新增并通过：
   - 36 列下 Agent 树、成员卡、组队页、设置页、机器页的右框线和右侧状态列对齐（每行显示宽度等于面板宽度）。
   - 60 列下树行用 `·` 填充，职责在同一行。
   - `NO_COLOR=1` 下屏幕没有 `38;2`/`48;2`，按钮显示为 `[Open 3]`、`[● on]` 等，点击它们行为不变。
   - wait 状态显示 `!`，未知状态 `?`；暂停确认按钮是 `! Pause`，删除第二次点击前为 `! Delete?`。
   - 成员卡 7 行；长路径只占一行并含 `…`；`wrapText` 行首没有中文标点、英文词不被拆开。
   - 原有点击用例（打开/拒绝/恢复/暂停/选择机器/设置/复制）换成新文字后仍通过。
4. 架构对照本文逐节检查，界面审美在 36 列和 60 列各看一遍实际界面无异议。

## 6. 草图（36 列）

### Agent 树
```
╭─────────────────────────────────╮
│ ! 组队申请 界面重设计…      3 人│
│ 重新设计侧边栏界面，按钮卡片    │
│ 状态都更好看，图标尽量用英文    │
│                         Review  │
╰─────────────────────────────────╯
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀

▌Agent 6                  Settings
 工作 ───────────────────── current
▌├ 0:claude                   here
 │ └ ● claude owner           idle
 │     + role
 └ # 2:贪吃蛇                Pause
   plan ▓▓░░░ 1/3           1m ago
     ◐ 写蛇的移动和碰撞检测逻辑
   ├ ● 架构 lead arch         idle
   │   设计整体结构，划分模块和接口
   └ ◐ 开发                   work
 backend-service ──────────────────
 └ 0:codex
   └ ! codex                  wait

▌可恢复的团队 1
 # 贪吃蛇  owner + 3        Resume

▌其他机器                + Machine
 @devbox                        on

▌等待回复                     none

▌最近消息 5                 ✗ 1  ▸
```

### 成员卡
```
╭────────────────────────────── x ╮
│ [x] 开发               codex >  │
│ role 按设计实现，只改           │
│      sidebar.mjs                │
│ dir  ~/…/scratchpad/ui/项目     │
│ exp  none                 Pick  │
│  ask [auto] full        Rename  │
│ 多数直接做，有风险时才问        │
╰─────────────────────────────────╯
```

### 组队页
```
 < Back

▌组队申请                 3 / 3 人
  团队 界面重设计…           Rename
  领导 claude
  默认             ask [auto] full
  目录 ~/…/scratchpad/ui/项目
  git  独立工作区 team/界…   ○ off
  重新设计侧边栏界面，按钮卡片状态
  都更好看，图标尽量用英文

  （成员卡 ×3）
 + Member   + Lead

  点名字选择或取消，点 x 删除。每个
  成员都会消耗额度
 Refuse                     Open 3
```

### 设置页
```
 < Back

▌设置

  消息上限
  两个 agent 之间，一段时间内最多
  互发几条消息。0 表示不限制
  计数时长           30 分钟  Edit
  同一团队            不限制  Edit
  其他                 30 条  Edit

  正在计数 0 对              Reset
  已保存，下一条消息起生效

  组队默认权限
  ask [auto] full
  多数直接做，有风险时才问
```

### 选择机器
```
 < Back

▌选择要互联的机器            1 / 3
  来自 ~/.ssh/config，点一行切换

 @devbox                      ● on
 @gpu-server-with-a-very-…   ○ off
╭─────────────────────────────────╮
│ 连接 @lab？                     │
│ 需要时会在那里安装 agent-msg    │
│  Cancel                Connect  │
╰─────────────────────────────────╯
 @build                connecting…
 @old-box                    ✗ off
    SSH 密钥登录失败
```

### 可恢复团队（展开）和暂停确认
```
╭─────────────────────────────────╮
│ 贪吃蛇       paused 12-18 07:07 │
│ 架构 lead arch              new │
│ 测试                        new │
│ 接着原来的对话打开，每人消耗    │
│ 一点额度。没做完的任务要重新派  │
│  ! Delete               Resume  │
╰─────────────────────────────────╯
╭─────────────────────────────────╮
│ 暂停「贪吃蛇」？                │
│ 1 人还没空闲，会被打断。关闭 3  │
│ 个成员，对话保留，以后在“可恢   │
│ 复的团队”里恢复                 │
│  Cancel                ! Pause  │
╰─────────────────────────────────╯
```

### 宽面板 60 列
```
▌Agent 6                                          Settings
 工作 ───────────────────────────────────────────── current
▌├ 0:claude ········································· here
 │ └ ● claude owner ································· idle
 └ # 2:贪吃蛇  plan ▓▓░░░ 1/3  1m ago                Pause
     ◐ 写蛇的移动和碰撞检测逻辑
   ├ ● 架构 lead arch  设计整体结构，划分模块… ······ idle
   └ ◐ 开发  写代码 ································· work
```

## 7. 设计决定记录

- 领导头衔用 `owner` 而不是 `leader`，避免和组长 `lead` 只差两个字母。
- 设置页标签用中文“同一团队/其他”，和周围中文标签一致。
- `codex` 颜色改偏蓝，和“已开启”的 `on` 色分开。
- 机器页改成一台一行，确认和出错时才展开成卡片。
