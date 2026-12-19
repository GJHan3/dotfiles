# agent-msg 架构审查（领导 #1479）

基线：main 92288d3（2026-12-19）。只是报告和方案，不改代码；做哪些由用户决定。
行号按 92288d3。“领导提供”的数字是 #1479 里给的，我没法从历史里复算的会注明。

## 0. 结论摘要（前 5 条建议，按先后）

1. **共用的状态文件写入模块 `state-io.mjs`**（小，风险低，先做）：一个 `writeAtomic(path, data)`（每进程独立的临时文件名 + rename）和一个 `withFileLock(path, fn)`（把 archive.mjs 现有的 mkdir 锁搬出来），所有“读-改-写”都走它。今天 20 处 `.tmp`+rename 里只有 3 处用了按 pid 区分的临时名，还有至少 4 个文件会被多个进程同时“读-改-写”而不加锁（§3）。这是昨晚那一类并发 bug 的根，比继续一处处补便宜。
2. **程序文件清单单一来源**（很小，先做）：删掉 agent-msg.sh 的 `PROGRAM_FILES` 和 common.mjs 的 `PROGRAM` 两份手写清单，改为由目录推出：发往远端的是 `*.mjs *.json agent-msg.sh`，守护进程监视的是 daemon.mjs 的 import 闭包（node 启动时算）。两份已分别改了 17 次和 9 次（§2）。
3. **侧边栏的页面路由和按页拆分**（中，风险中，分三步）：用一个 `page` 栈替代 9 个互斥的模块级开关（recipeFor、picking、browsing、configuring、mirrorsOpen、proposal、choosing、opened、planning），每页一个文件导出 `build(height,width)`；顺带把 `ICONS/button/frame/draw…` 这些共用组件从 sidebar.mjs 搬到 `sidebar-ui.mjs`，消掉 3 个循环依赖（§1、§6）。
4. **统一的行/点击模型**（小到中，跟 3 一起）：e173370（界面重设计分支，尚未进 main）已把左右两侧按同一规则命中，方向对；再进一步把 `act/rightAct/part[2]` 三种写法收成“每个可点的 part 自带 act，行的 act 只是兜底”，并给它一个纯函数单测（不用起 tmux）（§1.3）。
5. **测试：先补漏，再谈提速**：browse.sh、retro.sh、skills.sh（本机合计 174 秒）没有被 CI 也没有被别的测试调用，等于没人跑；把它们放进 CI，同时去掉 team 组里跑了两次的 background.sh，整次 CI 时长（由 macOS repo 组的约 12 分钟决定）基本不变（§5）。agent-msg.sh 的读屏/投递**暂不整体搬到 node**，只把纯文本处理（box_text 这类）逐个搬，见 §4。

不值得改的见 §7。

## 1. sidebar.mjs 是热点

### 1.1 证据
- 规模：1739 行；顶层函数 106 个；模块级 `let` 54 个，另有 5 个模块级 `Map/Set`（共 59，与领导的数一致）。最长函数：`build()` 1235–1481 行，246 行（Agent 树主页）；其次 buildTeam 66、buildBrowser 53、buildSettings 49、memberCard 41。
- 改动频率：12-18 12:00 以来 29 次提交，同期 team.mjs 26、agent-msg.sh 21、daemon.mjs 10。冲突：第十一、十二轮每轮都在里面解冲突、最多 6 处（领导提供；本机 git 2.34 没有 `merge-tree --write-tree`，在临时克隆里重放合并的试验被权限拦下，没复算）。
- 页面选择是一条三元表达式链（sidebar.mjs:1507）：`recipeFor ? … : picking ? … : browsing ? … : configuring ? (mirrorsOpen ? … : …) : proposal ? … : (choosing ? … : opened !== undefined ? … : planning ? … : build)`。哪个页面在前由这些全局变量的组合决定，返回按钮各自清自己的变量（例如 buildSettings 的 Back 要同时清 `configuring` 和 `settingStatus`）。
- 已有拆分的方向是对的：repo-view.mjs、retro-view.mjs、sidebar-models.mjs 是按页拆出去的；但它们从 sidebar.mjs 反向 import `ICONS, button, draw, giving…`，于是形成循环（§6）。

