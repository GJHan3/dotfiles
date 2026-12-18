# 设计：集成验证团队

负责人：架构（「集成验证」团队）。接口和文件边界只由架构改；要改先在这里改，再通知受影响的人。

## 1. 目标和不做的事

**目标**：一个默认会被提出、批准后常驻的「集成验证」团队，对各隔离团队完成的分支做统一验证。

1. 预设两个专家：`集成负责人`（claude，团队的架构兼组长）和 `验证员`（codex，只跑检查不改代码），写清 6 关流程、规则和边界。
2. 默认提出：领导的第一个隔离团队（git 隔离或 repo 隔离）被用户批准打开时，agent-msg 连带提出「集成验证」团队，走同一个申请流程，由用户批准。
3. 自动登记：隔离团队的组长回复领导（完成汇报）时，agent-msg 给集成验证团队的组长发一条登记通知；没有该团队时改为提醒领导一次。
4. 把“要合并的东西”抽象成一个列表（`WorkItem[]`），给 repo 工作区留接口。
5. 文档和测试。

**不做**：

- 不自动打开任何团队：批准只有用户能做；“默认”指默认会被**提出**。
- 不自动合并、不碰 main、不推送、不改远程；不自动跑测试（由集成团队自己跑）。
- repo 工作区的集成（按项目逐个合并、manifest 分支、Gerrit topic）只定接口和文档说明，代码留到以后：repo 团队完成时目前不发登记。
- 合进 main 后通知其他团队 `git merge main`：这是领导的事，写进文档和集成负责人的说明，不自动发。
- 不改 `CLAUDE.md`（修改建议写进给领导的回复）。

## 2. 关键决定和理由

| 决定 | 理由 |
|---|---|
| 在隔离团队**被批准打开时**连带提出，而不是在领导申请时 | 隔离是用户在申请页上勾的，申请时只是“建议隔离”，批准时才确定；而且守护进程里每个领导同时只有一个申请，申请时再加一个会把原申请顶掉。 |
| 连带的申请带 `companion: true`，守护进程不让领导后来的申请顶掉它，它也只顶掉同一领导之前的 companion | 用户可能还没看到它，领导就申请了下一个团队。改动只在 daemon.mjs 的 propose 处理两行。 |
| 每个领导最多自动提出一次（记在 `integration.json` 的 `offered`） | 用户拒绝了就不再自动提；以后有两条以上分支要合时，完成提醒会建议领导手动提出。 |
| 组长由专家 `集成负责人` 担任，`expert.json` 写 `"architect": true` | 团队规则要求每个新团队恰好一个架构；集成团队的架构就是集成负责人，它的 6 关流程写在 instructions.md 里，比塞进 300 字的 role 完整。领导手动申请名为「集成验证」的团队时，agent-msg 也自动用它代替通用的 `架构`。 |
| 完成的判定：组长用 `reply` 回复自己的领导，且团队有 `@team_worktree` | 简报要求组长全部完成后只回复领导一次。钩在 agent-msg.sh 的 `send` 里，提交成功后调用 `team.mjs done`，失败不影响回复本身。 |
| 去重键 `<团队 id>@<提交号>` | “只发一次”指同一次完成；团队之后有新提交再回复，是新的一次，需要重新验证。 |
| 同一仓库待合的分支少于 2 条时不登记、不提醒 | 用户规则：只有一个分支要合时领导自己合。待合 = 该仓库里有隔离工作树、且分支比基线多出提交的团队（开着的和暂停的都算，集成团队自己除外）。 |
| 登记用 AI中心 的系统通知（notice），集成负责人用 `send_message` type=notice 向领导汇报结论 | 登记不是领导发的问题，没有可回复的编号；通知照常进组长的输入框，排队投递，组长忙时不丢。 |
| 新逻辑放新文件 `integration.mjs`，team.mjs / mcp.mjs 只加几行调用 | 「dotfiles开发」团队也在改 team.mjs、mcp.mjs、docs/agent-msg.md，减少冲突。 |

## 3. 模块划分和文件

| 文件 | 负责人 | 内容 |
|---|---|---|
| `docs/integration-design.md` | 架构 | 本文 |
| `agents/mcp/agent-msg/integration.mjs`（新） | 研发（架构给骨架） | 全部新逻辑：常量、WorkItem、连带提出、完成登记、提醒、状态文件。导入时无副作用。 |
| `agents/experts/集成负责人/{expert.json,instructions.md}`（新） | 研发 | 见 §6 |
| `agents/experts/验证员/{expert.json,instructions.md}`（新） | 研发 | 见 §6 |
| `agents/experts/README.md` | 研发 | 补一句：`集成负责人` 和 `架构`、`组长` 一样是内置角色；`expert.json` 新字段 `architect` |
| `agents/mcp/agent-msg/experts.mjs` | 研发 | `experts()` 每项多一个 `architect: settings.architect === true`。只改这一处。 |
| `agents/mcp/agent-msg/team.mjs` | 研发 | 只加调用，见 §5.3，不搬动已有代码 |
| `agents/mcp/agent-msg/daemon.mjs` | 研发 | propose 处理：白名单加 `companion`；替换规则见 §4.3 |
| `agents/mcp/agent-msg/agent-msg.sh` | 研发 | `PROGRAM_FILES` 加 `integration.mjs`；`send` 末尾加完成钩子，见 §5.4。别的不改 |
| `agents/mcp/agent-msg/mcp.mjs` | 研发 | `propose_team` 的 description 加两句，见 §5.5 |
| `agents/mcp/agent-msg/sidebar.mjs` | 研发 | 只改 `proposals()` 一处：companion 申请排在领导自己的申请后面，见 §4.3 |
| `docs/agent-msg.md` | 研发 | 新增“### 集成验证团队”一节，放在“### 暂停和恢复团队”之前 |
| `.github/workflows/ci.yml` | 研发 | Ubuntu 和 macOS 两处加跑 `tests/integration.sh` |
| `agents/mcp/agent-msg/tests/integration.sh`（新）及 `tests/` 下其他文件 | 测试 | 全部新测试 |

