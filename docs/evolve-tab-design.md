# 设计：AI中心 英文化 + 第 4 个标签“🌱 Evolve”

- 领导任务：#961、#962、#970、#973、#977。
- 状态：设计稿。用户确认后才实现。
- 分工：设计由界面审美牵头（#968、#975、#980、#982），架构整理和定稿。
- 本文取代第一版（76b94b2）和 docs/sidebar-design.md §11 的初稿（ce6aab4）。

目标：
1. 把复盘自进化集中到 AI中心 的第 4 个标签里。标签里分三个小标签：待你决定、生效中的规则和技能、最近的复盘。要好找、好用、好看。
2. 整个侧边栏的界面文字按同一原则改成英文：
   - 短标签、状态、按钮、计数用英文；
   - 关于后果和操作方法的整句说明保留中文；
   - 名字和正文不改。

不做：
- 不改规则和技能的数据、命令和护栏（rules.mjs、skills.mjs、retro.mjs 的数据部分）；
- 不在界面上写复盘或提议；
- 不翻译用户和组长写的内容；
- “AI中心”这个名字先不改（见 §2 D）。

## 1. 现状的问题（界面审美在私有 tmux 里用造的数据看了 26、36、60 列和 NO_COLOR；真实 AI中心只截屏看）

1. 待决定的卡片把主页面挤满：36×60 的面板里，4 张卡片占 47 行，Agent 树只剩 3 行。
2. 生效中的规则藏在设置页第 29 行以下。每行只写“R4 组长、架构 trial 2/3 manual”，看不出规则的内容，状态列也对不齐。
3. 复盘没有地方看。
4. 中英混杂：状态和指标显示的是数据里的 id。
5. 60 列下，规则提议的正文被截成一行，用户等于在批准没看全的文字。
6. “依据”写的是轮次 UUID。
7. ! Revoke 点一次就执行。
8. 证据为空时也画一行。
9. 危险说明只是把命令再写一遍，没写后果；命令会从中间断开。
10. 📝 同时表示“编辑”和“复盘”。
11. ✎ 在部分终端里宽 2 列（#197）。
12. 真实 rules.json 里有一条 proposed 的 R1，真实侧边栏的主页面上却没有它的卡片，私有环境里同样的代码会显示。**实现前开发先查清楚**：是侧边栏还在跑旧代码，还是读取失败了。

## 2. 用词原则

- **A 改成英文**：短标签、状态、按钮、小标题、计数、空页文字、操作结果。
  - 同一个概念只用一个词：pending、active、queued、working…、failed、timeout、N more。
  - 时间写 `40m ago`、`5h ago`、`12-18`（复盘卡片里写 `12-18 23:50`），时长写 `10m`。
  - 计数只写数字，不加“条”“人”。
- **B 保留中文**：告诉用户后果、或者告诉用户怎么操作的整句。理由：
  - 用户必须一次读懂这些句子；
  - 这些句子通常较长，用英文缩写反而容易误读；
  - 其中好几处只在点危险按钮的那一刻出现。
- **C 不改**：团队名、成员名、职责、目标、计划步骤，以及消息、规则、技能、复盘的正文；AI中心 发给 agent 的通知正文。
- **D “AI中心”**：先不改。英文备选是 AI Hub，样子见图 J，由用户决定。要改的话，下面几处一起改：
  - sidebar.mjs:1473 的面板名；
  - agent-msg.sh:1042 打开侧边栏时设的面板名；
  - tmux/.tmux.conf:158 状态栏的开关。

## 3. 一级标签

- 写法是 📜 Msgs / ❓ Wait / 🔁 Resume / 🌱 Evolve，按键 1–4，Tab 和 Shift-Tab 循环切换。
- ICONS.retro 从 📝 改成 🌱（U+1F331），📝 留给编辑。新增 ICONS.retroList = 🔍（U+1F50D）。两个都已验证：Emoji_Presentation，宽 2 列。
- 🌱 的角标是待你决定的实际条数：提议中的规则 + 提议中的技能 + 建议撤掉的（含过期）。为 0 时用 dim 色写 0。只有处理了才减少，看过不清零。
- 缩写步骤：第 7–9 步照旧，另加两步：
  - 第 10 步：去掉每个标签内部的空格；
  - 第 11 步：只在 NO_COLOR 下做，把 ❌N 缩成 ❌。
- 宽度验算：

| 宽度 | 情况 | 宽度计算 |
|---|---|---|
| 60 列 | 全写、单位数 | 1+15+1+11+1+13+1+13=56，放得下；全是 9+ 时第 7 步缩写非当前的 |
| 36 列 | 当前是 Evolve 或 Resume | 1+8+1+5+1+5+1+13=35，正好放下；全是 9+ 时第 8 步缩写当前的 |
| 26 列 | 最坏情况：`▌📜9+❌9+ ❓9+ 🔁9+ 🌱9+`（第 10 步） | 正好 25 列，可点列 2–10 / 12–15 / 17–20 / 22–25 |
| 26 列 NO_COLOR | 最坏情况：`[📜9+❌] ❓9+ 🔁9+ 🌱9+`（第 11 步） | 24 列 |

## 4. 🌱 Evolve 里的小标签

**三个小标签**：🔔 Pending N / 🟢 Active N / 🔍 Retros N。

- Pending：要你决定的完整卡片，从不折叠。排序：
  1. 有害或过期的；
  2. 规则和技能的提议；
  3. 无效或休眠的。
- Active：所有还在生效的规则和技能，一条一行（id 加粗、正文 dim 截断、状态靠右；layoutWidth ≥50 时加日期），点开是卡片。
  - 也列出被建议撤掉、但还没撤的。和 Pending 里同一条的 Revoke 按 id 共用确认状态，所以两处不会不同步。
  - 排序：harmful、expired、no effect、dormant、trial、effective；同一状态里新的在前。
