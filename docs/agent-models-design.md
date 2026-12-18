# 设计：按角色给团队成员指定模型（任务 #1079）

用户的出发点：“测试开的 agent 用便宜的模型”——测试成员主要跑命令看结果，不需要最强的模型，想省额度。
本文只是设计。界面重设计（Evolve、英文化、AI Hub）和 repo 隔离（📦 Repo 设置小节）都在改 sidebar.mjs 的设置页，等它们合进 main 后再实现。

## 目标和不做的事
- 目标：
  - 按角色 × agent 类型给新开的成员默认模型和思考强度。
  - 用户在 Settings 里改默认，在组队申请页上对某个成员临时改这一次。
  - 成员开不起来时一定有人知道。
- 不做：
  - 不改已开着的成员；
  - 不写用户的 ~/.codex/config.toml、~/.claude/settings.json；
  - 不给 agy 新成员（新成员只有 claude、codex，见 team.mjs 的 MEMBER_TYPES）；
  - 不按价格自动挑模型；
  - 领导（发起组队的 agent 本身）的模型不管，它不是我们启动的。

## 1. 现状（以 851f330 为准）
- 启动命令在 team.mjs 的 `TYPES`：
  - claude：`claude "${@:4}" "$1"`，恢复时 `claude "${@:4}" --resume "$2" "$1"`；
  - codex：`codex -c check_for_update_on_startup=false "${@:4}" "$1"`，恢复时 `… resume "$2" "$1"`；
  - agy：`agy -i "$1"`，恢复时 `agy --conversation "$2" -i "$1"`，没有 `${@:4}`。
- `openAgent` 组装这些参数，第 4 个参数起是额外参数（`setup.args`）：
  - 专家参数（experts.mjs `expertOptions`）；
  - 团队技能；
  - 组长的 Stop hook；
  - codex 的项目信任 `-c projects=…`（codexTrust）。
- 访问模式 `ACCESS` 插在程序名后面。
- 专家已经支持模型：expert.json 的 `model` 字段，只在成员类型与专家 `type` 相同时生效。
  - claude 专家加 `--model <model>`；
  - codex 专家把 `model = "…"` 写进专家自己的 CODEX_HOME 里的 profile `agent-msg-expert.config.toml`，再用 `--profile` 加载。
  - 没有思考强度。
- 恢复：
  - archive.mjs 存每个成员的 pane 选项（`@agent_type`、`@agent_conversation`、`@agent_access`、`@agent_expert` 等）；
  - team.mjs `restore` 用存档调 `openAgent`，`conversation` 有值时走恢复命令。
  - 模型现在不存（专家的模型在恢复时会重新从 expert.json 读）。
- 设置文件：common.mjs `settingsFile` = `~/.config/agent-msg/team.json`（`readSettings`），侧边栏写入（sidebar.mjs 的 settings/save）。

## 2. 各 agent 怎么指定模型（本机实测 --help，不凭记忆）

| agent | 版本 | 模型 | 思考强度 | 模型清单 |
|---|---|---|---|---|
| Claude Code | 2.1.352 | `--model <model>`：别名（help 举例 `fable`、`opus`、`sonnet`，指向该系列最新）或完整名（如 `claude-opus-5-5`） | `--effort low\|medium\|high\|xhigh\|max`，只对本次会话生效 | **没有**列出模型的命令 → 用仓库清单 |
| Codex CLI | 0.177.4 | `-m, --model <MODEL>` | 没有专用参数；配置键 `model_reasoning_effort`，用 `-c model_reasoning_effort="low"` 只对本次生效。注意：0.177 的 help 把 `-c` 标为 “Deprecated. Override a legacy configuration key”，现在仍可用（我们已在用 `-c check_for_update_on_startup` 和 `-c projects=`） | `codex debug models` 输出 JSON：slug、display_name、`default_reasoning_level`、`supported_reasoning_levels`、`priority`、`visibility`，**可动态取** |
| agy | 1.5.32 | `--model <id>` | `--effort none\|low\|medium\|high\|xhigh\|max` | `agy models`（要联网，“Fetching available models…”）；id 本身带强度，如 `gemini-4-neon-high` |