两个人不改同一个文件。研发不改 `tests/`，测试只改 `tests/`。archive.mjs、repo.mjs 不改；需要改先问架构。

## 4. 数据和格式

### 4.1 常量（integration.mjs 导出）

```js
export const INTEGRATION_TEAM = "集成验证";   // 团队名，按它判断“已有同名团队”
export const INTEGRATION_LEAD = "集成负责人"; // 专家名，团队的架构兼组长
export const INTEGRATION_CHECKER = "验证员";  // 专家名，codex
```

### 4.2 WorkItem：要合并的一样东西

```js
/** @typedef {{
 *   kind: "git" | "repo",
 *   team: string,      // 团队名
 *   teamId: string,    // @team_id
 *   root: string,      // git：领导的仓库根；repo：领导的 repo 工作区根
 *   path: string,      // git：团队工作树；repo：团队的 repo 工作区
 *   project: string,   // git：""；repo：项目在工作区里的相对路径，例如 "kernel"
 *   branch: string,    // team/<名>
 *   commit: string,    // 分支头的完整提交号
 *   base: string,      // 合入目标：git 是 main（没有则 master，再没有则仓库根当前分支）；repo 是该项目在 manifest 里的 revision
 *   dirty: boolean | undefined, // 团队工作区有没提交的改动；工作区不在或 git 出错时 undefined（通知里写“未知”）
 * }} WorkItem */
```

一个 git 团队对应一个 WorkItem；一个 repo 团队对应若干个（每个有新提交的项目一个）。集成团队永远按列表处理，不假设“一个仓库一条分支”。

### 4.3 连带的申请（propose → daemon → sidebar）

与 team.mjs `propose()` 发给守护进程的结构相同，多 `companion: true`：

```js
{ action: "propose", tmux, lead: <领导面板>, from: <领导名>, dir: <领导目录>, goal: INTEGRATION_GOAL,
  team: "集成验证", there: [], members, repo: "", dirty: false, shared: false, worktree: "", companion: true }
// members（未经 checkMembers 的原始形状也行，open() 会再查一遍）：
[{ name: "架构", type: "claude", role: <集成负责人 role>, dir, lead: true, architect: true, coordinator: false, expert: "集成负责人" },
 { name: "测试", type: "codex", role: <验证员 role>, dir, lead: false, architect: false, coordinator: false, expert: "验证员" }]
```

`repo: ""` 且无 `workspace`：申请页不出现隔离行，集成团队在领导目录里待命，验证时自己建临时副本。

daemon.mjs propose 的替换规则改为：

```js
const replaced = (other) => other.tmux === tmux && other.lead === lead && Boolean(other.companion) === Boolean(companion);
state.proposals = [...state.proposals.filter((other) => !replaced(other)), proposal];
```

侧边栏列申请卡片时，companion 申请排在其他申请后面（稳定排序，其余顺序不变）：用户点开的第一张应该是领导刚申请、正在等的那个团队，连带的集成团队不急。

### 4.4 状态文件 `<state>/integration.json`

```json
{
  "offered": { "<领导键>": 1766000000000 },
  "handled": { "<团队 id>@<提交号>": { "time": 1766000000000, "result": "registered" } }
}
```

- 领导键：领导面板的 `@leader_id`，没有时用 `<tmux 服务>|<面板>`。
- `result`：`registered`（已发登记）、`reminded`（已提醒领导）、`single`（只有一条，没发）、`paused`（集成团队暂停着，已提醒恢复）。
- 读写用 common.mjs 的 `file()`、`readJson()`；写入先写临时文件再 rename（参考 archive.mjs 的 writeArchive）。超过 30 天的 `handled` 项在写入时丢掉。

### 4.5 登记通知（发给集成团队组长，AI中心 系统通知）

```
[集成登记] 「<团队>」完成了，按集成验证流程处理（一次只跑一套测试，排队）。
团队：<团队>
类型：git
仓库：<root>
团队工作区：<path>
分支：<branch>
提交：<commit>
合入目标：<base>（分叉点 <merge-base 前 12 位>）
未提交改动：无 | 有（先退回给「<团队>」提交）
团队自报（组长给领导的回复，前 1500 字）：
<text>
现在等待集成的全部分支（含本条）：
- 「A」 team/A @ <12 位>（<root>）
- 「B」 team/B @ <12 位>（<root>）
结论用 send_message type=notice 发给领导 <领导名>，不要回复这条通知。
```

同时给领导一条通知：`「<团队>」的分支 <branch> @ <12 位> 已登记给集成验证团队；合并前等它的结论。`

### 4.6 提醒领导（没有集成团队时）

- 团队不存在：`同一仓库现在有 N 条分支等待合并（列表）。建议用 propose_team 提出「集成验证」团队（team="集成验证"，members=[{expert:"验证员"}]），由用户批准；或者你自己按 docs/agent-msg.md 的集成流程合并。`
- 团队暂停着（archive 里有同一领导的「集成验证」且 paused）：`……「集成验证」团队暂停着，请用户在 AI中心恢复它，恢复后把下面的分支交给它。`