### 1.2 影响
- 两个团队同时加页面/设置小节，几乎必然在 build()、buildSettings 的 `list` 数组、或那条三元链上冲突。
- 状态散在 59 个变量里，“从 A 页进 B 页再返回”的行为只能靠读代码推，容易漏清（例如滚动位置 `scrolled` 被多页共用，pickExpert 里手动存/还 `picking.back`）。

### 1.3 点击模型
- 现在一行是 `{ parts: [[style, text, act?]], right: [...], act, rightAct, pane }`，三种可点的写法：part 自带函数、`rightAct`（整块右侧）、行的 `act`。92288d3 上 right 区只认 `rightAct`，右侧的 part 自带的 act 不生效，这就是 Model 按钮点不开的原因；e173370 用 `hitPart` 让左右同一规则，已修（在 team/界面重设计，未进 main）。
- 建议：约定“可点的东西就是 part 的第 3 项”，`rightAct`/`act` 只作整行兜底；`confirm` 标记跟着函数走（现在已是）。命中逻辑（hitPart + 兜底顺序）抽成纯函数，加一个 node 单测：给行和列号，断言调到谁。这类 bug 以后不用起 tmux 就能测。

### 1.4 修法（分三步，每步可单独合）
1. `sidebar-ui.mjs`：搬出 ICONS、色表、button/frame/giving/cut/named/heading/back/noteWidth/wrap 等纯组件，以及 hitPart。sidebar.mjs 和三个 *-view 都从它 import。只搬不改，diff 大但机械。工作量约半天；风险低（syntax + sidebar.sh + team.sh 覆盖）。
2. 页面栈：`const pages = []`，`open(page)`/`back()`；page = `{ build(h,w), scroll, onKey? }`，各自带自己的状态（picking、browsing 这些变成页面对象的字段）。三元链变成 `pages.at(-1)?.build ?? buildTree`。工作量 1 天；风险中：点击坐标和滚动最容易回归，要跑 sidebar.sh、team.sh、repo-screens.sh、evolve.sh、models.sh。
3. 按页拆文件：team-page.mjs（申请页 + 成员卡 + 专家/目录选择）、settings-page.mjs（设置页各小节，每小节一个导出函数，已有 repoRows/modelsSection 就是这样）、tree-page.mjs（build() 本体，再拆成团队、成员、可恢复团队、机器几个 rows 函数）。每页 ≤400 行。工作量 1–1.5 天；风险中。
- 先后：1 → 2 → 3。必须在**没有别的团队在改 sidebar.mjs 时**一次做完一步并立即合 main，否则自己就成了冲突源。

## 2. 两份程序文件清单

- 证据：agent-msg.sh:584 `PROGRAM_FILES`（30 项，发往远端机器 + 算版本 cksum）；common.mjs:48 `PROGRAM`（17 项，daemon 监视自己的文件，变了就重启）。`git log -G` 统计：前者被改 17 次，后者 9 次；领导记录冲突 3 次。92288d3 上 `PROGRAM_FILES` 与目录里的 `*.mjs *.json agent-msg.sh` 正好一致（这次没漏）。
- 两者用途不同，不能简单合成一份：
  - 远端安装要的是“全部程序文件”：直接由目录推出，`git ls-files` 不可靠（远端是拷贝），用 `ls *.mjs *.json agent-msg.sh` 即可（测试、文档不在这一层目录）。
  - daemon 要的是“我加载过的文件”：在 daemon 启动时从 daemon.mjs 递归解析 `from "./x.mjs"`（20 行代码，和本审查画依赖图用的同一个正则），加上 models.json。新增模块不再需要记得登记。