- Retros：有 end 的轮次，按 end 从新到旧，最多 10 份。
  - 窄时每份两行：“团队名 #问题号”加时间；下一行是“[类别] 摘要”。宽时一行，名字那一列补齐（最多 16 列）。
  - 摘要取第一个类别不是 other 的条目；还没写的写 `no retro yet`。
  - 点开是卡片，内容：不为 0 的事实、每个条目、当轮生效的规则、当轮提议。

规则和技能放在同一个小标签里。理由：
- 技能少；
- 状态、证据、撤掉的方式都一样，R 和 S 开头的编号就能区分；
- 分开会多一个常常是 0 的小标签，26 列也更难放下。

**层级区分**：
- 一级：bar 底，每个标签是按钮（主按钮或次要按钮），当前的标签有 ▌；NO_COLOR 下用 [ ]。
- 二级：在一级下面一行，floor 底，没有按钮底色，缩进 2 列，标签之间空 2 列。当前的小标签用 on 色加粗，其他用 text 色，0 用 dim。下面紧跟一行下划线：整行是 ─（rule 色），当前小标签正下方是 ━（on 色）。
- 下划线行同样的列也可以点。标签之间的空列不能点。
- NO_COLOR 下，一级用 [ ]，二级用 ━，二级里绝不出现 [ ]。测试按 ━ 所在的列认出当前小标签。

**缩写**：
- “🔔 Pending 9+”宽 13 列，“🟢 Active 9+”“🔍 Retros 9+”各 12 列；写全一共要 40 列。
- 放不下时依次：
  1. 非当前的缩成“图标+数字”；
  2. 标签之间的空列从 2 缩成 1；
  3. 数字大于 9 写 9+。
- 当前的小标签总是写全。
- 验算：
  - 36 列：一般 24 列，最坏 27 列；
  - 26 列：最坏的是当前为 Pending 9+，2+13+1+4+1+4=25，正好放下；当前是另外两个时是 24 列。

**默认打开哪页**：sidebar.json 加两个字段：
- `sub`：用户最后一次亲手选的小标签，值是 pending、active 或 retros；
- `pendingSeen`：用户最后一次停在 Pending 页时看到的待决定 id。

每次进入 🌱 时，按下面的顺序决定：
1. 从主页提示点进来的：打开 Pending。
2. 有待决定的 id 不在 pendingSeen 里，也就是有新东西：打开 Pending。只有这种情况会覆盖用户记住的选择。
3. 否则打开 `sub`；如果 `sub` 是 pending 但现在为 0，就打开 Active。
4. 第一次使用、还没有 `sub` 时：有待决定就开 Pending，没有就开 Active。

其他规则：
- 自动选的页不写进 `sub`。停在 Pending 页时，每次画出都更新 pendingSeen。
- 在 🌱 里面从不自动切换小标签。
- 设置页的入口打开 Active。

**角标**：
- 🔔 是待决定的条数，大于 0 时数字用 wait 色，非当前时也一样；
- 🟢 是生效中的条数，含建议撤掉但还没撤的和过期的；
- 🔍 是列出的复盘份数，最多 10。

都是实际数量，0 时整个小标签用 dim 色。新复盘不加角标，只出现在 Retros 页最上面，时间写 now。

**滚动和展开**：
- 每个小标签同一时间只展开一条，各自记住展开项和滚动位置（offsets 的键是 `evolve:pending`、`evolve:active`、`evolve:retros`）。
- 滚动的单位：Pending 是一张卡片，Active 是一行，Retros 是一份，展开的算一个。放不下时最后一行写 `  v N more`。
- 展开后是 on 框、card 底的卡片；点卡片里不是按钮的地方会收起。切换标签时保持展开状态，侧边栏重启后清空。
- 没有工具行，由小标签行和下划线行代替。🌱 是当前标签时，标签区至少保留 8 行。
- 操作后的那一行（leftOver）放在下划线行下面，显示 8 秒。

**主页提示**：
- 放在原来 retroCards 的位置，也就是组队申请卡片下面、Agent 树上面。
- 只占 1 行，后面空 1 行，只在待决定大于 0 时出现：` 🌱 2 pending   Open`，alert 底，wait 字。
- 有有害或过期的时候：dangerCard 底，bad 字，后面加 `· 1 harmful`，窄时先省掉这一段；NO_COLOR 下在数字后面加 ` !`。
- 整行可点：切到 🌱 的 Pending 页并回到页首，不改 `sub`。主页面不再显示规则和技能的卡片本身。

**设置页**：
- 原来“规则和技能”那一节（ruleRows）删掉，换成一行入口 `  🌱 Rules & skills N   Open`。N 是生效中的条数，Open 是次要按钮。
- 点它会关掉设置页，打开 🌱 的 Active 页。查看和撤掉只在一个地方做。

## 5. 交互

- 点一次就执行：Accept、Reject、Edit、Keep、Open。理由：批准了还能撤掉，拒绝只是不采用，都不伤环境。
- 点两次才执行：
  - 所有 ! Revoke（Pending 页的建议撤掉卡片，Active 页展开的卡片）。第一次点后按钮变成 `! Revoke?`，上面多一行 bad 字“再点一次撤掉，之后新开的成员不再看到它”。8 秒后或点了别处复原，写法照 ! Delete?。
  - **含危险命令的技能，Accept 也要点两次**（新增，等用户确认）。第一次点后按钮变成 `✓ Accept?`，上面多一行 bad 字“含 N 条危险命令（红色 ! 行），再点一次批准”。
- 标红：
  - ! Revoke、! Delete 用危险按钮；
  - 危险命令行和后果说明（例如“! 会删除 ~/work/old-team”）用 bad 字；
  - 有害的卡片用 dangerCard 底。
- 卡片的改动：
  - 正文和依据在任何宽度下都换行显示全；
  - target、guard 各占一行；
  - 证据为空时不画；
  - 命令不截断，但优先在空格处换行；
  - 依据写“团队名 #问题号”，不写 UUID。