## 5. 接口

### 5.1 integration.mjs 导出

```js
// 领导面板 → 领导键（@leader_id 或 "<server>|<pane>"）
export async function leaderKey(server, leader): Promise<string>

// 名为 team 的新团队，由哪个专家担任架构："集成验证" → INTEGRATION_LEAD，否则 "架构"
export function architectFor(team): string

// 这个领导有没有「集成验证」团队：open 返回组长 { pane, name }，paused 返回 true
export async function findIntegrationTeam(leader, key): Promise<{ open?: { pane, name }, paused?: boolean }>

// 隔离团队被批准打开后调用。满足条件就连带提出，返回追加给领导的一句话，否则 ""。
// 条件：isolated；team 不是 INTEGRATION_TEAM；该领导没有开着/暂停的集成团队；没有它的 companion 申请；offered 里没有该领导。
export async function offerIntegration({ server, leader, from, dir, team, isolated }): Promise<string>

// 一个团队的 WorkItem 列表。git：一项；repo：目前返回 []（TODO，见 §7）
export async function itemsOf({ teamId, team, spec }): Promise<WorkItem[]>

// 某仓库现在等待集成的全部 WorkItem：开着的面板和 archive 里有 @team_worktree 且 root 相同、kind 相同的团队，
// 分支比 base 多出提交（git rev-list --count base..branch > 0），排除 INTEGRATION_TEAM。按 teamId 去重。
export async function pendingItems(root, kind): Promise<WorkItem[]>

// 组长回复了领导之后调用（team.mjs done）。按 §4.4–4.6 登记或提醒；同一个去重键只处理一次。
// report：组长回复的正文。tell：team.mjs 的 tell，用它发通知，保持消息格式一致。返回 result 字符串，便于测试。
export async function onTeamDone({ server, pane, report, tell }): Promise<string>
```

git 命令用 `execFile("git", ["-C", dir, ...])`，超时 20 秒；本机 git 较旧，不要用 `merge-tree --write-tree`、`switch` 等新命令。

### 5.2 experts.mjs

`experts()` 的每项加 `architect: settings.architect === true`。

### 5.3 team.mjs（只加这些）

1. `import { INTEGRATION_LEAD, architectFor, offerIntegration, onTeamDone } from "./integration.mjs";`
2. `checkMembers` 里 `architect:` 改为 `known?.name === ARCHITECT || Boolean(known?.architect)`；第 137 行允许内置角色改类型的判断不变。
3. `propose()`：拒绝领导自己列出的成员时，`BUILT_IN.includes(...)` 之外也拒绝 `INTEGRATION_LEAD`；`roles` 里 `{ expert: ARCHITECT }` 改为 `{ expert: architectFor(team) }`。
4. `launch()`（git 隔离和 repo 隔离同步完都走它）：在给领导的那条 `tell` 之前，若 `made.length && !there.length`，调用 `offerIntegration({ server, leader, from, dir: proposal.dir, team, isolated: true })`，返回的话拼进那条通知末尾。调用包在 `.catch(() => "")` 里：连带提出失败不能影响团队打开。只有这一个调用点。
5. 新动作 `done <pane>`：读 stdin 作为 report，调用 `onTeamDone({ server, pane, report, tell })`，打印返回值。加进 `actions`。

### 5.4 agent-msg.sh（只加这些）

1. `PROGRAM_FILES` 加 `integration.mjs`。
2. `send()` 末尾、本地提交成功之后（remote 分支不加）：

```bash
  if [[ "$type" == reply && "$(show "$SELF" '#{@team_lead}')" == 1 && "$target" == "$(show "$SELF" '#{@agent_lead}')" && -n "$(show "$SELF" '#{@team_worktree}')" ]]; then
    printf '%s' "$text" | AGENT_MSG_TMUX=$SERVER node "${PROGRAM_DIR}/team.mjs" done "$SELF" >/dev/null 2>&1 || true
  fi
```

`done` 不在 `team` 子命令的 case 里（那是侧边栏专用），只由 send 调用。

### 5.5 mcp.mjs

`propose_team` 的 description 末尾加：
`When two or more isolated teams' branches in the same repository wait to be merged, propose the team 集成验证 with members [{expert: "验证员"}]: agent-msg makes 集成负责人 its architect, and it verifies and test-merges the branches and reports to you; you and the user merge. With only one branch, merge it yourself. agent-msg proposes it by itself once, with your first isolated team.`

## 6. 专家内容

`集成负责人/expert.json`：`{"type":"claude","architect":true,"access":"auto","description":"集成验证团队的负责人：登记各团队完成的分支，单独验收、预测冲突、在临时 integration 分支上合并后再测，向领导汇报能不能合","role":"集成负责人：按 6 关流程验证各团队完成的分支，只解决合并冲突，不改功能，不碰 main、不推送，结论报给领导"}`

`验证员/expert.json`：`{"type":"codex","access":"auto","description":"集成验证团队的验证员：在干净副本里跑全套测试，失败自动重跑 3 次并分类，只报结果不改代码","role":"验证员：按集成负责人的安排在指定副本里跑检查，失败重跑 3 次分偶发和真问题，贴每项最后一行输出；不改代码、不提交"}`

`集成负责人/instructions.md` 必须写清：