- 影响：新增一个模块要改两处；漏改 `PROGRAM_FILES` 时远端机器少文件、启动就崩；漏改 `PROGRAM` 时 daemon 不会在更新后重启，用的是旧代码。
- 工作量：1–2 小时；风险低。测试：test.sh（远端安装段）、background.sh、syntax.sh。

## 3. 共享状态文件：读写者与并发

### 3.1 清单（状态目录 `~/.local/state/agent-msg/`，设置在 `~/.config/agent-msg/team.json`）

进程：**D** = 守护进程（单例）；**S** = 侧边栏（每个窗口一个，可同时多个）；**T** = team.mjs（每条 `agent-msg team …` 命令一个进程，可并发）；**C** = 其他 CLI 进程（retro/rules/skills/prompts 命令）；**sh** = agent-msg.sh。

| 文件 | 写者 | 读者 | 写法 | 并发风险 |
|---|---|---|---|---|
| queue.json | D（store.mjs:19） | D、S、T | 固定 `.tmp`+rename | 低：只有 D 写 |
| history.jsonl / events.jsonl | D（append；超 1 MiB 截半，store.mjs:28） | D、S、retro、skills | append + 截半时 `.tmp` | 低：只有 D 写 |
| teams.json | T、D（每分钟 save-teams） | S、ops、T | withArchiveLock（mkdir 锁，c7a7925 才加） | 已修 |
| plans.json | T（archive.mjs:66 writePlans；pause 在 archive 锁内 team.mjs:815，update_team_plan 的 plan() team.mjs:859 不在） | S、retro | 固定 `.tmp`+rename | 中：两个组长同时 update_team_plan 是两个 T 进程，读-改-写会丢一份，固定临时名还会 ENOENT |
| team.json（设置） | S（sidebar.mjs:557）、repo-settings.mjs:36、sidebar-models.mjs | 全部 | 固定 `.tmp`+rename，**无锁** | 中：两个侧边栏同时存设置，或侧边栏和 repo 设置同时存，丢更新或 rename ENOENT |
| rules.json / skills.json | D（提案）、C（accept/reject） | T（简报）、retro | 固定 `.tmp`+rename，**无锁** | 中：用户批准和组长提案碰在同一秒会丢一条 |
| ops.json | D | skills | 固定 `.tmp` | 低：只有 D 写 |
| prompts.json / reviewing.json | D | D、S | 固定 `.tmp` | 低 |
| prompt-answers.jsonl / model-launches.jsonl | C/D、T（append） | D、S | append | 低：单行 append 原子 |
| integration.json | T | T | pid 临时名（integration.mjs:59），无锁 | 低–中：后写者赢 |
| sync/&lt;id&gt;.json | T、同步 worker | S | pid 临时名（repo.mjs:491，19e95be/b56c45d 修过） | 已修 |
| experts/&lt;id&gt;/（Claude 插件目录） | T | Claude | pid 临时目录再 rename（0353db1 修过） | 已修 |
| codex/&lt;id&gt;/&lt;profile&gt;.config.toml | T（experts.mjs:210） | Codex | **固定 `.tmp`** | 中：两个团队同时开同一个 Codex 专家，与已修的 Claude 那一半是同一类问题，还没修 |
| model-cli.json / models-codex.json | T、S（缓存） | T、S | 固定 `.tmp` | 低：只是缓存，坏了重建；但 ENOENT 会抛异常 |
| window-size.json | D（size.mjs） | D | — | 低 |
| sidebar.json（标签页） | S | S | 固定 `.tmp`+rename（sidebar.mjs:1164 起） | 低–中：多个侧边栏共用 |
| model-once.json | T | T | — | 低 |
| sidebar-&lt;window&gt;.lock、self-check.lock | sh | sh | mkdir 锁 | 已有 |