- 键盘只在主页面有效：
  - 1–4、Tab、Shift-Tab 切换一级标签；
  - ←（`\x1b[D`）、→（`\x1b[C`）只在 🌱 是当前标签时切换小标签，到两头就停，不循环；
  - ↑（`\x1b[A`）、↓（`\x1b[B`）滚动当前页，一次一个单位，同滚轮；
  - 方向键和 Shift-Tab 要先于 Esc 判断。
- 有新内容时：
  - 新提议，或者某条规则变成有害、无效、休眠、过期：🌱 的数字加 1，主页提示出现或更新，不自动切换标签；
  - 有害或过期的：主页提示变成 dangerCard 底。

## 6. 对照表

### 6.1 🌱 里面

状态（数据里的值 → 显示的词 → 颜色）：

| 数据里的值 | 显示 | 颜色 |
|---|---|---|
| proposed | 卡片标题 New rule / New skill | wait |
| trial | trial 2/3（seen/window） | question |
| effective | effective | good |
| ineffective | no effect | wait |
| harmful | harmful | bad |
| dormant | dormant | dim |
| expired（技能） | expired | bad |
| rejected、revoked | 不显示，只在操作后那一行出现 | — |

指标（都用 dim 色）：

| 数据里的值 | 显示 |
|---|---|
| duration | time（值写 24m） |
| messages | msgs |
| stuck | stuck |
| stuck_max | max stuck |
| failed | failed |
| prompts | prompts |
| prompt_max | max prompt |
| reminded | reminders |
| manual | manual |
| blocked | blocked |
| rule_chars | rule chars |
| skill_chars | skill chars |

复盘类别：

| 数据里的值 | 显示 | 颜色 |
|---|---|---|
| stuck、prompt、rerun、rework、manual、slow、repeat、other | [stuck]、[prompt]、[rerun]、[rework]、[manual]、[slow]、[repeat]、[other] | [类别] 用 dim，正文用 text |
| rule | [rule] | 整条 wait |

角色：lead、architect、dev、tester、all。

卡片里的标签词：refs、target、guard（原来的“不变差”）、evidence、from、since、seen 2/3、check（技能自检）。

提示：

| 情况 | 显示 |
|---|---|
| 和别的规则目标相同 | same target as R1 — merge? |
| 批准后会顶替别的规则 | replaces R1 |
| 扩展已有技能 | extends X |
| 和已有技能很像 | like S1 — extend? |
| 技能步骤需要用户输入 | 👤 需要用户在终端输入，成员不会尝试（B） |

卡片标题：New rule、New skill、Revoke?（建议撤掉，第二行写 `· still active`）、Skill expired。

操作后那一行用 good 色：

| 操作 | 显示 |
|---|---|
| 批准 | R2 accepted · 之后新开的成员会看到它（后半句是 B） |
| 拒绝 | R2 rejected |
| 撤掉 | R3 revoked |
| 保留 | R3 kept |
| 编辑 | R2 edited |

失败时用 bad 色写命令返回的原文。

空页文字：
- Pending：Nothing to decide. Rule and skill proposals, and rules suggested for revoking, show up here.
- Active：No active rules or skills. A proposal becomes active once you accept it in Pending.
- Retros：No retros yet. The team lead writes one at the end of each round.
- 三个都为空时，每页都显示：No rules, skills or retros yet. Team leads write a retro after each round and may propose rules or skills; nothing applies until you accept it.

### 6.2 整个侧边栏（sidebar.mjs 的行号以 be91edd 为准；A 改英文、B 留中文、C 不改）

**一级标签和工具行**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 1133 TABS | 消息 / 等待 / 恢复 → Msgs / Wait / Resume，加 🌱 Evolve | A |
| 1329 | 最近消息、还没有消息 → Recent、no messages | A |
| 1348 | 等待回复、没有在等回复的消息 → Waiting、nothing waiting | A |
| 1352、1354 | ⏳ 排队中、❓ 等待回复 → ⏳ queued、❓ waiting | A |
| 1359 | 可恢复的团队、没有可恢复的团队 → Resumable、no paused teams | A |
| 1394 | v 还有 N 条 → v N more | A |
| 1320 | ⛔ X 已到消息上限 → ⛔ X hit msg limit | A |
| 1324 | 点这里处理 | B |

**主页面**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 1282 | 📨 组队申请 / 团队加人 + N 人 → 📨 New team / Add members + N members（36 列以下只写数字，第 3 步） | A |
| 1292 | 没有打开的 agent → no agents | A |
| 1296 | 其他机器 → Machines | A |
| 1231、47 | 收不到 · 浏览界面 / 确认框 → blocked · browsing / prompt（不用 unreachable：太长；blocked 和 ⛔ 同义） | A |
| 1267 | ⏳ 计划未完成，成员都在等 → ⏳ idle, plan open（验收 #1045：原来的写法 26 列放不下） | A |
| 1267 | 💤 全队待命，等你派任务 → 💤 idle, needs a task | A |
| 394 | 📋 组长还没写计划 → 📋 no plan yet | A |
| 404 | ✅ 全部完成 → ✅ all done | A |
| 413 | · 旧计划 → · old plan | A |
| 1473 | 🤖 AI中心 · q hide：不改（D） | D |

**计划页**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 419、420 | 目标 / 当前 → goal / now | A |
| 422、429 | 组长还没写计划的说明、“30 分钟没有更新，可以问问组长” | B |

**暂停和恢复**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 439、453 | 正在恢复… / 正在暂停… → resuming… / pausing… | A |
| 442、570 | 失败 → failed（后面跟的错误原文是 B） | A |
| 465 | 打断和对话保留的说明 | B，页名换成 🔁 Resume |
| 467 | 暂停「X」？ → Pause X? | A |
| 488 | 👑 + N 人 → 👑+N | A |
| 493 | 消耗额度的说明 | B |