本机 `codex debug models` 里 visibility=list 的模型（priority 越小越靠前）：
- gpt-6.3-astra（“Our most capable”，默认 medium）
- gpt-6.2-astra
- gpt-6.2-sol（“Fast, go-to model for coding”）
- gpt-6.1-terra
- gpt-6.1-sol
- gpt-6-astra
- gpt-6-sol
- gpt-6-luna（“Fast and affordable model for easier tasks”）
- gpt-5.6-luna

用户现在的 codex 默认是 `gpt-6.3-astra` / `medium`（~/.codex/config.toml，只读查看）。

### 选项清单从哪里来
- 新文件 `agents/mcp/agent-msg/models.json`（仓库里，可人工维护），只放 CLI 取不到的信息：
  ```json
  {
    "claude": [
      { "id": "fable",  "label": "Fable",  "tier": 4, "note": "最强、最贵" },
      { "id": "opus",   "label": "Opus",   "tier": 3 },
      { "id": "sonnet", "label": "Sonnet", "tier": 2 },
      { "id": "haiku",  "label": "Haiku",  "tier": 1, "note": "待核实：help 没列这个别名" }
    ],
    "codex": [
      { "id": "gpt-6.3-astra", "tier": 4 }, { "id": "gpt-6.2-astra", "tier": 3 },
      { "id": "gpt-6.2-sol", "tier": 2 }, { "id": "gpt-6-luna", "tier": 1 }
    ],
    "efforts": { "claude": ["low", "medium", "high", "xhigh", "max"], "codex": ["low", "medium", "high", "xhigh", "max"] }
  }
  ```
  - `tier` 是相对档位（1 最便宜，4 最贵），界面上显示成 `$`…`$$$$`。具体档位**需要用户确认**（我们没有官方价格表可查）。
  - Claude 用别名不用完整名，这样新版本出来自动跟上；完整名用户也可以在 Change 里手输。
- Codex 选项：daemon 每天最多一次（或侧边栏打开 Models 时）运行 `codex debug models`（超时 20 秒），取 visibility=list 的 slug、display_name、支持的强度，缓存到 `state/models-codex.json`。
  - 合并 models.json 的 tier；清单里没有的新模型显示 `?` 档位。
  - 取不到时（没装、超时、格式变了）退回 models.json，界面注明“清单可能过时”。
- 不写死在代码里：代码只认 models.json 和 CLI 输出的结构。

## 3. 配置模型

### 角色
沿用并扩展 roles.mjs 的按名字/角色识别：
- `architect`：团队的架构，看 `@team_architect`。
- `developer`：研发、开发，已有 `DEVELOPERS`。
- `tester`：测试，已有 `TESTERS`。
- `reviewer`：审查、review，新增正则。
- `designer`：界面审美、设计、UI，新增正则。
- `lead`：组长。
- `other`：其余。

专家按它扮演的角色归类；另外 expert.json 的 `model`、`effort` 优先（见“优先级”）。

### 存放
`team.json` 里加一个键，不建新文件：
```json
"models": {
  "tester":    { "codex": { "model": "gpt-6.2-sol", "effort": "low" }, "claude": { "model": "sonnet", "effort": "low" } },
  "architect": { "claude": { "model": "fable", "effort": "high" } }
}
```
- 缺键或 `"model": ""` 表示**跟随 agent 自己的默认**（不加任何参数），这是一个显式选项“Default”。
- `effort` 可以单独为空，表示只换模型，强度用 agent 默认。

### 优先级（高到低）
1. 组队申请页上对这个成员的临时修改（只这一次，存在 proposal 里）；
2. expert.json 的 `model`、`effort`（专家自带，与类型相同才生效，与现在一致）；
3. Settings 里该角色 × 类型的默认；
4. agent 自己的默认。

### 默认值建议（首次没有 models 键时使用；用户在 Settings 改了就以用户为准）

| 角色 | Claude 成员 | Codex 成员 | 理由 |
|---|---|---|---|
| 架构 | fable · high | gpt-6.3-astra · high | 设计和把关，用最强 |
| 研发 | fable · high | gpt-6.3-astra · medium | 写代码，用最强 |
| 测试 | sonnet · low | gpt-6.2-sol · low | 主要跑命令、读结果、改断言，便宜一档 |
| 组长 | sonnet · medium | gpt-6.2-sol · medium | 派活和跟进，便宜一档，但要读懂汇报 |
| 审查 | Default | Default（现为 6.3-astra · medium） | 审查要找真问题，不建议降档 |
| 界面审美 | Default | Default | 少用，先不动 |
| 其他 | Default | Default | |