1. 登记来源：AI中心 的 `[集成登记]` 通知，或领导手动发来的分支；维护一张待办表（团队、仓库、分支、提交、状态），一次只处理一条，多条排队。
2. 6 关：登记 → 收件检查（团队工作区干净且已提交；`git merge-base` 看基于哪个 main；和其他待合分支有没有都新增同名文件，例如 `docs/design.md`）→ 单独验收（`git worktree add --detach <临时目录> <提交>`，在里面让验证员跑项目全套测试，用完 `git worktree remove --force`）→ 冲突预测（旧版 git 写法 `git merge-tree $(git merge-base A B) A B`，和 main、和其他待合分支两两试合，列出冲突文件）→ 合并验证（`git worktree add -b integration/<日期-序号> <临时目录> <base>`，按顺序合进来，冲突自己解决、两边改动都保留，合完再跑全套测试）→ 汇报。
3. 汇报给领导（send_message type=notice，to=领导名）：合并顺序、每处冲突怎么解决、每项测试最后一行实际输出、偶发失败清单、结论“可以合（integration 分支名和提交号）”或“退回给谁、为什么”。
4. 规则：一次只跑一套测试；失败自动重跑 3 次（3 次都过记“偶发”并建议修测试，每次都挂是“真问题”退回原团队）；功能 bug 不自己改；只解决冲突；不碰 main、不推送、不改远程、不删团队分支；临时目录和 integration 分支是自己建的，汇报后保留 integration 分支供用户合并，临时目录删掉；合并由用户决定，用户确认后由领导把 main 快进到验证过的提交，并通知还在做的团队 `git merge main`（提醒领导做，不自己通知）。
5. 只有一条分支要合时，告诉领导它自己合即可。
6. repo 工作区（以后）：WorkItem 按项目给出，各项目合入目标是 manifest 里的 revision；在自己的 repo 工作区里按项目逐个合并，最后统一验证（Buildroot 编译很重，是否每合一个都编译由用户定），汇报建议的 Gerrit topic，由用户上传。
7. 收到 `[集成登记]` 但同时在做别的：回复不需要，只把它加进待办表，当前这条做完再处理。

`验证员/instructions.md`：只在负责人指定的目录里跑负责人指定的命令；不改文件、不提交、不切分支；失败的命令自动重跑 3 次再分类；汇报每项命令、退出码、最后一行实际输出、偶发还是真问题；同一时间只跑一套测试；测试会开私有 tmux 的，不要动用户已有的 tmux 会话、不要执行 `agent-msg stop`。

## 6.1 验收、汇报和用户决定（用户定的流程）

- **集成团队的结论就是验收。** 登记分支的领导不再重复验证，只做三件事：看结论里有没有被放宽的测试断言、把结果汇报给用户、问用户能否合进 main。
- **合进 main 必须有用户对这一条分支的明确同意**；领导不能因为“已通过”就自己合，集成团队更不能。用户同意后由领导把 main 快进到验证过的 integration 提交，并通知还在做的团队 `git merge main`。
- **每一轮汇报的固定内容**（写在集成负责人的说明里）：合并的分支和提交；冲突怎么解决（含合并后才暴露的语义冲突）；改动过的测试及“有没有放宽断言”的一句话说明；每套测试最后一行（验证员跑，注明跑在哪个提交）；没解决的问题；需要用户另外决定的事项；结论。领导据此直接转述给用户，不复验。
- **必须由用户另外决定、集成团队不能凭结论放进 main 的改动**：改用户机器上真实配置的（如写 `~/.codex/config.toml`）、删除或迁移用户数据的、需要推送到远端的。汇报时单独列出。
- **冲突和适配的提交**：解决冲突不受组员文件边界的限制，由集成负责人提交；验证员做测试适配时只交补丁，由负责人提交。integration 分支是集成团队自己的产物，组员不必为它另外请求用户同意。（来自 §9 的第 3、4 条）
- **在哪里做**：integration 工作区放在各团队工作区旁边（`~/.local/state/agent-msg/worktrees/<仓库>-<哈希>/integration`），组员都能访问；验证员每次在指定提交的 detached 副本里跑测试，用完删除。需要真实 agent 的测试（`real-agents.sh`）在两个 CLI 都已信任的团队工作区里运行副本中的脚本，不接受信任框。（来自 §9 的第 5、9 条）
- **只合登记的提交**：分支头可能已经前进到还没做完的改动，只合领导登记的那个提交。

## 7. repo 工作区（预留）

- `itemsOf` 对 `kind === "repo"` 的团队目前返回 `[]`，`onTeamDone` 因此对 repo 团队不登记、不提醒（结果 `"repo-todo"`），并在代码里留 TODO 指向本节。
- 以后的实现：在团队的 repo 工作区里 `repo forall -c 'git rev-list --count $REPO_RREV..HEAD'`，有新提交的项目各出一个 WorkItem（`project` = `$REPO_PATH`，`base` = `$REPO_RREV`）；登记通知按项目列出；集成负责人在自己的 repo 工作区里按项目逐个合并。
- 连带提出对 repo 隔离已经生效（§5.3 第 4 条）。

## 7.1 实现时的增补（架构已确认）

- integration.mjs 另导出 `INTEGRATION_GOAL`（§4.3 的 goal）。
- `offerIntegration` 另外跳过：领导已手动提交了 team=集成验证 的申请；本机没有 `集成负责人` 或 `验证员` 专家。
- `onTeamDone`：团队自己的分支没有比 base 多出提交时返回 `skipped`，不记 `handled`（以后有新提交再处理）。
- §4.6 暂停时的提醒把分支列表放在前面，句子是“恢复后把上面的分支交给它”。

## 7.2 审查后的修正（架构已确认）