**组队申请页**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 906 | 组队申请 / 团队加人申请、/ N 人 → New team / Add members、2 / 3 | A |
| 907、689 | 成员N → member N | A |
| 916 | 已有 a、b → already: a, b | A |
| 920 | 默认 → Default（第 8 步直接省掉） | A |
| 507 | 三档权限的说明 | B |
| 546、547 | 架构、组长 | C |
| 581 | 正在打开… / 正在拒绝… → opening… / refusing… | A |
| 732 | 点这里填写职责 → + role | A |
| 755、935、937 | 不能删除、缺职责、目录或镜像不对的提示、选择成员会消耗额度 | B |
| 762、769 | 独立工作区、git 独立工作区 → git worktree | A |
| 766、767 | 隔离或共用的说明 | B |
| 777、825 | repo 工作区 → repo workspace | A |
| 781 | 读不出 repo 工作区：… | B |
| 809、810 | repo 镜像、🪞 选 repo 镜像 → mirror、🪞 Pick mirror | A |
| 822、823、835 | repo 工作区和完整下载的说明 | B |
| 839 | 前缀“镜像 ” → “mirror ”（保留门槛从 20 提到 22） | A |

**目录页和专家页**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 655 | 📂 X 的工作目录 → 📂 Folder · X | A |
| 663 | 没有子目录 → no subfolders | A |
| 639、650 | 目录不存在、没有权限 | B |
| 698 | 🎓 X 用哪个专家 → 🎓 Expert · X | A |
| 709 | 还没有专家… → no experts · see agents/experts/README.md | A |

**同步卡片**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 852 | 正在处理… → working… | A |
| 878 | ⏳ 正在打开成员 → ⏳ opening members… | A |
| 880 | 🚫 已取消 → 🚫 canceled | A |
| repo.mjs:184、213、218、294；team.mjs:427、491、495、513、575、593–595 | 错误原文 | B，不改；sidebar.mjs:862 去前缀的正则不变 |

**机器页**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 342 | 💻 选择要互联的机器 → 💻 Machines | A |
| 343 | 来自 ~/.ssh/config，点一行切换 | B |
| 338 | 没有找到机器 → no machines | A |
| 319 | 连接 💻 X？ → Connect 💻 X? | A |
| 320 | 需要时会在那里安装 agent-msg | B |
| 273 | 超时 → timeout | A |
| 283–287 | SSH 出错提示 | B |

**消息全文页**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 61、62 | 提问 / 回复 / 通知 / 用户 / 消息 → question / reply / notice / user / message | A |
| 1101 | 回答 #N → re #N | A |
| 1102、1103 | 从 / 到 → from / to | A |
| 1112 | “1-20/45 行” → 1-20/45 | A |
| markdown.mjs:107 | [图片] → [image] | A |

**设置页**

| 位置 | 现在 → 改成 | 类别 |
|---|---|---|
| 1032 | 🔧 设置 → 🔧 Settings | A |
| 1034 | 消息上限 → Msg limit | A |
| 1035 | 消息上限的说明 | B |
| 1021、1022 | 计数时长、同一团队、其他；N 分钟、N 条、不限制 → Window、Same team、Others；Nm、N、unlimited | A |
| 1038 | 正在计数 N 对 → counting N pairs | A |
| 1039 | ⛔ X 已到上限 → ⛔ X hit msg limit | A |
| 1039 | 点 Reset 后才能继续 | B |
| 961 | 填写格式的提示 | B |
| 964 | 已保存… → saved, applies to new msgs | A |
| 970 | 清零失败 / 已清零 → reset failed / reset | A |
| 1042 | 组队默认权限 → Default access | A |
| 995 | 成员确认框 → Member prompts | A |
| 978–980 | 三档的说明 | B |
| 990 | X 代答 … → X answered … | A |
| 1013 | 自动离开浏览界面 → Auto-leave browse | A |
| 1005、1006 | On / Off 的说明 | B |
| retro-view.mjs:205、206 | 原“规则和技能”一节 → 🌱 Rules & skills N   Open | A |

**retro-view.mjs**：用词照 §6.1。17、47、76、104、105、108–117、127、130、133、136、166–176、180、214、215 行改英文。157 行保留中文（B）。依据（214 行）改写成“团队名 #问题号”。

**给开发：几处代码用中文字符串做判断，要先改成用状态字段判断，否则改了文字以后会悄悄失效**：
- 463、485、489、883、905 的 `startsWith("正在")`；
- 1028 的 `/失败|要填/`；
- 689 的 `/^成员\d+$/`。

## 7. 宽度：英文化后要改的缩写步骤

- 第 3 步：“N members”缩成“N”；“blocked · browsing”省掉“· browsing”。
- 第 8 步：申请页的“Default”直接省掉。
- 消息卡片的类型名变长（question 8 列，原来的“提问”4 列）；26 列下时间先省掉（现有的第 1 步）。
- 设置页“Others unlimited 📝 Edit”在 36 列正好放下；再窄时三个 Edit 一起缩成 📝（现有规则）。
- 一级标签和二级小标签的验算见 §3、§4。

## 8. 草图

┆ 是面板最后一列，← 后面是注释，不画出来。所有草图都用脚本按显示宽度排过。

图 A：36 列主页面
```
╭─────────────────────────────────╮┆ ← wait 框，card 底；整张卡片可点
│ 📨 New team 固件升级小组      2 │┆ ← New team 用 wait，团队名 bold，人数 wait
│ 给板子加 OTA 升级               │┆ ← 目标原文
│                         Review  │┆ ← 主按钮
╰─────────────────────────────────╯┆
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀┆ ← shadow
 🌱 2 pending                 Open ┆ ← alert 底，wait 字；整行可点；Open 主按钮
                                   ┆
▌Agent 4               🔧 Settings ┆ ← bar 底；Settings 次要按钮
 🚀 工作 ───────────────── current ┆ ← ─ rule 色，current dim
 ├ 📍 0:claude                here ┆ ← here 底
 │ └ 🟢 claude 👑             idle ┆ ← idle dim
 │      + role                     ┆ ← link 色，可点
 └ 👥 2:贪吃蛇               Pause ┆ ← 次要按钮
   📋 no plan yet                  ┆ ← dim；可点，打开计划页
   💤 idle, needs a task           ┆ ← wait
   ├ 🟢 架构 ⭐📐             idle ┆
   │    设计整体结构，划分模块和…  ┆ ← 职责原文，dim
   ├ ⏳ 测试                  work ┆ ← question
   └ 🔔 开发    blocked · browsing ┆ ← alert 底；blocked 用 bad；“· browsing”第 3 步先省
        写代码                     ┆
                                   ┆
▌Machines               ➕ Machine ┆ ← bar 底
                                   ┆
 ▌📜 Msgs 3 ❌1   ❓1   🔁2   🌱2  ┆ ← bar 底；可点列 2–16 / 18–22 / 24–28 / 30–34
  Recent 8                 ^ 2 new ┆ ← 工具行 dim；^ 2 new 用 wait，可点
▎❌ #5 📢 notice             12:14 ┆ ← ▎和 ❌ 用 bad
▎贪吃蛇:架构 → 测试                ┆
▎the agent in %5 is gone           ┆ ← bad，原文
  v 7 more                         ┆ ← dim
```