**需要用户确认**：
- (a) 架构和研发用 fable（最贵）还是 opus：fable 更强，但额度消耗最大。
- (b) 测试用 gpt-6.2-sol 还是更便宜的 gpt-6-luna。我们团队的测试成员也写测试用例，luna 可能不够；只跑命令的测试成员（如验证员）可以用 luna。
- (c) 各模型的档位 tier。
- (d) 首次升级后是直接按上表生效，还是全部先设为 Default、由用户自己打开。我建议**全部先 Default**，只把“测试”预设为便宜一档。这样行为变化最小，也正好回应用户的出发点。

### 启动参数（openAgent）
- claude：在 `setup.args` 末尾加 `--model <m>`、`--effort <e>`。专家已加的 `--model` 优先，不重复加。
- codex：
  - 加 `-m <m>`，以及 `-c model_reasoning_effort="<e>"`。
  - 专家成员的 profile 里已有 `model` 时不加 `-m`；强度写进专家 profile（与 `model` 同处），不用 `-c`。
- agy：不提供（只有旧团队的 agy 成员恢复时出现，照旧不加参数）。
- 恢复命令同样加这些参数（`claude --resume` 和 `codex resume` 都接受 `--model`、`-m`）。
- pane 选项新增 `@agent_model`、`@agent_effort`（值为空表示 Default），archive.mjs 的 options 列表加这两项，存档时一起存。

## 4. 界面

文字按英文化原则：短标签用英文，后果说明保留中文；NO_COLOR 下按钮用 `[ ]`。

### Settings → “🤖 Models” 小节
- 每个角色一行：`角色 类型 模型·强度 Change`。
  - 类型取该角色通常的类型（roles.mjs `typeForRole`：架构和研发是 C=Claude，其余是 X=Codex）。
  - 另一类型的设置在展开后改。
- 点 Change 展开选项列表：Default 在最上面，然后按 tier 从高到低，每项显示档位，下面是强度。

36 列：
```
🤖 Models
 Architect C fable·high   Change
 Dev       C fable·high   Change
 Test      X 6.2-sol·low  Change
 Review    X Default      Change
 Design    X Default      Change
 Lead      X 6.2-sol·med  Change
 Other       Default      Change
 只影响之后新开的成员；测试用便宜档
 省额度。专家文件里写了模型的优先。
```
展开（Test，36 列）：
```
 Test · Codex
  ● Default  (6.3-astra·medium)
  ○ gpt-6.3-astra          $$$$
  ○ gpt-6.2-astra          $$$
  ○ gpt-6.2-sol            $$
  ○ gpt-6-luna             $
  Effort  low  [med]  high  xhigh
  Claude: sonnet·low       Change
  Done
```
26 列（Change 缩成 `›`，类型字母去掉，强度缩写）：
```
🤖 Models
 Arch    fable·hi     ›
 Dev     fable·hi     ›
 Test    6.2-sol·lo   ›
 Review  Default      ›
 Design  Default      ›
 Lead    6.2-sol·md   ›
 Other   Default      ›
 只影响新开的成员
```
展开（26 列）：
```
 Test · Codex
  ● Default
  ○ 6.3-astra     $$$$
  ○ 6.2-sol       $$
  ○ 6-luna        $
  Effort lo [md] hi xh
  Done
```

### 组队申请页
每个成员行在类型后显示会用的模型，`Model` 按钮只改这一次。

36 列：
```
 研发   C fable·high      Model
 测试   X 6.2-sol·low     Model
 审查   X Default         Model
```
26 列：
```
 研发  fable·hi   ›
 测试  6.2-sol·lo ›
```
在申请页改了以后，那一行后面标 `*`，并在行下用中文注明：“只这一次，Settings 里的默认不变”。

## 5. 已开着的成员、恢复、propose_team
- 已开着的成员不受影响：设置只在 `openAgent` 时读取。
- 恢复团队：**建议用原来的模型**。
  - 理由：同一个会话继续，换模型可能让风格和上下文理解变化；用户当初开这个团队时看到的就是那个模型。
  - 做法：存档里有 `@agent_model` 就用它；存档里没有（旧存档）就按当前设置。
  - 恢复页每个成员显示模型，可以像申请页一样临时改。
  - 若原模型校验不通过（下一节），就改用当前设置并在恢复结果里写明。