1. 认集成团队按组长的 `@agent_expert === INTEGRATION_LEAD`（archive 里看成员的 `expert`），不按团队名：第二个领导的集成团队会被改名为「集成验证-2」。手动申请时 `architectFor` 仍按名字判断。
2. 登记/提醒的 `tell` 返回 `status === "failed"` 时不记 `handled`、不给领导发“已登记”，返回 `"failed"`，下次组长回复时重试。
3. `integration.json` 的临时文件名带进程号（`integration.json.<pid>.tmp`），并发写不互相覆盖临时文件；并发时偶尔重复发一次登记可以接受。
4. 侧边栏可以把集成负责人改成 codex：team.mjs `checkMembers` 里允许改类型的判断，对 `known?.architect` 的专家也成立。
5. `dirty` 未知时通知写“未知”。

## 8. 完成标准

全部通过，且 `git diff --check` 无输出：

- `./bootstrap/tests/syntax.sh`
- `agents/mcp/agent-msg/tests/` 下的 `test.sh`、`sidebar.sh`、`team.sh`、`restore.sh`、`repo.sh`、新增的 `integration.sh`

`integration.sh` 至少覆盖（私有 tmux、假 agent、临时 git 仓库，`AGENT_MSG_STATE_DIR`、`XDG_CONFIG_HOME` 用临时目录）：

1. `agent-msg experts` 列出 `集成负责人`（claude）和 `验证员`（codex），两者都能被打开（instructions 被加载）。
2. 第一个 git 隔离团队被打开后，队列里出现「集成验证」的 companion 申请，成员是 集成负责人（架构、组长、claude）+ 验证员（codex）；领导随后再申请别的团队，companion 申请还在。
3. 已有「集成验证」团队（开着或暂停）、或该领导已提出过一次时，第二个隔离团队打开不再提出。
4. 领导手动申请 team=集成验证、members=[{expert:"验证员"}] 时，架构是 集成负责人。
5. 同一仓库两个隔离团队都有提交：组长回复领导后，集成团队组长收到 `[集成登记]`，列出两条分支；同一组长再回复一次（提交没变）不再发。
6. 没有集成团队时，同样情况下领导收到一次提醒，再回复不再提醒。
7. 只有一个隔离团队有提交时，组长回复后集成团队和领导都不收到登记或提醒。
8. 非组长的回复、组长回复非领导、没有隔离的团队的组长回复，都不触发。

## 9. 第一次真实使用的记录（2026-12-18，#391）

集成验证团队的代码还没进 main，所以这次由本团队按 6 关流程手动执行：integration/20261218-1038，从 main e99562a（投递修复合入后）起，依次合入 team/dotfiles开发 66b43e9、team/集成验证 2144593，再合入前进后的 main 74d843d。

### 哪里不顺

1. **冲突预测用 merge-tree 不好读**：本机 git 2.34 的 `git merge-tree <base> A B` 把冲突标记写成 diff 里的 `+<<<<<<<`，按文件数冲突要自己解析，第一次就数错了（报 0 处）。改用“在临时 detached 工作树里 `git merge --no-commit`，看 `git diff --name-only --diff-filter=U`，再 `git merge --abort`”，结果准确、也一样不碰任何分支。建议说明里把这个做法写成首选。
2. **两两试合会漏掉语义冲突**：test.sh 的冲突（main 让 test.sh 从复制出来的程序运行，dotfiles开发 在里面跑 roles.sh，靠 `../../experts` 找内置专家）没有文本冲突，只有在合并后跑全套才暴露。这正说明第 5 关“合完再测”不可省。
3. **角色和文件边界打架**：说明里“只解决冲突，不改功能”，但冲突和适配落在 tests/ 下（fake-agent.mjs、team.sh、repo.sh、test.sh、screen.mjs），而团队规则是“测试只改 tests/、研发只改实现”。这次由集成负责人直接解决文本冲突，测试成员做补丁、由负责人提交。建议在集成负责人说明里写明：合并冲突的解决不受成员的文件边界限制，由负责人提交。
4. **验证员不能在 integration 分支提交**：它的简报写着“只在团队分支上提交”，于是停下来问用户。integration 分支是集成团队自己的产物，简报应把它列为允许提交的分支（或者约定验证员只交补丁，由负责人提交）。
5. **real-agents.sh 需要已信任的目录**：临时副本所在目录两个 CLI 都没信任过，验证员停下。做法：在团队自己的工作区（两边都已信任）里运行副本中的脚本，程序取自脚本所在副本。应写进验证员说明。
6. **“适配新界面”不只是改代码**：新界面的规则（emoji 只能在 ICONS 表里，连注释也不行；并排按钮的对齐例外写在 tests/screen.mjs 里）只有跑测试才发现，前后多了两轮。适配前应先读 docs/sidebar-design.md 和 tests/screen.mjs、tests/markdown.mjs 的规则。
7. **基线在验证中途前进**：main 在这一轮里前进了两次（投递修复、界面重设计）。合并 main 本身很快，但每次都要重跑全套。建议：一轮验证开始后，main 的更新攒到这一轮结束再合，除非领导要求。
8. **一次只跑一套测试很慢**：全套 11 项 + real-agents.sh 串行一轮要很久，单个失败的 3 次重跑占了大头。可以考虑：先跑和改动有关的测试，全部改完后再串行跑一次完整全套。
9. **工作区位置没规定**：integration 分支需要一个能合并的工作树，设计只写了“临时目录”。这次放在团队工作树旁边（`…/worktrees/dotfiles-cce5443e/integration`），这样组员都能访问，验收则另建 detached 副本。应写进说明。

## 10. 测试锁：同一台机器同时只跑一套测试