图 B：36 列 🌱 Pending（2 条）
```
  📜3❌1   ❓0   🔁2  ▌🌱 Evolve 2 ┆ ← 一级可点列 2–9 / 11–15 / 17–21 / 23–35
  🔔 Pending 2  🟢4  🔍3           ┆ ← 二级可点列 3–14 / 17–19 / 22–24
  ━━━━━━━━━━━━─────────────────────┆ ← ─ rule 色，━ on 色；同样的列可点
╭─────────────────────────────────╮┆ ← wait 框，card 底
│ 🌱 New rule · 界面重设计 #915   │┆ ← wait；“· 界面…”用 dim，窄时先省
│ R2 · lead · trial 3 rounds      │┆
│   派活给 Codex 成员前先确认它的 │┆ ← 正文原文
│   面板高至少 20 行，否则先调整  │┆
│   布局再派                      │┆
│   refs #916 #917 E27            │┆ ← dim
│   target stuck                  │┆ ← dim
│   guard time msgs               │┆ ← dim
│  ✗ Reject   ✎ Edit    ✓ Accept  │┆ ← 次要、次要、主按钮；各点一次
╰─────────────────────────────────╯┆
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀┆
╭─────────────────────────────────╮┆ ← bad 框，dangerCard 底
│ 🌱 Revoke?              harmful │┆
│ R3 · dev · still active         │┆
│   每次提交前都跑完整的 test.sh  │┆
│   evidence 3 轮里耗时从 12.1 分 │┆ ← dim，数据原文
│            升到 31.4 分         │┆
│            （+160%），卡住没有  │┆
│            改善                 │┆
│  Keep                 ! Revoke  │┆ ← Keep 点一次；! Revoke 点两次
╰─────────────────────────────────╯┆
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀┆
```

图 C：36 列 🌱 Active（R4 展开，已点过一次 Revoke）
```
  📜3❌1   ❓0   🔁2  ▌🌱 Evolve 2 ┆
  🔔2  🟢 Active 4  🔍3            ┆ ← 二级可点列 3–5 / 8–18 / 21–23；🔔2 的数字 wait
  ─────━━━━━━━━━━━─────────────────┆
  R3 每次提交前都跑完整…   harmful ┆ ← id bold，正文 dim，状态 bad；整行可点
╭─────────────────────────────────╮┆ ← on 框，card 底；点卡片里不是按钮的地方会收起
│ R4 · lead, architect  trial 2/3 │┆ ← 状态 question
│ 接到追加需求时先回复预计影响再  │┆
│ 动手                            │┆
│ target manual                   │┆ ← dim
│ guard time msgs rule chars      │┆ ← dim
│ from 界面重设计 #915 · #916     │┆ ← dim
│      #917 E27                   │┆
│ since 12-14 · seen 2/3          │┆ ← dim
│ evidence after 3 rounds         │┆ ← dim
│ 再点一次撤掉，之后新开的成员不  │┆ ← bad，B 类；第一次点后才出现
│ 再看到它                        │┆
│                      ! Revoke?  │┆ ← 危险按钮；8 秒后或点别处复原
╰─────────────────────────────────╯┆
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀┆
  R5 回复里引用提交号…   effective ┆ ← good
  S2 check-panes 派活…   trial 1/3 ┆ ← question
```

图 D：36 列 🌱 Retros（第一份展开）
```
  📜3❌1   ❓0   🔁2  ▌🌱 Evolve 2 ┆
  🔔2  🟢4  🔍 Retros 3            ┆ ← 二级可点列 3–5 / 8–10 / 13–23
  ──────────━━━━━━━━━━━────────────┆
╭─────────────────────────────────╮┆ ← on 框，card 底；点卡片里会收起
│ 界面重设计 #915     12-18 23:50 │┆
│ time 24m · msgs 5 · stuck 1 ·   │┆ ← dim
│ reminders 1                     │┆
│ [stuck] 查根因时我自己多绕了一  │┆ ← [类别] dim，条目原文，引用 dim
│         圈，没先看 daemon 日    │┆
│         志，测试等了 12 分钟    │┆
│         #922 E27                │┆
│ [rule] R4 让组长每次先回复影    │┆ ← 整条 wait
│        响，追加需求很小时反而拖 │┆
│        慢 R4 #930               │┆
│ [other] 26 列截图一次通过 #931  │┆
│ active R4 R5 · proposed R2      │┆ ← dim
╰─────────────────────────────────╯┆
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀┆
  repo隔离 #700             5h ago ┆ ← 两行都可点
    [prompt] 成员三次停在 Codex …  ┆ ← dim
  界面重设计 #880            12-18 ┆
    no retro yet                   ┆ ← dim
```