### 3.2 结论与修法
- 模式：20 处 `.tmp`+rename，只有 3 处用 pid 区分临时名；只有 teams.json 有锁。昨晚修的 4 个并发 bug（teams.json 无锁 c7a7925、同步任务 `.tmp` 19e95be、专家目录 0353db1、restore 并行重建 a09ae7c）里前三个都是这个模式的实例；表里还有 plans.json、team.json、rules/skills.json、Codex 专家 profile 四处同类。
- 修法：新 `state-io.mjs`（放 common.mjs 旁边，不进 common 免得它再长）：
  ```js
  export function writeAtomic(path, text, mode)   // `${path}.${process.pid}.${n}.tmp` → rename
  export async function withFileLock(path, fn)    // 搬 archive.mjs:33 的 mkdir 锁：超时、过期锁清理
  export async function updateJson(path, fallback, change)  // withFileLock + readJson + writeAtomic
  ```
  第一步全部 20 处改用 writeAtomic（机械替换）；第二步表里“多进程读-改-写”的 5 个文件改用 updateJson。只有 D 写的文件不加锁，避免无谓的开销。
- 工作量：第一步 2 小时，第二步半天；风险低–中（锁的超时要合理：archive 锁的现有参数直接沿用）。测试：experts-race.sh 加一个 Codex 专家的并发用例；restore.sh、team.sh、evolve.sh、retro.sh、skills.sh。

## 4. agent-msg.sh（1373 行 bash）：读屏、投递要不要搬到 node

- 证据：73 个函数；最长 watch_daemon 203 行、send 63、install_there 52、screen_reviewing 41、deliver 37。读屏在 read_screen/screen_ready/screen_working/screen_reviewing/judge_screen/screen_browsing/screen_background/screen_asks（189–440 行）。box_text 曾是平方级慢（repo隔离 e56002b/62fbefa 修）。同一份屏幕规则在两种语言里各写一次：prompts.mjs:41 注释“as screen_asks in agent-msg.sh”。
- 判断：**不整体搬**。
  - 理由 1：投递是最核心、测试最贵的路径（delivery.sh、real-agents.sh 要真实 agent），整体重写的回归风险远大于收益；bash 版本已被大量真实场景磨过。
  - 理由 2：daemon 每条消息起一个 agent-msg.sh 进程，搬到 node 后要么每次起 node（更慢），要么进 daemon（daemon 又要长 500 行，且 tmux 调用失败的隔离变差）。
  - 理由 3：bash 难测的是**纯文本处理**的性能和边界，不是 tmux 调用本身。
- 修法：只把纯文本函数搬到一个 node 小工具 `screen.mjs`（读 stdin 的屏幕文本，输出判断结果），bash 侧用一次 `node screen.mjs judge` 替换 judge_screen/screen_* 的 grep/sed 链；prompts.mjs 直接 import 同一模块，消掉双份规则。先搬 screen_asks（已有 node 版本 findPrompt），再 screen_reviewing、judge_screen。
  - 前提：每次读屏多起一个 node（约 40 ms）。需要测试成员量 judge 的现有耗时对比后再定；如果多数路径 bash 版本更快，就只合并规则来源（node 生成 bash 用的正则），不换执行方式。
- 工作量：screen_asks 半天；全部读屏 2 天。风险中高。优先级在 1–3 之后。

## 5. 测试套件


### 5.1 覆盖与重复
- tests/ 下 32 个 .sh。CI 的 agent-msg 三组跑 19 个；test.sh 内部再调用 delivery、sidebar、roles、models、prompts、waiting；restore.sh 调用 layout、plans。real-agents.sh 要真实 agent，故意不进 CI。
- **没人跑的**：browse.sh、retro.sh、skills.sh 既不在 CI 矩阵，也不被别的测试调用。它们只在团队分支上“相关测试”时跑过，回归不会被 CI 发现。修法：retro.sh、skills.sh 放进 team 组，browse.sh 放进 main 组（先看 §5.2 时长再定分组）。工作量 10 分钟，风险无。
- 层次：除 markdown.mjs、evolve-test.mjs、retro-test.mjs、skills-test.mjs 和 models.sh 的 node 段外，几乎全是“起 tmux + daemon + 侧边栏，点屏幕”的端到端测试。纯逻辑（权限优先级、清单、点击命中、屏幕判断、状态文件合并）都能写成秒级的 node 单测；新逻辑优先这样测，端到端只留主路径。这比优化现有脚本更能降耗时和偶发失败。