领导在 #574 定的小任务：以前只靠 `ps`/`pgrep` 看有没有别的测试在跑，漏掉过正在跑的 `repo-cancel.sh`，两套测试短暂重叠。现在加一个锁，`agents/mcp/agent-msg/tests/*.sh` 开头都用它排队。

### 10.1 文件和分工

| 文件 | 负责人 | 内容 |
|---|---|---|
| `agents/mcp/agent-msg/tests/test-lock.bash`（新） | 测试 | 公共函数，只定义函数，被 source 时不做任何事 |
| `agents/mcp/agent-msg/tests/test-lock.sh`（新） | 测试 | 锁本身的测试 |
| `agents/mcp/agent-msg/tests/*.sh`（全部 19 个，含 real-agents.sh） | 测试 | 开头两行：source 并调用 `test_lock` |
| `.github/workflows/ci.yml` | 研发 | Ubuntu、macOS 两处加跑 `test-lock.sh`，顺带补上漏掉的 `background.sh` |
| `docs/agent-msg.md` | 研发 | “测试由测试成员跑”那条（现在写着“没有锁，用 ps”）改成用锁；说明锁目录、等待提示、超时、怎么手动清 |
| `docs/integration-design.md`、`agents/experts/验证员/instructions.md`、`agents/experts/集成负责人/instructions.md` | 架构 | 本节；说明里改成“靠锁排队，不靠 ps” |

### 10.2 接口

```bash
# 在 tests/*.sh 里，紧跟在 set -euo pipefail 和 PROGRAM_DIR 之后、建私有 tmux 之前：
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock
```

`test_lock`（无参数）：

- **锁目录**：`${AGENT_MSG_TEST_LOCK_DIR:-${TMPDIR:-/tmp}/agent-msg-test-lock-$(id -u)}`（`TMPDIR` 去掉结尾的 `/`）。用 `mkdir` 原子创建；创建成功的进程持有锁。目录里写 `owner` 文件，一行：`<pid> <开始时间> <脚本名>`，开始时间取 `ps -o lstart= -p <pid>`（macOS 和 Linux 都有），用来防 pid 被复用。先写 `owner.tmp` 再 `mv`。
- **持有者**：`$$`，即顶层测试脚本自己的进程。不用 trap 释放（各脚本已有自己的 `trap cleanup EXIT`，不要覆盖它）：持有者进程退出后锁就算过期，下一个等待者清掉它。也提供 `test_unlock`，只在持有者自己调用时删除锁目录，测试里用。
- **过期**：`owner` 里的 pid 不在（`kill -0` 失败），或在但 `lstart` 对不上，就认定过期：先把锁目录 `mv` 成 `<锁目录>.stale.<自己的 pid>` 再删（避免两个等待者同时删掉对方刚建的锁），然后重试 `mkdir`。锁目录在、`owner` 还没写出来且目录已存在超过 10 秒，也算过期（持有者在 mkdir 和写 owner 之间死掉）。
- **可重入**：拿到锁后 `export AGENT_MSG_TEST_LOCK_HOLDER="<锁目录>|<pid>"`。`test_lock` 开头若这个变量的锁目录和当前一样、pid 和 `owner` 里的一样且仍在运行，直接返回（test.sh 调 sidebar.sh、roles.sh、prompts.sh、waiting.sh 时，子脚本继承这个变量）。
- **等待**：每秒试一次；开始等待时和之后每 30 秒向 stderr 打印一行：`test lock: waiting for <脚本名> (pid <pid>) since <开始时间>, <已等秒数>s`。超过 `${AGENT_MSG_TEST_LOCK_TIMEOUT:-2400}` 秒报错退出（返回 1，打印占用者），调用处 `set -e` 会让脚本退出。
- **兼容**：macOS 系统 Bash 3.2：不用关联数组、`mapfile`、`flock`、`${var,,}`、`$EPOCHSECONDS`；时间用 `date +%s`。
- **私有 tmux 不受影响**：锁只是一个目录，和 tmux 无关。

### 10.3 完成标准

`test-lock.sh`（它自己也先 `test_lock`，内部用另一个 `AGENT_MSG_TEST_LOCK_DIR` 做实验，不会和外层的锁互相影响）至少测：

1. 两个脚本并发：第二个等待，打印出占用者，第一个结束后第二个拿到锁；
2. 持有者被 `kill -9` 后，等待者认定锁过期并拿到锁；
3. pid 还在但 `lstart` 不同（模拟 pid 复用，手写 owner 即可），算过期；
4. 可重入：持有者启动的子脚本（继承 `AGENT_MSG_TEST_LOCK_HOLDER`）不等待；不相干的进程即使设了别的目录的 HOLDER 也照常等待；
5. 超时：`AGENT_MSG_TEST_LOCK_TIMEOUT=2` 时等待者报错退出，退出码非 0；
6. 只有 `owner` 还没写出的锁目录在 10 秒后算过期。

另外：`./bootstrap/tests/syntax.sh` 通过；全套测试一次一个照常全过；在两个终端同时启动 `sidebar.sh` 和 `test.sh`，第二个会等。

## 11. 测试锁调度：排队、插队、优先级、并行、状态

领导在 #714、#715 定的任务。§10 的锁只保证互斥，不管顺序：投递修复的全套（25–40 分钟）占着锁时，repo隔离的 repo.sh（几分钟）干等了 13 分钟，而且只能翻进程才知道谁占着锁。“一次只跑一套”也从来没有拿数据证明过。这一节先量，再按数据定并发数，最后加轻量调度。

### 11.1 第一步：量并发容忍度（测试成员，先做）