图 E：36 列设置页
```
 🔙 Back                           ┆ ← 次要按钮
                                   ┆
▌🔧 Settings                       ┆ ← bar 底
                                   ┆
  💬 Msg limit                     ┆ ← bold
  两个 agent 之间，一段时间内最多  ┆ ← dim，B 类
  互发几条消息。0 表示不限制       ┆
  Window               10m 📝 Edit ┆ ← 值 bold；Edit 次要按钮；整行可点
  Same team             20 📝 Edit ┆
  Others         unlimited 📝 Edit ┆
                                   ┆
  counting 3 pairs        🔄 Reset ┆
  ✅ saved, applies to new msgs    ┆ ← good
                                   ┆
  👥 Default access                ┆ ← bold
   🔒 ask   🤖 auto   🔓 full      ┆ ← choices()，当前是主按钮
  多数直接做，有风险时才问         ┆ ← question，B 类
                                   ┆
  🙋 Member prompts                ┆
   📢 Notify   🤝   🔓             ┆ ← 放不下时，非当前的只留图标
  成员停在确认框上时通知领导，由你 ┆ ← dim，B 类
  去回答                           ┆
  ✅ 12:03 架构 answered 贪吃蛇:…  ┆ ← dim
                                   ┆
  📖 Auto-leave browse             ┆
   🟢 On   ⚪ Off                  ┆
  成员停在记录浏览界面 5 分钟、没  ┆ ← good，B 类
  人操作那个面板时，agent-msg 替你 ┆
  按一次界面上写的退出键           ┆
                                   ┆
  🌱 Rules & skills 4         Open ┆ ← 数字 dim；Open 次要按钮；整行可点，进 🌱 Active
```

图 F：26 列主页面和 🌱 Active
```
╭───────────────────────╮┆
│ 📨 New team 固件…   2 │┆
│ 给板子加 OTA 升级     │┆
│               Review  │┆
╰───────────────────────╯┆
 ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀┆
 🌱 2 pending       Open ┆ ← alert 底
                         ┆
▌Agent 4              🔧 ┆ ← Settings 缩成图标（第 7 步）
 🚀 工作 ────────────────┆ ← current 省掉（第 4 步）
 ├ 📍 0:claude           ┆
 │ └ 🟢 claude 👑   idle ┆
 │      + role           ┆
 └ 👥 2:贪吃蛇     Pause ┆
   📋 no plan yet        ┆
   💤 idle, needs a task ┆ ← 正好 25 列
   ├ 🟢 架构 ⭐📐   idle ┆
   │    设计整体结构，…  ┆
   ├ ⏳ 测试        work ┆
   └ 🔔 开发     blocked ┆ ← “· browsing”已省
        写代码           ┆
                         ┆
▌Machines             ➕ ┆
                         ┆
 ▌📜3❌1 ❓1 🔁2 🌱2     ┆ ← 第 10 步；可点列 2–8 / 10–12 / 14–16 / 18–20
  Recent 8               ┆
▎❌ #5 📢 notice         ┆ ← 时间省掉（第 1 步）
▎贪吃蛇:架构 → 测试      ┆
▎the agent in %5 is gone ┆
  v 7 more               ┆

 📜3❌1 ❓0 🔁2 ▌🌱2     ┆ ← 🌱 Active；可点列 2–7 / 9–11 / 13–15 / 17–20
  🔔2  🟢 Active 4  🔍3  ┆ ← 可点列 3–5 / 8–18 / 21–23
  ─────━━━━━━━━━━━───────┆
  R3 每次提交…   harmful ┆
  R4 接到追…   trial 2/3 ┆
  R5 回复里…   effective ┆
  S2 check-p…  trial 1/3 ┆
```
26 列二级标签的最坏情况：
```
  🔔 Pending 9+ 🟢9+ 🔍9+┆ ← 空列缩成 1；可点列 3–15 / 17–20 / 22–25
  ━━━━━━━━━━━━━──────────┆
```

图 G：60 列
```
 ▌📜 Msgs 3 ❌1   ❓ Wait 1   🔁 Resume 2   🌱 Evolve 2    ┆ ← 全写；可点列 2–16 / 18–28 / 30–42 / 44–56
  Recent 8                                         ^ 2 new ┆
▎❌ #5 📢 notice                                     12:14 ┆

  📜 Msgs 3 ❌1   ❓ Wait 0   🔁 Resume 2  ▌🌱 Evolve 2    ┆
  🔔 Pending 2  🟢 Active 4  🔍 Retros 3                   ┆ ← 二级全写；可点列 3–14 / 17–27 / 30–40
  ───────────────────────────━━━━━━━━━━━───────────────────┆
  界面重设计 #915  [stuck] 查根因时我自己多绕了…   40m ago ┆ ← 整行可点
  repo隔离 #700    [prompt] 成员三次停在 Codex 的…  5h ago ┆
  界面重设计 #880  no retro yet                      12-18 ┆
```
60 列的 Active 页在状态后面加日期，例如 `trial 2/3  12-14`。主页面的写法和图 A 一样，只是更宽：写“2 members”，按钮写全，`blocked · browsing` 写全。

图 H：NO_COLOR
```
 [📜 Msgs 3 ❌1]  ❓1   🔁2   🌱2  ┆ ← 一级的当前标签用 [ ]
  📜3❌1   ❓0   🔁2  [🌱 Evolve 2]┆
  🔔 Pending 2  🟢4  🔍3           ┆ ← 二级不用括号
  ━━━━━━━━━━━━─────────────────────┆ ← 靠 ━ 认出当前小标签
╭─────────────────────────────────╮┆
│ 🌱 New rule · 界面重设计 #915   │┆
│ R2 · lead · trial 3 rounds      │┆
│   …                             │┆
│ [✗ Reject] [✎ Edit]  [✓ Accept] │┆
╰─────────────────────────────────╯┆
                                   ┆ ← 阴影行留空
 🌱 2 pending                [Open]┆ ← 主页提示；有有害的时候写“🌱 3 pending !”
   🔒 ask [🤖 auto] 🔓 full        ┆ ← 设置页的权限选择
```
26 列 NO_COLOR 的一级标签条是“ 📜3❌1 ❓0 🔁2 [🌱2]”，最坏情况是“ [📜9+❌] ❓9+ 🔁9+ 🌱9+”，宽 24 列。