- propose_team 里领导能不能指定模型：**建议第一版不让指定**。
  - 理由：模型直接决定用户的额度，应由用户决定；领导不知道用户的额度情况，而且领导一般会倾向选最强的。
  - 领导在 propose 的结果和申请页里能看到每个成员会用的模型。
  - 如果用户希望领导能建议，可以加一个只允许降档的 `cheaper: true` 提示（采纳由用户在申请页点）。**需要用户决定。**

## 6. 风险和提示（不能让成员开不起来却没人知道）
- 启动前校验（不花额度）：
  - codex 模型不在 `codex debug models` 的列表里（或缓存里），或强度不在它的 `supported_reasoning_levels` 里：
    - Settings 里选不到（列表只给合法项）；
    - 手输或旧设置在申请页显示 `?`，并用中文写明“这个模型 Codex 清单里没有，可能开不起来”；
    - 强度不支持时改用该模型的 `default_reasoning_level` 并注明。
  - claude 模型不是 models.json 里的别名，也不像完整名（`claude-` 开头）时同样标 `?`。
  - CLI 版本不支持：每个 CLI 版本（`claude --version`、`codex --version`）查一次 `--help`，缓存在 state。
    - 没有 `--effort`（claude）或 `-m`（codex）时，不加该参数，并在申请页和启动结果里注明“这个版本不支持指定强度/模型，用默认”。
    - codex 的 `-c` 已标 Deprecated：若将来 `-c model_reasoning_effort` 被拒，同样按“不支持”处理。
- 启动后确认（账号没有该模型的权限、名字被下线，只有运行时才知道）：
  - 沿用 team.mjs 的 checkMembers 和 prompts.mjs 的屏幕扫描，成员启动后 60 秒内出现下面任一情况，就判定“模型问题”：
    - agent 进程退出（面板回到 shell，`agent_kind` 为空）；
    - 屏幕上出现 model 相关的错误字样（models.json 里放一组正则，如 `model .* (not found|not available|does not exist|not supported)`、`invalid model`、`You don't have access`）。
  - 判定后：
    - 立刻通知领导，正文包含成员名、用的模型和屏幕最后几行；
    - 侧边栏该成员行标红，提示“Reopen with Default”。
    - 不自动换模型重开：会话、额度都由用户决定，只提供一键操作。
- 不会静默：
  - `team open` 和 `restore` 的结果里列出每个成员实际用的模型·强度（包括 Default），领导汇报时能看到；
  - 写入 prompt-answers 一样的 jsonl 日志 `state/model-launches.jsonl`，供复盘查。

## 实现时的分工建议（等 sidebar 两个团队合进 main 后）
- 研发：
  - models.json（新）、roles.mjs（新角色正则、`roleOf`）；
  - team.mjs（`openAgent` 加参数、优先级、申请页数据、启动后确认）；
  - experts.mjs（专家 `effort`）；
  - archive.mjs（存 `@agent_model`、`@agent_effort`）；
  - daemon.mjs（codex 清单缓存）、sidebar.mjs（Models 小节、申请页和恢复页的 Model 按钮）；
  - mcp.mjs（propose 结果里显示模型）；
  - docs/agent-msg.md、agents/experts/README.md（expert.json 加 `effort`）。
- 测试：tests/roles.sh（角色识别）、tests/team.sh（假 claude/codex 记录收到的参数：默认不加、设置后加、临时修改只这一次、专家优先、恢复用原模型）、tests/sidebar.sh 的 Models 小节（36、26 列）、模型错误时通知领导（假 agent 打印错误后退出）。
- 相关测试（按新规则）：syntax.sh、roles.sh、team.sh、restore.sh、sidebar.sh、git diff --check。