### 5.2 耗时（测试成员测量，#1525）
- 本机 Linux（20 核），92288d3 干净副本，每个脚本串行各跑一次：全部 exit 0，合计 1729 秒；去掉被调用的子测试重复后 1455 秒（24.2 分钟）。
- 最慢 5 个：test.sh 367 秒（其中自身约 158 秒，其余是它调用的 6 个子测试）、team.sh 194、repo-screens.sh 187、evolve.sh 99、restore.sh 88（自身约 23 秒，其余是 layout、plans、background）。
- syntax.sh 13.1 秒，其中 ShellCheck 12 秒。
- 按 CI 分组把本机耗时相加：main 7.0、team 7.1、repo 7.5 分钟，分组已经均衡。
- **重复**：background.sh 在 CI team 组里跑两次（矩阵里直接一次，restore.sh 里又一次）。修法：从矩阵里去掉 background.sh，或让 restore.sh 不再调用它（二选一，前者只改 ci.yml）。省约 1 分钟/组。
- CI 最近 3 次成功（50421789773、50416505099、50411766750）各组平均：macOS repo 12.3、team 10.5、main 10.0 分钟；Ubuntu repo 8.1、team 8.0、main 7.6；Checks macOS 1.5、Ubuntu 0.9；Real install 1.7。整次 CI 由 macOS repo 组决定，不排队时 11.7–13.4 分钟（50416505099 因 macOS 排队晚开 11 分钟，首尾 23.1 分钟）。最近 10 次：5 成功、1 取消、4 失败。
- 把 browse/retro/skills（本机合计 174 秒）加进 CI：retro.sh、skills.sh 进 team 组，browse.sh 进 main 组，同时去掉 team 组重复的 background.sh，两组各涨约 1–2 分钟，仍低于 macOS repo 组，整次 CI 时长基本不变。
- fixture：team-fixture.bash 被 9 个脚本用，repo-fixture.bash 被 9 个用，另 13 个脚本自带准备代码（team.sh、test.sh、sidebar.sh 和 fixture 写法相似但各写一份）。28 个脚本各起自己的 tmux 服务器和 daemon。
  - 判断：**不建议共用 tmux/daemon** 来提速。各起一份正是“多个套件可同时跑、互不干扰”的前提，偶发失败已经够多，共用会引入跨测试的状态污染。
  - 值得做的是把 team.sh、test.sh、sidebar.sh 的准备代码改为用 team-fixture.bash（只改 tests/，测试成员做），减少三份几乎相同的启动代码以后各自漂移。半天，风险低。
- 真正的提速来自 §5.1 说的“纯逻辑写 node 单测、端到端只留主路径”，不来自调度。现有 24 分钟不建议为了提速去删用例。

## 6. 模块依赖图

28 个 .mjs（按 `from "./x.mjs"` 解析）。叶子：common、markdown、mcp、roles、waiting。入口：daemon、team、sidebar、mcp，及 retro/rules/skills/prompts 的 CLI。

```
daemon  → common ops prompts remote retro reviewing rules size skills ssh store waiting
team    → archive claude-trust common experts integration models repo repo-settings roles rules size skills
sidebar → common markdown repo repo-view retro-view reviewing sidebar-models size
integration → archive common experts repo      claude-trust → common repo
skills → common ops retro rules                rules → common retro roles
retro → common ops     prompts → common experts     models → common roles
remote → common ssh    reviewing → common store     其余 → common
```