- **测哪些**：team.sh、sidebar.sh、restore.sh、test.sh。
  - 单独各跑 3 次，作为基线；
  - 6 对两两同时跑，每对 3 次；
  - 再加一组 3 个同时跑（team + sidebar + restore），3 次。
- **不影响别人**：每一轮（一次单跑、一对或一组）先用**真实的锁**排队，拿到后，组内每个脚本各用自己的私有 `AGENT_MSG_TEST_LOCK_DIR` 同时启动，跑完就释放。每轮只占锁几分钟，别的团队在轮与轮之间能拿到锁；旧版的 40 分钟超时不会被我们拖爆。开始前先看 `ps` 和锁目录的 owner，不在 投递修复、repo隔离 正在跑全套时插进去。
- **记录**：每次各脚本的退出码、耗时、失败时的最后 20 行。用中位数算耗时增幅：同时跑 ÷ 单独跑。
- **结论写进本节 11.6**，研发不用等：
  - 2 个 heavy 同时跑，6 对共 18 次全部通过，耗时增幅可以接受（≤1.5 倍）：`AGENT_MSG_TEST_SLOTS` 默认 2；
  - 否则默认 1。
  - 失败的组合和原因要写清楚：是测试本身的问题，还是真受了负载影响。

### 11.2 文件和分工

| 文件 | 负责人 | 内容 |
|---|---|---|
| `agents/mcp/agent-msg/test-queue.mjs`（新） | 研发 | 调度策略、耗时记录、状态输出；Node，无依赖 |
| `agents/mcp/agent-msg/tests/test-lock.bash` | 研发（这次从测试成员手里转过来，因为它是调度的实现） | 在原来的互斥前面接上排队、light/heavy、slots、`test_lock_done` |
| `agents/mcp/agent-msg/agent-msg.sh` | 研发 | 新命令 `agent-msg tests [--json]` |
| `agents/mcp/agent-msg/team.mjs` | 研发 | 简报里“负责测试”那句：去掉 ps，改成锁自动排队，最终全套设 `AGENT_MSG_TEST_PRIORITY=final` |
| `docs/agent-msg.md`、`.github/workflows/ci.yml` | 研发 | 测试一节；CI 如需新入口 |
| `agents/mcp/agent-msg/tests/test-lock.sh`、`tests/test-lock-v1.bash`（新，§10 版原样拷贝，只给兼容测试用）、其余 `tests/*.sh` 入口 | 测试 | 11.5 的测试；各入口结尾加 `test_lock_done`；测试锁测试自己声明 `light`；11.1 的测量 |
| `docs/integration-design.md`、`agents/experts/验证员/`、`集成负责人/` 说明 | 架构 | 本节；说明里写最终全套设 final |

### 11.3 接口

**入口脚本**（和 §10 一样，只多两处）：

```bash
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock            # heavy（默认）；test-lock.sh 写 test_lock light
...
test_lock_done       # 最后一行“... tests passed”之前；只记录成功的耗时
echo "agent-msg team tests passed"
```

**底层互斥（向后兼容，重要）**：
- 第 1 个 heavy 名额就是原来的锁目录 `D=${AGENT_MSG_TEST_LOCK_DIR:-${TMPDIR:-/tmp}/agent-msg-test-lock-<uid>}`，owner 格式 `<pid> <lstart> <脚本名>` 不变，过期判断和回收也和 §10 一样。
- 第 k 个名额（k≥2）是 `D.slot<k>`，格式相同。
- 旧版只认 `D`：旧版持有 `D` 时，新版最多再占 `D.slot2…`，同时跑的总数仍不超过 slots；新版持有 `D` 时，旧版等。
- slots=1 时和 §10 完全一样。
- **新文件都不放进 `D` 里面**：旧版回收过期锁时，见到 owner 以外的文件就拒绝回收。队列放在旁边的 `D.queue/`。

**队列 `D.queue/`**（目录 700）：
- `w-<pid>.json`：等待者，`{"pid","start","script","workspace","priority","enqueued","estimate"}`；
- `r-<pid>.json`：正在跑的，heavy 和 light 都写，`{"pid","start","script","workspace","kind","slot","began","estimate"}`；
- 各字段的意思：
  - `workspace` 取脚本所在 git 工作区的顶层目录；
  - `start` 取 `ps -o lstart=`；
  - 时间都是 epoch 秒。
- 写文件时先写 tmp，再 rename。任何人读到 pid 不在、或 lstart 对不上的文件，就删掉它。

**`test-queue.mjs` 子命令**（test-lock.bash 和 `agent-msg tests` 调用）：

```
node test-queue.mjs enqueue  --dir D --pid P --start S --script N --workspace W --priority final|normal --durations F
node test-queue.mjs turn     --dir D --pid P     # 清理死条目；P 排第一（且有空名额）时退出 0，否则退出 1；
                                                 # stdout 一行：position 2 of 3, ahead: team.sh (pid 123), about 4m
node test-queue.mjs running  --dir D --pid P --start S --script N --workspace W --kind heavy|light --slot K --durations F
                                                 # 写 r-P.json，删 w-P.json
node test-queue.mjs leave    --dir D --pid P     # 超时或出错时删 w-P.json
node test-queue.mjs record   --durations F --script N --seconds S
node test-queue.mjs status   [--dir D] [--durations F] [--json]
```

- **排序规则**（`turn` 里实现，纯函数，导出供测试）：
  1. `final` 在 `normal` 前；
  2. 同级里，“超期”的在前，按入队时间排（领号），同时入队按 pid 排。超期指等待时间 ≥ min(3 × estimate, 900 秒)；
  3. 其余的按 estimate 从短到长，相同时按入队时间。