## 需要用户决定的点
1. 架构和研发用 fable（最强最贵）还是 opus。
2. 测试用 gpt-6.2-sol / sonnet，还是更便宜的 gpt-6-luna /（haiku，待核实是否可用）。
3. 各模型的价格档位（tier），我们查不到官方价格，需要用户给或认可。
4. 升级后默认：全部 Default、只把测试设为便宜档（我们建议），还是直接用上面的整张建议表。
5. 恢复团队用原模型（我们建议）还是当前设置。
6. 领导能否在 propose_team 里建议模型（我们建议第一版不能；可选：只允许“降档”的建议，由用户点采纳）。

## 用户的决定（领导 #1085，以本节为准，覆盖上文的建议和“需要用户决定的点”）
1. 升级后的默认：只把“测试”降一档，其他角色全部 Default（跟随 agent 自己的默认，不加参数）。即 team.json 没有 `models` 键时，等同于：
   `{ "tester": { "codex": { "model": "gpt-6.2-sol", "effort": "low" }, "claude": { "model": "sonnet", "effort": "low" } } }`，其余角色 Default。
2. 测试用中档：Codex gpt-6.2-sol · low，Claude sonnet · low。
3. 架构和研发默认仍是 Default，不主动设；Settings 的 Claude 选项里给 opus 标“推荐”（用户偏好 opus 而不是 fable）。models.json 的条目加 `"recommend": ["architect", "developer"]`。
4. 恢复暂停的团队用原来的模型（存档里的 @agent_model / @agent_effort）；原模型不可用时改用当前设置，并在恢复结果里写明。
5. 第一版领导不能在 propose_team 里指定模型。
6. 价格档位：只标相对档位，models.json 顶部注明“相对档位，非官方价格”。Claude：fable > opus > sonnet > haiku；Codex：astra > sol > luna，同名的版本号新的更贵（如 6.3-astra > 6.2-astra）。tier 按这个顺序给。
   - haiku：实现时先核实 `claude --model haiku` 是否被接受（例如在临时目录用一次最短的非交互调用看是否报模型错误，或查 `claude --help`/文档），不被接受就不列。
- 实现仍等界面重设计和 repo隔离合进 main 后由领导另发任务。

## 实现的模块和接口（领导 #1089：现在开始实现，sidebar.mjs 的改动集中在新模块，只留少数调用点）
- `agents/mcp/agent-msg/models.json`（新，清单）：顶部 `"note": "相对档位，非官方价格"`；`claude`、`codex` 两组条目 `{ id, label, tier, recommend? }`；`efforts`；`errors`（模型错误字样的正则字符串数组）。
- `agents/mcp/agent-msg/models.mjs`（新，全部逻辑，不依赖 sidebar）：
  - `roleKey({ name, role, architect, lead })` → `"architect"|"developer"|"tester"|"reviewer"|"designer"|"lead"|"other"`（用 roles.mjs 的正则；roles.mjs 新增 `REVIEWERS`、`DESIGNERS`）。
  - `DEFAULT_MODELS`：#1085 第 1 条，只有 tester。
  - `modelFor({ key, type, expert, once, settings = readSettings() })` → `{ model, effort, source }`，source 为 `"once"|"expert"|"settings"|"default"`；空字符串表示 Default。
  - `modelArgs(type, { model, effort })` → 参数数组（claude：`--model`、`--effort`；codex：`-m`、`-c model_reasoning_effort="…"`；其他类型 `[]`），只加支持的参数（见 `cliSupports`）。
  - `catalog(type)` → `[{ id, label, tier, efforts, recommend }]`：codex 合并 `state/models-codex.json` 缓存；`refreshCodexCatalog()` 运行 `codex debug models`（20 秒超时，每天至多一次），失败就保持清单。
  - `checkModel(type, { model, effort })` → `{ ok, note }`（中文 note）；强度不支持时给出替代强度。
  - `cliSupports(type)` → `{ model, effort }`，按 `<cli> --version` 缓存 `--help` 的结果到 state。
  - `modelProblem(screenText)` → 匹配到的错误行或 `""`。
- `team.mjs`：
  - propose 时为每个成员算出 `model`、`effort`、`modelSource` 存进提案（领导不能传）。
  - 新动作 `model <提案号> <成员名> <model|""> <effort|"">`：只改这一次，标 `once`；sidebar 调它。
  - `openAgent` 接收 `model`、`effort`，用 `modelArgs` 加参数（专家已有模型时不重复），设 pane 选项 `@agent_model`、`@agent_effort`。
  - open、restore 的结果文字列出每人的“模型·强度”（Default 写 Default）。
  - restore 用存档里的模型，`checkModel` 不通过时改用 `modelFor` 的当前设置并写明。
  - 启动后 60 秒内进程退出或 `modelProblem` 命中 → 通知领导，写 `state/model-launches.jsonl`。