图 I：空状态（36 列）
```
  📜3❌1   ❓0   🔁2  ▌🌱 Evolve 0 ┆
  🔔 Pending 0  🟢4  🔍3           ┆ ← “Pending 0”用 dim
  ━━━━━━━━━━━━─────────────────────┆
  Nothing to decide. Rule and      ┆ ← dim
  skill proposals, and rules       ┆
  suggested for revoking, show up  ┆
  here.                            ┆

  🔔2  🟢 Active 0  🔍3            ┆
  ─────━━━━━━━━━━━─────────────────┆
  No active rules or skills. A     ┆
  proposal becomes active once you ┆
  accept it in Pending.            ┆

  🔔2  🟢4  🔍 Retros 0            ┆
  ──────────━━━━━━━━━━━────────────┆
  No retros yet. The team lead     ┆
  writes one at the end of each    ┆
  round.                           ┆

  🔔0  🟢 Active 0  🔍0            ┆ ← 三个都是 0，默认打开 Active
  ─────━━━━━━━━━━━─────────────────┆
  No rules, skills or retros yet.  ┆
  Team leads write a retro after   ┆
  each round and may propose rules ┆
  or skills; nothing applies until ┆
  you accept it.                   ┆
```
其他标签页为空时只写一行 dim 字：`  no messages`、`  nothing waiting`、`  no paused teams`。

图 J：AI Hub 备选（由用户决定）
```
─ 🤖 AI Hub ───────────────────────  ← 和别的面板同在一个窗口时的面板名
─ 🤖 AI Hub · q hide ──────────────  ← 只剩侧边栏时
 1:claude  2:贪吃蛇      🤖 AI Hub   ← tmux 状态栏右边的开关，打开时用亮色
```
现在写的是“🤖 AI中心”“🤖 AI中心 · q hide”。“AI Hub”和“AI中心”都是 6 列宽（AI中心 = 2+4），换名不改变任何宽度，面板名和状态栏开关都不用调整缩写。

## 9. 取舍

- **为什么分小标签**：三类内容的用法不同：Pending 要你动手，Active 是查状态，Retros 是看背景。上下排在一起时，Pending 的卡片很高（一张 10–16 行），会把另外两类推出屏幕。分开以后每页从顶上开始，滚动也只在一类内容里。
- **默认打开哪页**：尊重用户上次亲手的选择；只有出现新的待决定时才跳到 Pending，因为那是唯一要用户动手的事。已经看过的待决定不会每次都把用户拉回去。
- **层级**：一级是 bar 底上的一排按钮，二级是 floor 底上的文字加下划线。NO_COLOR 下一级用 [ ]，二级用 ━，两种标记不重复。
- **36 列下非当前的小标签只写图标和数字**：英文写全要 40 列。三个图标固定，当前那个总是写出名字，这比缩成 Pend、Act 更清楚。
- **主页提示只占 1 行**：卡片会把树挤走，1 行就够提醒，而且整行可点。
- **设置页只留入口**：查看和撤掉只在一个地方做，状态不会两处不一致。
- **和现有标签一致**：小标题、空页文字、`v N more`、一次滚一个单位、点两次的危险按钮，都照 Wait 和 Resume 两页的写法；展开的卡片照 Resume 页的 frame；状态词靠右，照树里的 idle 和 work。
- **中文只留 B 类**：见 §2。

## 10. 架构的决定

1. 采用 #982 的整体方案：一级标签全英文，🌱 写 Evolve。这推翻了 #980 里“一级写进化”的写法。
2. 含危险命令的技能，Accept 要点两次：这条只让批准更谨慎，随设计一起请用户确认。用户不同意就去掉，其余不受影响。
3. 建议撤掉的规则点 Keep 后，沿用现在的 kept 逻辑：它离开 Pending，Active 里照常显示原来的状态（harmful 或 no effect），之后也可以从那里撤掉。
4. §1 第 12 条（R1 不显示）由开发在实现前先查。
5. “AI中心”改不改名由用户定；不改的话 agent-msg.sh 和 tmux.conf 都不动。

## 11. 接口和分工（用户确认后）

- retro-view.mjs 导出：
  - `evolveCount()` → `{ pending, danger, active, retros }`；
  - `evolveTabs(width)`：二级标签行和下划线行；
  - `evolveCards(sub, width)`：当前小标签的卡片列表，每张卡片是一组行，结构同其他标签；
  - `evolveNotice(width, open)`；
  - `evolveLink(width, open)`。

  `retroCards`、`ruleRows` 删掉。
- sidebar.mjs 的改动：
  - TABS 和英文名；
  - tabBar 第 10、11 步；
  - build 的 evolve 分支，标签区至少 8 行；
  - 主页提示和设置页入口；
  - 按键 1–4、←→、↑↓；
  - sidebar.json 的 `sub` 和 `pendingSeen`；
  - §6.2 的全部 A 类文字；
  - 把用中文字符串做的判断换成状态字段。
- 文件分工：
  - 开发：sidebar.mjs、retro-view.mjs、markdown.mjs、docs/agent-msg.md、docs/shortcuts.md；如果用户选了 AI Hub，再加 agent-msg.sh:1042 和 tmux/.tmux.conf:158。
  - 测试：tests/ 下。
  - 界面审美：对照本文验收实际屏幕。
  - 架构：本文。
- 测试：
  - 新用例：
    - 标签存在且计数正确；
    - 待决定的卡片在 Pending 里，主页只有提示，点提示进 Pending；
    - Active 和 Retros 的列表与展开；
    - Revoke 和危险技能的 Accept 要点两次；
    - 默认打开哪页（新的待决定会覆盖记住的选择，看过的不会）；
    - 设置页入口；
    - 按键 4 和 ←→↑↓；
    - 26、36、60 列和 NO_COLOR 下对齐。
  - 新用例先在旧代码上确认会失败。
  - 写死中文的断言全部跟着改（test.sh、team.sh、waiting.sh、retro.sh、skills.sh、repo*.sh、tabs.mjs、screen.mjs 等）。
  - 要跑：sidebar.sh、retro.sh、skills.sh、syntax.sh、git diff --check，以及改了断言的那些测试。