**4 个循环**：
1. repo.mjs ↔ repo-settings.mjs（repo 要 readRepoSettings，repo-settings 要 REPO_WORKSPACES_ENV、workspaceRoot）。修法：把这两个常量/函数挪进 repo-settings.mjs（或一个 repo-paths.mjs），单向依赖。半小时。
2–4. sidebar.mjs ↔ repo-view.mjs / retro-view.mjs / sidebar-models.mjs：三个页面从 sidebar.mjs 反向 import 组件（sidebar.mjs:1739 的 export 列表）。ESM 下能跑是因为只在函数里用，但加载顺序一变就是 TDZ 错误，且任何组件改动都让四个文件一起变。由 §1.4 第 1 步的 sidebar-ui.mjs 消掉。

其他：小工具在多个模块里各写一遍——`const run = ` 8 个文件、`const tmux = ` 7 个、`const script = `（agent-msg.sh 路径）common 之外还有 mcp/sidebar/team 3 处、team.json 的路径 prompts.mjs:25 又算了一遍（common.mjs:39 已导出）。可以顺手收进 common（`run`/`tmux` 的超时参数不同，收的时候保留参数）。不急。

## 7. 写得好的地方，不要为改而改

- daemon 已经按职责拆成 12 个模块（5d4a128），每个模块一份明确的状态文件，只有 D 写的文件（queue/history/events/ops/prompts/reviewing）是单写者，**不需要加锁**，§3 也不建议加。
- 安全边界写成代码：rules.mjs 的护栏词、team.mjs:310 “领导不能设权限和模型”、侧边栏是唯一能设权限的地方。重构时保持原样。
- archive.mjs 的 mkdir 锁、repo.mjs 的 pid 临时文件、experts 的“旁边建好再 rename”都是对的做法，§3 只是把它们变成共用的。
- 远端协议有版本号（daemon.mjs:27 PROTOCOL）和自检（self-check），升级时两端能互相识别。
- 测试用私有 tmux、临时 AGENT_MSG_STATE_DIR/XDG_CONFIG_HOME，从不碰真实环境；断言都用条件等待。不要为提速去掉这些隔离。
- team.mjs（923 行）虽大，但函数边界清楚（open/launch/restore/pause/briefing 各一段），冲突远少于 sidebar；**暂不拆**。
- agent-msg.sh 的 tmux 交互部分（send/deliver/open_sidebar）不搬，理由见 §4。

## 8. 建议的顺序与工作量

| 顺序 | 项 | 工作量 | 风险 | 相关测试 |
|---|---|---|---|---|
| 1 | §5 把 browse/retro/skills 放进 CI，去掉重复的 background.sh | 10 分钟 | 无 | CI |
| 2 | §2 清单单一来源 | 1–2 小时 | 低 | test.sh、background.sh、syntax |
| 3 | §3 state-io.mjs：writeAtomic 全替换 | 2 小时 | 低 | team、restore、evolve、retro、skills、experts-race |
| 4 | §3 多进程文件改 updateJson（含 Codex 专家 profile） | 半天 | 低–中 | 同上 + 新并发用例 |
| 5 | §6 repo ↔ repo-settings 去环 | 半小时 | 低 | repo*.sh |
| 6 | §1.4-1 sidebar-ui.mjs + 点击命中单测 | 半天 | 低 | sidebar、team、repo-screens、evolve、models |
| 7 | §1.4-2 页面栈 | 1 天 | 中 | 同上 |
| 8 | §1.4-3 按页拆文件 | 1–1.5 天 | 中 | 同上 |
| 9 | §4 读屏纯文本搬 node（先量） | 0.5–2 天 | 中高 | delivery、browse、reviewing、real-agents |

6–8 要求那几天没有别的团队改 sidebar.mjs，每步做完立刻合 main。