- `experts.mjs`：expert.json 支持 `effort`；codex 专家写进 profile（`model_reasoning_effort`），claude 专家加 `--effort`。
- `archive.mjs`：options 加 `@agent_model`、`@agent_effort`。
- `sidebar-models.mjs`（新）：`modelsSection(width, state)` 返回 Settings 的 “🤖 Models” 小节的行和按钮；`memberModelCell(member, width)` 返回申请页、恢复页成员行的模型单元格和 `Model`/`›` 按钮；`onModelsClick(...)` 处理展开、选择、保存（写 team.json 的 `models`）。sidebar.mjs 只在设置页、申请页、恢复页各加一处调用（实现后在回复里列出行号）。
- `mcp.mjs`：propose_team 的说明写明“模型由用户设置，领导不能指定”；结果里显示每人的模型。
- `common.mjs` PROGRAM 和 agent-msg.sh PROGRAM_FILES 加 `models.mjs`、`sidebar-models.mjs`、`models.json`（若列表只收程序文件，json 照现有做法处理）。
- 文档：docs/agent-msg.md（Models 设置、优先级、恢复、出错提示），agents/experts/README.md（expert.json 的 `effort`）。

### 测试（测试成员，先在旧代码上失败）
- roles.sh：`roleKey` 各角色，含 reviewer、designer。
- 新 tests/models.sh（由 test.sh 调用）：`modelFor` 的优先级；`modelArgs` 两种类型和 Default 时为空；`checkModel` 对未知模型和强度给出 note；`modelProblem`；清单里 tier 顺序（fable > opus > sonnet；astra > sol > luna）；codex 清单缓存坏了时退回 models.json。
- team.sh：假 claude/codex 把收到的参数写到文件：默认不加参数；测试成员默认带 `gpt-6.2-sol`/`low` 或 `sonnet`/`low`；Settings 改了按设置；`team model` 只改这一次；专家的模型优先；open 结果列出模型。
- restore.sh：存档里的模型在恢复时用上；把存档模型改成未知名时改用当前设置并写明。
- sidebar.sh：Models 小节在 36 和 26 列下的行（按钮文字和档位），点 Change 展开、选一项后 team.json 写入；NO_COLOR 下的 `[ ]`。
- 模型出错：假 agent 打印 “model … not found” 后退出 → 领导收到通知。
- 相关检查：bootstrap/tests/syntax.sh、roles.sh、models.sh、team.sh、restore.sh、sidebar.sh、git diff --check。

### 接口确认（测试 #1152 的提问）
- `team model <提案号> <成员名> <model> <effort>`：只能由侧边栏面板发起（agent 发起报 only the user）。
- 提案里每个成员有 `model`、`effort`（和 `modelSource`）字段。
- pane 选项 `@agent_model`：Default 的成员**写字符串 "Default"**，不留空。原因：恢复时要区分“当时就是 Default”（恢复仍用 Default）和“旧存档没有记录”（按当前设置）。`@agent_effort` 同理，Default 写 "Default"。
- 恢复时改用当前设置的说明：写在 restore 的输出里，并随恢复结果发给领导；测试检查二者之一即可。

### 实现与设计的差异（研发 #1162，已接受）
- 申请页模型单元格放在卡片已有行的右侧（卡片行数和 36 列可见性限制），不在“类型之后”。
- 临时修改两条路：`team model` 写 state/model-once.json，open 请求里的 modelOnce 优先。
- 恢复改用当前设置的说明只发给领导，不写 restore 的 stdout（侧边栏把 stdout 当领导面板号）。
- 未做（后续）：出错后侧边栏成员行标红和 “Reopen with Default”；Settings 的 Default 行不显示 codex 自身默认。出错时通知领导并写 state/model-launches.jsonl 已做。
- 启动后检查对所有 claude/codex 成员都做，进程退出也通知（写明“可能是模型或强度不能用”）。
- haiku：本机 claude 内置文档把 haiku 列为别名，列入清单（tier 1），未做真实调用。