- **estimate**：
  - 取 durations 里该脚本最近 5 次的中位数；
  - 没有数据的按 300 秒（“中等”）。
- **durations 文件**：
  - 位置是 `F=${AGENT_MSG_TEST_DURATIONS:-$HOME/.local/state/agent-msg/test-durations.json}`；
  - 格式 `{"team.sh":[412,398,...]}`，每个脚本只留最近 5 次，覆盖式写（tmp+rename）；
  - 写的时候用 `mkdir F.lock` 防止并发写，锁超过 10 秒算过期；
  - test_lock 第一次被调用时就把 F 解析成绝对路径并 export，因为测试之后会改 HOME，test.sh 调的子测试也得写到同一个文件。
- **status 输出**（纯文本，`--json` 时同样的内容输出成 JSON）：
  - 正在跑的：脚本名、工作区、heavy 或 light、占的名额、已跑多久、预计还要多久；
  - 旧版持有者没有 r- 文件，就从 owner 读，工作区写“?（旧版）”；
  - 队伍：按排序列出每个等待者，含脚本名、工作区、优先级、已等多久、第几位、预计多久后开始（前面的剩余时间加起来，跑满 slots 的按并行算，粗估即可）；
  - 最近耗时：各脚本最近 5 次和中位数。
- **`agent-msg tests [--json]`**：`exec node "$PROGRAM_DIR/test-queue.mjs" status "$@"`。test-queue.mjs 不进 PROGRAM_FILES，远端不需要。

**`test_lock [light]` 的流程**：

1. 可重入：继承的 `AGENT_MSG_TEST_LOCK_HOLDER` 指向一个活着的持有者时，直接返回，不排队，不写 r-。
2. **light**：
   - 不碰任何名额，也不排队；
   - 写 r-（kind=light），就开始跑；
   - export HOLDER，让它启动的子测试也直接跑。
3. **heavy**：
   1. `enqueue`；
   2. 每秒执行一次 `turn`：
      - 轮到自己时，依次试 `mkdir D`、`D.slot2` … `D.slot<SLOTS>`，第一个成功的就是自己的名额；写 owner，执行 `running`，export HOLDER（`<名额目录>|<pid>`），返回 0；
      - 都没拿到（被旧版或别人抢了）就继续等；
      - 每个名额都按 §10 的规则检查过期和回收。
   3. 等待时：开始时和之后每 30 秒，往 stderr 打印 `test lock: waiting, <turn 输出那一行>`；
   4. 超过 `AGENT_MSG_TEST_LOCK_TIMEOUT`（默认 2400 秒）：`leave`，打印持有者，返回 1。
4. `AGENT_MSG_TEST_PRIORITY`：
   - 取值 final 或 normal，默认 normal；
   - `AGENT_MSG_TEST_SLOTS` 默认值按 11.1 的结论定。
5. `test_lock_done`：用“现在 − 拿到锁的时间”执行 `record`。nested 和 light 的脚本也各记各的。node 出错只打印警告，不让测试失败。
6. 释放：和 §10 一样，不加 trap。进程退出后，名额由下一个等待者回收；r- 和 w- 文件由任何一次 turn 或 status 清掉。
7. Bash 3.2 兼容：互斥只用 mkdir 和 mv；排序和 JSON 交给 node。

**light 和 heavy 的划分**（宁可少放）：
- light：只有 `test-lock.sh`。它的实验全在私有锁目录里，几乎不占 CPU，也不依赖真实 tmux。
- `bootstrap/tests/syntax.sh` 本来就不拿锁，保持不变。
- 其余 `tests/*.sh` 入口都是 heavy，它们都起私有 tmux、依赖时序。`tests/*.mjs` 不是入口，由 test.sh 调用。
- 以后要把别的入口改成 light，先在 11.6 补上同时跑的数据。

### 11.4 不做的事

- 不做守护进程，不用 flock。
- 不改 §10 的锁目录名和 owner 格式。
- 不做 AI中心 里的界面。
- 不保证旧版等待者的顺序：旧版只会反复 mkdir，可能插到队伍前面；但互斥照样成立，等旧版文件都被合并替换掉以后，这个问题就没了。

### 11.5 完成标准

`test-lock.sh` 在私有目录里测（排序规则另外直接对 test-queue.mjs 的纯函数做单元测试）：

1. 3 个以上等待者按预期顺序拿到锁；
2. 短的插队：已知 estimate 短的排到长的前面；
3. 超期的按领号提前（用造好的 enqueued 时间，不用真等 15 分钟）；
4. final 优先于 normal；
5. light 能和 heavy 同时跑，light 之间也能；heavy 之间：slots=1 时独占，slots=2 时第三个等；
6. 持有者被 kill -9 后，队列继续往下走；
7. 等待者被 kill 后，它的 w- 文件被清掉，后面的人往前补；
8. 旧版（`test-lock-v1.bash`）和新版互斥：旧版持有时新版等，新版持有 `D` 时旧版等；
9. durations 只留最近 5 次，中位数正确；
10. `agent-msg tests` 和 `--json` 都能输出持有者、队伍和耗时；
11. §10.3 原有 6 项照旧通过。

另外：
- 研发的文件：syntax.sh 通过，git diff --check 无输出；
- 验证员在最终提交上，用**真实的锁**、`AGENT_MSG_TEST_PRIORITY=final`，跑 syntax.sh、test.sh、test-lock.sh、integration.sh、team.sh、sidebar.sh、restore.sh、repo*.sh，以及其余入口，全部通过。

### 11.6 并发测量结果

（测试成员测完填写）