## 12. 用户的决定和实现要求（领导 #992）

用户确认了 fd66d27 + 7aa10c7 的设计：
- 整体按 §11 实现；
- 含危险命令的技能，Accept 要点两次；
- 图标用 🌱；
- “AI中心”改名为 **AI Hub**。

### 12.1 改名规则

- **改**（用户能看到的地方）：
  - 面板名：sidebar.mjs 的 `🤖 AI Hub`、`🤖 AI Hub · q hide`，以及 agent-msg.sh 打开侧边栏时设的名字；
  - tmux/.tmux.conf 里显示的文字，只改显示文字，钩子不动；
  - 命令的输出和出错提示；
  - 发给 agent、用户会在面板里看到的通知：发件人 `from: "AI Hub"`、路由 `AI Hub → X`、common.mjs:108 那句“这是用户在 AI Hub 里的操作”；
  - MCP 工具描述（mcp.mjs）和简报（team.mjs）里提到的“AI中心”；
  - 用户文档：docs/agent-msg.md、docs/shortcuts.md、agents/README.md、agents/experts/*/instructions.md 里的叫法。
- **不改**：
  - 内部标识，比如 `@agent_msg_sidebar`、`sidebar-follow`、函数名；
  - 文件名和状态目录 `~/.local/state/agent-msg`；
  - 已经存下的历史记录；
  - `docs/*-design.md` 这些设计记录，它们记的是当时的决定（本文和 sidebar-design.md 的现行部分除外）。
- **兼容旧数据**：凡是用发件人判断的代码，要同时认“AI中心”和“AI Hub”，否则改名后旧的历史记录会判错。例如 retro.mjs:116 的 `from === "AI中心"` 改成在 `SYSTEM_SENDERS = ["AI Hub", "AI中心"]` 里查找。实现时 grep 一遍 `"AI中心"`，把所有字符串比较都找出来。
- 完成后 grep 一遍“AI中心”，每个保留的地方都列出原因，写进回复。

### 12.2 先做的两件事

1. 查清真实侧边栏为什么不显示 R1 的卡片（§1 第 12 条），修掉，写明根因。
2. 有几处用中文字符串做判断：`startsWith("正在")`（463、485、489、883、905 行）、`/失败|要填/`（1028 行）、`/^成员\d+$/`（689 行）。先把它们改成按状态字段判断，单独提交，再改文字。

### 12.3 分工（这次放宽开发的文件范围，由架构决定）

- 开发：
  - sidebar.mjs、retro-view.mjs、markdown.mjs；
  - 改名涉及的 agent-msg/*.mjs、agent-msg.sh、repo-demo.sh 和 tmux/.tmux.conf，只改显示文字和发件人；
  - docs/agent-msg.md、docs/shortcuts.md、agents/README.md、agents/experts/*/instructions.md。
  - 分几次提交：①中文判断改成状态字段 ②修 R1 ③英文化和 🌱 Evolve ④改名 AI Hub。
- 测试：tests/ 下（含 tmux/tests/ 里需要改的断言）。
  - 新用例先在旧代码 ca2624c 上跑，确认会失败。
  - 写死的中文断言、“AI中心”断言跟着改。
  - 要跑：sidebar.sh、retro.sh、skills.sh、tmux-missing.sh、tmux/tests/reload.sh、syntax.sh、git diff --check，以及改了断言的那些测试文件对应的测试。
- 界面审美：在私有 tmux 里用造的数据看 26、36、60 列和 NO_COLOR，对照草图验收。
- 架构：本文；检查实现是否符合设计；汇报时附上 36 列真实渲染的主页面和 🌱 三个小标签。

### 12.4 实现中补的决定

- **确认中的卡片保持可见**（测试 #1025）：点了第一次（`✓ Accept?` 或 `! Revoke?`）以后，卡片多出说明行、变高了。如果它因此放不下，就把页首往后移，移到刚好能完整显示这张卡片为止；卡片比整页还高时，页首就放在这张卡片上。确认状态结束（执行、复原或点了别处）以后，页首不自动移回去。设置页里 Active 的展开卡片、Resume 页的 `! Delete?` 也照这条做。
- **申请页的权限行**（开发 #1024 第 7 条）：放不下时先省掉“Default”这个词（第 6 步），再缩各档的名字。
- **验收 #1045 之后的修改**：
  - 设置页消息上限那几行：名字和值之间至少留 1 列；放不下时 unlimited 写成 off。
  - 设置页入口：放不下时写 `🌱 Rules N`，条数总是保留；和右边的按钮至少隔 1 列。
  - 团队提示改成 `⏳ idle, plan open`。
  - 方向键和滚轮一样，用 matchAll 处理一次送来的多个按键。
  - Active 展开的卡片：放不下时角色移到第二行，不省掉。“rule chars”“seen 2/3”这种词组不在中间断开，换行优先在“ · ”处断。
  - 危险技能的确认句改成“第 2 步含危险命令（红色 ! 行），再点一次批准”；有多步时写“第 2、4 步…”。
  - 主页提示在 NO_COLOR 下，只有“· N harmful”被省掉时才加“ !”。
  - B 类中文说明一律换行显示全，不截断。设置页权限档的说明也是这样。
  - 当前标签是 🌱 时不显示主页提示。
  - 不改：当前小标签是 Pending 时，数字照样用 on 色。当前标签的样式统一，比提醒更重要。
- **卡片比标签区高时**（测试 #1178）：卡片的头和尾都照常画出来，中间折叠成一行“⋯ N more lines”（dim 色）。尾部从确认说明行（有的话）开始，直到按钮行和下边框，保证按钮总能看到、能点。剩下的高度留给卡片开头。点折叠行不做任何事，要看全文可以把面板拉宽或拉高。消息页、Resume 页的卡片也照这条做。
