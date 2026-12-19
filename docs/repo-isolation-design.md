# 设计：AI中心的 repo 工作区隔离

负责人：架构（「repo隔离」团队）。接口和文件边界只由架构改；要改先在这里改，再通知受影响的人。

## 1. 目标和不做的事

**目标**：领导在 Google repo 管理的多仓库工作区（根目录有 `.repo/`）里组队时，用户可以让团队在**独立的 repo 工作区**里干活：

1. 申请页识别 repo 工作区，隔离行变成 `📦 repo 工作区隔离`，多一行 `镜像`。
2. 用户选一个已下载好的 `repo init --mirror` 镜像；校验它，记住上次的选择。
3. 批准后在后台 `repo init --reference=<镜像>` + `repo sync` + `repo start team/<团队> --all`，侧边栏显示进度、失败原因，可取消。
4. 成员的环境带上 Buildroot 共享下载目录和 ccache，简报里写清 Buildroot 的用法和汇报要求。
5. 暂停/恢复沿用 `@team_worktree`；工作区不在了不自动重新同步。

**不做**：

- 不创建、不同步、不清理镜像；不自动删除团队的工作区（永远不删）。
- 不改用户工程的代码、defconfig、manifest；不 `repo upload`、不 `git push`、不碰 Gerrit。
- 不识别 Buildroot 工程本身：repo 模式一律带上环境变量和简报说明，不用 Buildroot 的工程不受影响。
- 不改单个 git 仓库的 git 隔离行为。
- 不把 `repo` 加进 `bootstrap/tools.tsv`：运行时优先用 PATH 上的 `repo`，没有就用领导工作区自带的启动器 `.repo/repo/repo`（用户既然有 repo 工作区，这个文件一定在）。

## 2. 关键决定和理由

| 决定 | 理由 |
|---|---|
| repo 工作区优先于 git 仓库识别 | repo 工作区里每个项目本身是 git 仓库；在 `<ws>/kernel` 里组队若按 git 隔离只隔离一个项目，其他项目仍共用。 |
| 先同步、再开成员 | 成员先开会在空目录里乱找、乱改领导目录；同步只是等待。批准后立即告诉领导“正在同步，完成后打开成员”。 |
| `repo start team/<团队> --all` | 事先不知道团队会改哪些项目；没 `repo start` 的项目处于 detached HEAD，提交容易在下次 sync 时丢。只开分支不复制文件，代价很小；`repo upload` 只上传有新提交的分支，多开的分支无害。 |
| `repo init --repo-url=<领导>/.repo/repo --no-repo-verify` | repo 工具本身从领导的本地副本取，不访问外网，版本与领导一致；本地副本是用户自己的，不需要再验签。 |
| `repo sync -c --no-tags --no-clone-bundle -j<N> --fail-fast` | `-c` 只取当前分支；`--no-tags`、`--no-clone-bundle` 少走网络；`--reference` 让对象尽量从镜像借用（“本地优先”）。N = min(8, max(2, CPU 数))。 |
| 后台工作进程，不经守护进程 | repo sync 可能几十分钟。`team.mjs open` 只做校验、结算申请、写任务文件，然后 `spawn` 一个 detached 的 `node team.mjs build <id>` 立即返回；侧边栏和守护进程都不等它。守护进程按磁盘更新自动重启时也不会打断它。 |
| 进度放在每个任务一个文件 `<state>/sync/<id>.json` | 只有一个写者（工作进程）；取消时先杀进程再写，避免两个进程同时改一个大 JSON。 |
| Buildroot 变量在成员的 shell 里设默认值 | 成员用交互式 shell 启动，会先读用户的 rc 文件，所以用户自己设的 `BR2_DL_DIR`/`BR2_CCACHE_DIR` 自然沿用；没设才用公共目录。默认值是固定字符串，不拼接用户输入，没有注入问题。 |
| 改动 `agent-msg.sh` 两处一行 | 新模块 `repo.mjs` 要加进 `PROGRAM_FILES`（否则别的机器上 team.mjs 导入失败）；`team` 允许的动作加上 `cancel`。都是单行改动，与其他团队改的 refresh/quit 不重叠。 |

## 3. 模块划分和文件

| 文件 | 负责人 | 内容 |
|---|---|---|
| `agents/mcp/agent-msg/repo.mjs`（新） | 研发（架构给骨架） | repo 工作区的识别、manifest 信息读取、镜像校验、同步命令、任务文件、Buildroot 环境。**导入时无副作用**，供 team.mjs 和 sidebar.mjs 共用。 |
| `agents/mcp/agent-msg/team.mjs` | 研发 | propose 带上 `workspace`；open 在 repo 模式下创建任务并启动工作进程；新动作 `build`、`cancel`；useWorktrees/ensureWorktree/restore 认识 repo 规格；openAgent 加 Buildroot 环境；briefing 的 repo 段落。 |
| `agents/mcp/agent-msg/daemon.mjs` | 研发 | `propose` 处理里把 `workspace` 字段存进申请（白名单加一个字段），别的不改。 |
| `agents/mcp/agent-msg/sidebar.mjs` | 研发 | 只加两个新函数 `repoIsolation()`、`syncRows()`，以及三处调用点（见 §5.4）；不动其他绘制代码。 |
| `agents/mcp/agent-msg/agent-msg.sh` | 研发 | `PROGRAM_FILES` 加 `repo.mjs`；`team` 的 case 加 `cancel`。别的不改。 |
| `agents/mcp/agent-msg/archive.mjs` | 研发 | 预计不用改：`@team_worktree` 原样存成字符串。若要改先问架构。 |
| `docs/agent-msg.md` | 研发 | 新增“repo 工作区隔离”一节；改 git 隔离“局限”那句。 |
| `.github/workflows/ci.yml` | 研发 | 测试写好后，在 Ubuntu 和 macOS 两处加跑 `tests/repo.sh`。 |
| `agents/mcp/agent-msg/tests/repo.sh`（新）及 `tests/` 下其他文件 | 测试 | 本地 repo 测试环境和全部新测试。 |
| `docs/repo-isolation-design.md` | 架构 | 本文。 |

两个人不改同一个文件。研发不改 `tests/`，测试只改 `tests/`。

## 4. 数据和格式

### 4.1 `@team_worktree` 规格

沿用分隔符 `‖`（不是 tab），增加可选的第四段：

```
git 隔离（不变）：<领导仓库根>‖<工作树>‖team/<名>
repo 隔离：        <领导 repo 工作区根>‖<团队工作区根>‖team/<名>‖repo
```

`parseTree(spec)` 返回 `{ root, path, branch, kind }`，`kind` 是 `"repo"` 或 `undefined`（git）。archive.mjs 照旧把整个字符串存进 `teams.json` 的 `worktree`。

### 4.2 申请里的 `workspace`（propose → daemon → sidebar）

领导目录（往上）找到 repo 工作区时，申请的 `repo` 为空字符串（不出现 git 隔离行），并多一个字段：

```js
workspace = {
  root: "/abs/领导工作区根",          // realpath
  url: "ssh://gerrit/manifest",      // .repo/manifests.git 的 remote.origin.url
  branch: "main",                    // branch.default.merge 去掉 refs/heads/
  manifest: "boards/foo.xml",        // .repo/manifest.xml 指向的文件，相对 .repo/manifests 的路径（-m 的值）；旧版符号链接也要保留子目录
  groups: "default,-notdefault",     // manifest.groups，没有为 ""
  localManifests: ["a.xml"],         // .repo/local_manifests/*.xml 的文件名
  problem: "",                        // 读不出时的原因；非空则不能隔离，申请页显示它
}
```

`shared` 的计算改为：有别的团队成员的目录在 `workspace.root`（或 git 仓库根）里面。已有团队加人时 `worktree` 字段照旧给出规格。

### 4.3 sidebar → `team open` 的输入

在现有 `{ team, isolate, members }` 上加 `mirror`：

```json
{ "team": "x", "isolate": true, "mirror": "/abs/镜像 或 空字符串", "members": [...] }
```

`isolate=true` 且申请有 `workspace` 时走 repo 隔离；`mirror` 为空表示不用 `--reference`。team.mjs 用 `checkMirror` 再校验一次，`ok=false` 直接报错（申请保持未结算，用户可改）。

### 4.4 同步任务文件 `<state>/sync/<id>.json`

`id` 就是将来团队的 `@team_id`（randomUUID）。权限 0600，写临时文件再 rename。

```js
{
  id, tmux,                    // tmux = AGENT_MSG_TMUX，侧边栏按它过滤
  team, branch,                // "team/<slug>"
  root, path, mirror,          // 领导工作区根、团队工作区根、镜像（可为 ""）
  log,                         // <path>.sync.log，完整的命令输出
  status: "syncing" | "opening" | "failed" | "canceled",
  step: "init" | "sync" | "start" | "open",
  progress: "45% (9/20)",      // 最近一次从 repo 输出里解析到的，可为 ""
  error: "",                   // failed 时：最后几行有意义的输出，<= 300 字
  pid,                         // 工作进程 pid（进程组长）
  started, updated,            // ms
  open: { proposal, members, there }, // 打开成员需要的全部内容（settle 返回的 proposal、检查过的 members）
}
```

成功打开成员后工作进程删除该文件。失败、取消的文件留着，直到用户在侧边栏点“关闭”。

## 5. 接口

### 5.1 `repo.mjs`（骨架已提交，研发实现）

```js
export const KIND = "repo";
export const workspaceSpec = (root, path, branch) => [root, path, branch, KIND].join("‖");

// dir 往上第一个含 .repo/manifests.git 目录的祖先，realpath；没有返回 ""。同步、只用 fs。
export function findWorkspace(dir): string

// 读 §4.2 的信息。失败不抛，填 problem。
export async function readWorkspace(root): Workspace

// 镜像校验，同步、只用 fs 和 `git config --file`（侧边栏在绘制时调用，要快，可按路径缓存）。
// 依据，按顺序：
//   1. 是目录，且有 .repo/manifests.git/config               否则 "不像 repo 镜像：没有 .repo/manifests.git"
//   2. 该 config 里 repo.mirror = true（repo init --mirror 写的） 否则 "这是普通 repo 工作区，不是 repo init --mirror 建的镜像"
//   3. 镜像根下（.repo 之外，深度 <= 3）至少有一个 *.git 目录    否则 "镜像里还没有项目，先在镜像里 repo sync"
//   4. 镜像的 remote.origin.url 与 url 不同：ok 仍为 true，note 提醒“只有同名项目能借用”
// 通过时 note 为 "" 或第 4 条的提醒。
export function checkMirror(dir, url): { ok: boolean, note: string }

// 团队工作区的位置：<state>/workspaces/<basename(root)>-<sha1(root) 前 8 位>/<slug>，
// slug 规则同 createWorktree；目录已存在就加 -2、-3。用不带 recursive 的 mkdirSync 建出这个空目录来占位
// （EEXIST 就试下一个），所以两个同名团队同时批准也不会拿到同一个目录。调用方在 settle 失败时用 rmdirSync 删掉
// 这个自己刚建的空目录（只删空目录，不算“删除工作区”）。
export function workspacePath(root, team): { path, branch }

// 依次运行 init、复制 local_manifests、sync、start；输出追加到 log；
// onProgress({ step, progress }) 最多每秒一次（换步骤时立即报告一次，可以不受这一秒限制）。任何一步失败 reject(Error(简短原因))。
// repo 不接终端时不输出进度，所以 init 之后允许跑一次 `repo list -p --all` 取项目列表（不带 --all 只列已检出的，这时为空），按已检出的项目数算进度；
// 它的命令和出错信息也要写进 log，失败只是没有进度，不算同步失败。它是本地操作，可以有 60 秒超时；init/sync/start 不设超时。
// repo 命令：PATH 上的 repo，否则 <root>/.repo/repo/repo；都没有 reject("没有 repo 命令…")。
// 子进程 stdin 为 ignore，env 加 GIT_TERMINAL_PROMPT=0，cwd 为 path，不设超时。
export async function syncWorkspace({ workspace, path, branch, mirror, log }, onProgress): void

// 任务文件，§4.4。
export function writeJob(job), loadJob(id), removeJob(id)
export function loadJobs(tmux): Job[]   // 侧边栏用；pid 已不在的 syncing/opening 当作 failed("同步进程已中断")；pid 为 0 且 started 在 5 秒内的当作 syncing（正在启动）

// 成员 shell 里的前缀，见 §6。
export const BUILDROOT_ENV: string
```

`repo init` 的完整参数：

```
repo init -u <url> -b <branch> -m <manifest> [-g <groups>] [--reference=<mirror>]
          [--repo-url=<root>/.repo/repo --no-repo-verify [--repo-rev=<.repo/repo 当前分支>]]
```

`.repo/repo` 不存在时省略 `--repo-url` 一组。之后把领导的 `.repo/local_manifests/*.xml` 复制到新工作区的 `.repo/local_manifests/`，再 `repo sync -c --no-tags --no-clone-bundle --fail-fast -j<N>`，再 `repo start <branch> --all`。

### 5.2 `team.mjs`

- `propose`：先 `findWorkspace(dir)`；找到就 `readWorkspace`，`repo = ""`，`shared` 按 §4.2 算；没找到走原来的 git 逻辑。请求里多传 `workspace`。
- `open`：现有顺序不变。repo 模式（`input.isolate && proposal 有 workspace && 新团队`）时：
  1. `checkMirror`（若给了 mirror）；`workspacePath` 算路径；
  2. `settle` 申请；
  3. 生成 id，写任务文件（status=syncing, step=init, pid=0）；
  4. `spawn(process.execPath, [team.mjs, "build", id], { detached: true, stdio: "ignore", env: process.env }).unref()`，**立即**把 `child.pid` 写进任务（detached 的子进程是自己进程组的组长，pgid = child.pid）。任务里的 pid 永远只会是 0 或工作进程，绝不会是 open 自己的 pid；工作进程不用写 pid、open 也不用等它（工作进程写进度时带上的 process.pid 与 child.pid 相同，允许）；
  5. 告诉领导：已批准，正在同步 `<path>`（镜像 X / 没选镜像会更慢），同步完自动打开成员；用户可在侧边栏取消；然后返回。
  给已有 repo 团队加人：用保存的规格，不再同步，直接打开（和 git 隔离一样）。
- `build <id>`（只由 open 启动，不进 agent-msg.sh 的允许列表）：`syncWorkspace`，进度写任务文件；成功后 status=opening，用 `useWorktrees` 的同一套映射（成员目录对应到团队工作区里的同一子目录，不存在就用工作区根）给**目录在领导工作区里的**成员设 `worktree = workspaceSpec(...)`（用户把某个成员的目录改到工作区外时，它照旧在那个目录里、不带 Buildroot 环境，与 git 隔离对仓库外成员的处理一致），调用 open 里“settle 之后”的同一段代码打开成员、`saveTeams`、通知领导，删除任务文件。失败：status=failed、error=原因，通知领导“同步失败：原因，日志在 <log>，工作区留在 <path>，没有打开任何成员”。SIGTERM：杀掉自己的进程组后退出。
  → 研发把 open 里 settle 之后的部分抽成一个函数 `launch(proposal, members, there, made)` 两处共用，git 隔离的行为不能变。
- `cancel <id>`（sidebar 调用，经 agent-msg.sh）：pid 为 0 → 报错“同步正在启动，请稍后再取消”；任务 syncing → `process.kill(-pid, "SIGTERM")`，最多等 3 秒，status=canceled，通知领导“用户取消了同步，工作区留在 <path>，可手动删除”；任务已是 failed/canceled → 删除任务文件；opening → 报错“正在打开成员，不能取消”。
- `parseTree` 返回 `kind`；`ensureWorktree` 遇到 `kind === "repo"` 什么都不做（不自动 sync）。
- `restore`：成员目录不在时回退到 `parseTree(...).root`（已是现状）。repo 规格的工作区不在时：领导的通知里加一句“团队的 repo 工作区 <path> 不在了，成员暂时回到你的目录；需要隔离就重新组队”，成员的恢复说明里加一句“工作区不在了，先不要改文件，等组长安排”；没有原对话、要重新给简报的成员，简报里不能再出现“你们在独立的 repo 工作区里工作”那一段（用去掉 worktree 的副本生成简报，pane 选项仍保留原规格）。
- `openAgent`：成员的 `worktree` 是 repo 规格时，把 `BUILDROOT_ENV` 放在启动命令最前面（`${BUILDROOT_ENV} ${start}; exec "$0" -i`）。恢复时同样生效。
- `briefing`：repo 规格时用 §7 的文字替换 git 那一段。
- 打开成员后给领导的名单里，repo 模式写“团队在独立的 repo 工作区 <path>，每个项目都开了分支 team/<名>，不会动你的工作区”。

### 5.3 `daemon.mjs`

`propose` 处理：解构和存储的字段里加 `workspace`。其他不变。

### 5.4 `sidebar.mjs`（只加这些）

新函数：

- `repoIsolation(proposal, draft, width)`：返回申请页的行。
  - 已有团队（`proposal.worktree`）：`📦 repo 工作区 team/x`，不可改。
  - `workspace.problem`：一行 bad 文字“读不出 repo 工作区：原因”，不能隔离。
  - 否则：开关行 `📦 repo 工作区隔离`（按钮文字同 git 隔离：` 隔离 ` / ` ✓ 已隔离 `）；说明行：开着时“团队在独立的 repo 工作区里，按领导工作区的 manifest（<url> <branch> <manifest>）同步，每个项目开分支 team/<名>；同步完才打开成员。”关着时同 git 隔离的“共用目录”说明。
  - 开着时多一行 `镜像 <路径或“未选择”>`，右侧按钮 ` 选择 `（没选时）/ ` 不用镜像 `（选了时）。点行或“选择”：调用现有 `browse()`，传一个对象 `{ name: "repo 镜像", dir: 起点 }`，选完从这个对象读回 `dir` 存到 `draft.mirror`，并 `saveSettings({ repoMirrors: { ...旧值, [workspace.url]: dir }, repoMirror: dir })`（仅当校验 ok）。
  - 镜像下面一行说明：`checkMirror` 的 note；没选时 dim 提示“没选镜像：从服务器完整下载，更慢、更占空间”；校验不通过用 bad 样式。
  - 默认镜像：`draft.mirror ??= settings().repoMirrors?.[url] ?? settings().repoMirror ?? ""`，然后若校验不通过就清空（不悄悄用坏镜像）。
- `syncRows(width)`：`loadJobs(server)` 的每个任务一张小卡，放在首页组队申请卡片附近：
  - syncing：`📦 「团队」同步工作区 <step> <progress>`，右侧 ` 取消 `；
  - opening：`📦 「团队」正在打开成员`；
  - failed/canceled：bad 样式“同步失败：error”或“已取消”，第二行 dim“工作区 <path>，日志 <log>”，右侧 ` 关闭 `。
  - 取消/关闭都调用 `withInput(["team", "cancel", id], "")`，结果写到这一卡的状态里。

三处调用点（各一行）：

1. `buildTeam` 里 `...isolation(proposal, draft, width)` 改为 `...(proposal.workspace ? repoIsolation(proposal, draft, width) : isolation(proposal, draft, width))`；
2. `settle()` 传给 team open 的 JSON 加 `mirror: isolate ? draft.mirror ?? "" : ""`（`settle` 的参数解构里加 `mirror`）；“打开”按钮在镜像校验不通过时不可点，提示“镜像不对，点镜像行重选或点‘不用镜像’”，用现有 `missing` 机制；
3. `build()` 里组队申请卡片的循环前后插入 `out.push(...syncRows(width))`（按现有 section 样式）。

不改 `buildBrowser` 等已有函数（标题会显示“repo 镜像 的工作目录”，可以接受）。

### 5.5 `agent-msg.sh`

- `PROGRAM_FILES` 加 `repo.mjs`。
- `team)` 的 case：`open | refuse | types | pause | restore | forget | cancel) ;;`。

## 6. Buildroot

成员 shell 前缀（`BUILDROOT_ENV`，固定字符串）：

```sh
export BR2_DL_DIR="${BR2_DL_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/buildroot/dl}" BR2_CCACHE_DIR="${BR2_CCACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/buildroot/ccache}"; mkdir -p "$BR2_DL_DIR" "$BR2_CCACHE_DIR";
```

- 共享下载目录、共享 ccache：环境变量，所有团队和领导（若领导也这样设）共用，Buildroot 的环境变量优先于 `.config`。
- 打开 ccache：写进简报，由团队在**自己工作区的输出目录的 `.config`** 里 `make O=<out> menuconfig` 或 `scripts/config` 打开 `BR2_CCACHE`、`BR2_CCACHE_USE_BASEDIR`（工作区路径不同，靠它让不同工作区命中同一缓存），不改 defconfig。
- 输出目录：写进简报。工作区本身是独立的，默认输出目录已经和领导分开；若工程的输出目录在工作区外，用 `make O=<团队工作区>/output/<名>`，不和领导或别的团队共用。
- 改软件包源码：简报说明在输出目录放 `local.mk`，写 `<包>_OVERRIDE_SRCDIR = <团队工作区里的源码路径>`，用 `make O=… <包>-rebuild` 只重编改动的包。

## 7. 简报（repo 规格时）

替换 git 那一段，内容要点（研发按现有语气写成中文段落）：

- 你们在独立的 repo 工作区 `<path>` 里工作，它按领导工作区 `<root>` 的 manifest 同步而来，每个项目都开了分支 `team/<名>`。只在这个工作区里改，只在 `team/<名>` 上提交；不要改领导的目录，不要切换分支、stash、`reset --hard`，不要再 `repo sync`（会动大家的分支，需要时先问组长）。
- 不要 `repo upload`、`git push`，也不要改 Gerrit；上传由用户做。
- Buildroot：§6 的四点，并说明 `BR2_DL_DIR`、`BR2_CCACHE_DIR` 已在环境里设好（`echo` 可看）。
- 组长额外：全部完成后向领导汇报改了哪些项目（`repo status`、`repo forall -p -c 'git log --oneline @{upstream}..HEAD'`）、每个项目的分支和提交，以及建议的 Gerrit topic 名（ASCII，例如 `team-<英文短名>`），上传由用户做。

## 8. 完成标准和验证

测试（`tests/repo.sh`，测试负责）在私有 tmux（`tmux -L <自己的名字> -f /dev/null`，`AGENT_MSG_STATE_DIR`、`XDG_CONFIG_HOME`、`XDG_CACHE_HOME` 用临时目录）里，用本地假的 manifest 裸仓库、2–3 个项目裸仓库，`repo init --mirror` 建镜像，`repo init` 建领导工作区，全程 `file://`/本地路径，不访问外网。repo 启动器和源码来自 git-repo 的本地克隆：环境变量 `AGENT_MSG_GIT_REPO` 指定，否则用 `${XDG_CACHE_HOME 原值:-~/.cache}/agent-msg-tests/git-repo`，都没有才从 `https://gerrit.googlesource.com/git-repo` 克隆一次缓存起来（之后离线）。必须覆盖：

1. 在领导工作区根和子项目目录里都识别为 repo 工作区：申请页出现 `repo 工作区隔离`，不出现 `git 隔离`。
2. 申请页出现镜像行；能经目录选择页选镜像；选普通工作区或空目录时提示不像镜像且不能打开；下一次申请默认是上次选的镜像。
3. 批准后：任务文件出现、侧边栏显示同步中；完成后在 `<state>/workspaces/…/<团队>` 下有工作区，项目的 objects 借用镜像（`objects/info/alternates` 指向镜像）；每个项目有 `team/<团队>` 分支；成员目录在团队工作区里（子目录对应）；成员启动参数里有 repo 简报、环境里有 `BR2_DL_DIR`；领导工作区前后一致（各项目 `git status --porcelain`、HEAD、分支列表、`.repo/manifest.xml` 都不变）。
4. 不选镜像也能建出工作区（没有 alternates）。
5. 同步失败（例如批准前把一个项目的裸仓库挪走）：侧边栏显示失败原因，没有打开任何成员，领导收到通知；点“关闭”后消失；取消正在同步的任务：进程被杀、状态为已取消。
6. 暂停/恢复后工作区和分支还在，成员回到原目录；删掉工作区后恢复：不会出现新的 repo 进程或工作区，成员回到领导目录，领导收到说明。
7. 单 git 仓库的隔离：现有 `team.sh`、`restore.sh` 照样通过。

全部通过才算完成：

- `./bootstrap/tests/syntax.sh`
- `agents/mcp/agent-msg/tests/test.sh`、`team.sh`、`restore.sh`、`repo.sh`
- `git diff --check` 无输出

架构逐项检查实现是否符合本文的接口、文件边界、命名和错误处理。

## 9. 第二轮验证（#419）

上一轮只在 `repo.sh` 里走通了主路径，取消、各种失败、界面状态、大工作区和暂停没有逐个验证。这一轮把它们逐个做成测试；发现的 bug 当场修，每个 bug 一个小提交，提交里附一个修之前会失败的测试。

### 9.1 测试的公共部分

`tests/repo-fixture.bash`（架构，已提交 ec47bc0）是从 `repo.sh` 抽出来的公共部分，各个 repo 测试都 `source` 它：私有 tmux、本地裸仓库、镜像、领导工作区、带 hold 的 repo 包装，以及 `view`、`wait_for`、`click`、`aligned`、`at_widths`、`proposal`、`select_mirror`、`named`、`check_dir`、`wait_team`、`notice`、`check_projects`、`job_field`、`hold_sync`、`close_job`。source 之前设置 `REPO_PROJECTS` 就可以在 default.xml 里放更多项目；`extra` 始终来自 local_manifests。`check_projects` 的第 4 个参数是要检查的项目列表（默认 `$REPO_PROJECTS`），`extra` 总会加上。

需要新的公共函数时告诉架构，由架构加进 fixture，成员不改它。每个测试文件自己就能单独运行，最后一行是 `agent-msg repo-xxx tests passed`。

**偶发失败**：不用测试锁（用户决定；`flock` 在 macOS 上也没有）。同时跑多套测试时机器忙，可能出偶发失败：失败先在机器空闲时重跑 3 次确认，3 次都通过就记为偶发（记到 9.4），否则按 bug 处理。

（#886 起：团队只跑相关测试，全套测试只在集成合并后跑一次，见 docs/agent-msg.md）

### 9.2 分工（一个文件只有一个人改）

| 文件 | 负责 | 内容 |
|---|---|---|
| `tests/repo-cancel.sh`（新） | 测试 | 9.3 第 1、5 项 |
| `tests/repo-fail.sh`（新） | 测试 | 9.3 第 2 项 |
| `tests/repo-large.sh`（新） | 测试 | 9.3 第 4 项 |
| `tests/repo-screens.sh`（新） | 测试 | 9.3 第 3 项 |
| `repo.mjs`、`team.mjs`、`daemon.mjs` | 研发 | 修 bug |
| `sidebar.mjs` 里**只有** `repoIsolation()`、`syncRows()`、`syncStatus`/`syncAction` | 研发 | 修界面 bug；别的部分其他团队在改，一行都不要动 |
| `tests/repo.sh`、`tests/repo-fixture.bash`、`.github/workflows/ci.yml`、`docs/agent-msg.md`、本文 | 架构 | 公共部分、CI、文档 |

研发不改测试文件。测试写测试的同时，研发先做三件已经定下的事（见 9.3 的“定下的规则”）：a) `syncRows()` 里把原因中的 URL 换成 `…`；b) 打开成员时领导的 pane 已经不在，任务记为 `failed`（原因“领导已经不在了”），不打开成员；c) 查清任务文件建立之前出错（创建不了工作区目录、镜像不能用）时申请页上看到什么；按 9.3 第 2 项，应该是申请页底部状态行的原因、申请仍然开着、不通知领导。不是这样就补上。做完再接测试报来的 bug。

测试发现 bug 时：先把会失败的测试写好、提交在自己的文件里（失败的那一段可以先用 `REPO_KNOWN_BUG=1` 才跑），把现象、位置和复现命令报给架构；架构定修法后交给研发。研发修好后去掉开关。

### 9.3 要验证什么，以及期望的结果

1. **Cancel（真实点击）**：PATH 里放一个假的 `git` 包装，在 `fetch`/`clone` 时 sleep（只在测试的 hold 文件存在时），让 `repo sync` 真的有 git 孙进程。在侧边栏里用 SGR 点击 `Cancel`。期望：工作进程组（`pgid` = 任务的 pid）里没有任何进程留下，`ps` 里没有 `repo`/`git` 的命令行带这个工作区路径；任务文件状态 `canceled`；卡片显示 `🚫 已取消`，按钮变成 `Close`；领导收到“取消了…同步”的通知；点 `Close` 后卡片和任务文件都消失；没有成员打开。
2. **同步中途失败**，每种一个场景：
   - 网络不可达：manifest 仓库的远端路径不存在（`repo init` 那一步失败）；某个项目的远端不存在（`repo sync` 那一步失败，已有）。
   - 分支不存在：manifest 分支不存在（`init`）；manifest 里某个项目的 `revision` 不存在（`sync`）。
   - manifest 解析失败：领导的 local_manifests 里放一个坏的 XML。
   - 磁盘写失败：团队工作区的上一级目录只读（创建不了工作区）；同步中途把工作区设成只读。
   - 镜像：选好后、批准前被移走；选好后被损坏（删掉镜像里某个项目的 objects 或 `manifests.git/config`）。
   - repo 命令不存在：PATH 里没有 repo，回退的 `<领导>/.repo/repo/repo` 也不能执行（用一个单独建的领导工作区，不动公共的那个）。

   每种期望：侧边栏有失败卡片（`failed`、bad 框、`Close`）；`❌ 原因` 不含任何 URL（`xxx://…`）、不含 `fatal:`/`error:` 前缀、最多 3 行，被截断时末尾 `…`；卡片里有日志路径，日志文件存在且非空；领导收到“同步失败”的通知，里面有日志路径；没有成员打开。错误发生在任务文件建立之前的（`openWorkspace()` 里镜像检查不过、读不出工作区、创建不了工作区目录），申请不结束：申请页底部的状态行（`teamStatus`，bad 色）写出原因，用户可以改了再点 Open 或拒绝；这时还什么都没发生，**不通知领导**，也没有同步卡片。不能什么都不显示。

   **定下的规则**：原因里的 URL 在侧边栏上换成 `…`（在 `syncRows()` 里做）；任务文件和给领导的通知保留完整原因。
3. **界面状态**，每个都在 36、26、60 列和 `NO_COLOR=1` 下用 `aligned`/`at_widths` 检查，并对照 `docs/sidebar-design.md` 第 8 节：`syncing`（📥 步骤 进度、只有 📂 行、`Cancel`）、`opening`（⏳ 正在打开成员，用一个在 hold 文件存在时延迟启动的假 claude 卡住）、`failed`、`canceled`、“已在 repo 工作区里”（领导在团队自己的 repo 工作区里再申请：一行 on 色 `📦 repo 工作区 名字`，没有开关和镜像行）、`workspace.problem`（领导工作区的 `.repo/manifests.git/config` 读不出：一行 bad 色 `❌ 读不出 repo 工作区：原因`，不能隔离，但可以不隔离直接打开，和 §5.4 一样：团队共用领导的目录，简报里没有 repo 工作区的内容）。`opening` 用测试里包装的 tmux 拦住打开成员的 `new-window` 来卡住（tmux 不等 claude 启动，延迟 claude 卡不住）。
4. **大工作区**：`REPO_PROJECTS` 放 12 个项目，加上 local_manifests 的 `extra`，manifest 用 `boards/foo.xml`（领导的 `.repo/manifest.xml` 是 `<include name="boards/foo.xml">`）。期望：每个项目都在 `team/<团队>` 分支上；3 个成员分别在不同项目的子目录里，各自被映射到团队工作区里的对应目录；每个成员的 shell 里 `BR2_DL_DIR`、`BR2_CCACHE_DIR` 存在并指向同一个公共缓存；`repo list -p --all` 的进度计数和项目数一致。
5. **暂停和恢复**：
   - 同步中途：这时团队还没有成员，侧边栏上不能出现暂停或恢复的入口；关掉再打开侧边栏，卡片还在，同步继续，完成后成员正常打开；同步中途领导的 pane 关掉：任务变成 `failed`，原因是“领导已经不在了”，不打开成员（只有成员、没有领导的团队没有意义；这是定下的规则 b）。
   - 同步完成后暂停再恢复：工作区、分支和本地修改都在，没有新的 repo 进程（已有，加下一条检查）。
   - 工作区被删后恢复：不重新同步，成员回到领导目录，领导收到说明（已有）。
   - 每个场景结束后：`<state>/queue.json` 里没有指向这个团队成员的待发消息，也没有它们未回答的问题；`<state>/sync/` 里没有残留的任务文件（`Close` 过的）。

### 9.4 发现和已知限制

发现并修掉的问题（每个都有修之前会失败的测试）：

| 问题 | 怎么发现 | 修复 |
|---|---|---|
| 批准之后、启动同步进程之前出错（写不了任务文件、spawn 失败）：申请已结束，没有卡片也没有通知，什么都看不到 | 研发查 9.2 c | 4271a07：建目录和写任务文件挪到 settle 之前，出错留在申请页；settle 之后 spawn 失败记为 failed 并通知领导 |
| 同步完成时领导的 pane 已经不在，仍然打开成员 | 9.2 b | 4b97f4c |
| 失败原因里有 URL | 9.2 a | 8e87830，后并入 `reason()`（5b996a8） |
| 失败原因中间还有 `Repo command failed: UpdateManifestError`、`fatal:` | repo-fail.sh | 5b996a8：`reason()` 去掉任何位置的这些前缀 |
| 没有 repo 命令等在 repo 运行之前的失败，日志是空的 | repo-fail.sh | 1ffcfc9：任何失败先往日志写“同步失败：原因” |
| 同步时没有进度：`repo list -p` 在还没检出时为空 | repo-fail.sh 时读 git-repo 源码，repo-large.sh 复现 | 2323fc1：`repo list -p --all` |

核实后没有问题的：真实点击 Cancel 杀掉整个进程组（包括 git 孙进程），侧边栏关开不影响同步，暂停恢复和工作区被删后恢复都不重新同步、队列没有残留，13 个项目的大工作区，六种界面状态在 26/36/60 列和 NO_COLOR 下对齐。

已知限制：只在本地 `file://` 远端和缓存的 git-repo 版本上测过；没有在真实 Gerrit、慢网络、需要认证的服务器或几百个项目的 manifest 上试过。进度按已检出的项目数算，大项目下载时会长时间不动。取消或失败后工作区目录留着，需要手动删除。镜像在同步中途（而不是批准前）被移走的情况没有测过，预计只会按 git 的报错显示失败。

测试中的偶发：repo-cancel.sh 第一版的慢 git 按参数匹配没拦到 fetch（测试本身的问题，改成只在 sync 阶段开启后稳定）；repo-large.sh 第一版的辅助函数从 kernel/src 往上只能到 kernel（测试本身的问题，已改）。

## 10. 本地演示环境（#562）

用户想在真实的 AI中心 里亲手点一遍 repo 隔离，但机器上没有真实的 repo 工程和镜像。做一个只用本地文件的演示环境和一个管理它的脚本。

### 10.1 目标和不做的事

- 目标：一条命令建好 `~/repo-demo`（本地“远端”、manifest 仓库、镜像、已同步的领导工作区、Buildroot 风格的项目），用户在自己的 tmux 里开一个领导、cd 进去、提出团队，就能走完申请 → 选镜像 → 同步卡片 → 开成员 → 暂停/恢复/取消。
- 不联网：repo 工具只用测试已有的本地 git-repo 缓存（`${XDG_CACHE_HOME:-~/.cache}/agent-msg-tests/git-repo`，或 `AGENT_MSG_GIT_REPO`）；没有缓存就报错退出，告诉用户缓存在哪、需要用户自己决定是否联网克隆，脚本不自动克隆。
- 不碰：`~/.config/agent-msg`、AI中心的状态（`~/.local/state/agent-msg` 只读，用来列出演示产生的团队工作区）、`~/.ssh`、用户的 git 全局配置（提交用 `git -c user.name=repo-demo -c user.email=repo-demo@example.invalid`）。
- 不依赖测试专用的环境变量；只认一个可选的 `REPO_DEMO_DIR`（默认 `~/repo-demo`），测试用它把演示建在临时目录里。
- 总大小不超过 200 MB（预计 30 MB 左右，大头是两份 `.repo/repo`）。

### 10.2 文件和分工

| 文件 | 负责 | 内容 |
|---|---|---|
| `agents/mcp/agent-msg/repo-demo.sh`（新） | 研发 | 演示脚本，`setup` / `status` / `clean`。是给用户用的工具，不是测试，所以不放在 `tests/` 里。Bash 3.2 兼容，`set -euo pipefail` |
| `docs/agent-msg.md` 的“repo 工作区隔离”一节，新加“怎么试” | 研发 | 给用户的一页说明（10.5） |
| `tests/repo-demo.sh`（新） | 测试 | 10.6 的完整走查；跑全部测试 |
| `.github/workflows/ci.yml`、本文 | 架构 | CI 加 `tests/repo-demo.sh` |

### 10.3 目录结构（`$REPO_DEMO_DIR`）

```
repo-demo/
  .repo-demo                 标记文件：这是 repo-demo.sh 建的（clean 只认有它的目录）
  remotes/                   本地“远端”，都是裸仓库
    manifest.git
    buildroot-demo.git  kernel-demo.git  app.git  lib.git  boards/foo.git  docs.git  tools.git
  mirror/                    repo init --mirror + repo sync 的结果（含 tools）
  workspace/                 领导工作区：repo init -m boards/foo.xml + local_manifests/demo.xml + repo sync
```

- 每个项目仓库 3 次左右提交，分支 `main`；`kernel-demo` 和 `app` 里有子目录（`kernel-demo/drivers/`、`app/src/`），方便成员目录映射。
- manifest 仓库：`default.xml`（remote `fetch="file://<remotes 的绝对路径>/"`，default revision `main`，项目 buildroot-demo、kernel-demo、app、lib、docs）；`boards/foo.xml`（`<include name="default.xml"/>` 再加 `boards/foo`，path 为 `board/foo`）；`local_manifests/demo.xml` 是例子（加 `tools`），setup 把它复制进 `workspace/.repo/local_manifests/` 和 `mirror/.repo/local_manifests/`。
- 领导工作区用 `-m boards/foo.xml`，这样带子目录的 manifest 也被走到。
- `buildroot-demo`：`Makefile`（`make help` 打印 `BR2_DL_DIR`、`BR2_CCACHE_DIR`、`O`；`make foo_defconfig` 在 `$(O)/.config` 写入 defconfig 并追加 `BR2_CCACHE=y`、`BR2_CCACHE_USE_BASEDIR=y`；`make` 往 `$(O)/images/` 写一个假镜像），`configs/foo_defconfig`，`dl/.gitkeep`，`.gitignore` 忽略 `output/`。
- repo 命令：setup 用缓存里的 `repo` 启动器（全路径），`--repo-url=<缓存> --repo-rev=<缓存当前分支> --no-repo-verify`；建好后 `workspace/.repo/repo/repo` 就在，AI中心在 PATH 上没有 repo 时会用它，所以用户不需要装 repo。

### 10.4 脚本接口

- `repo-demo.sh setup`：已经完整（标记文件和 `workspace/.repo` 都在、`repo-demo.sh status` 能读出）时只打印“已经建好”和 status，退出 0。目录存在但没有标记文件且非空：拒绝，退出 1（不覆盖别人的目录）。有标记但不完整（上次中断）：删掉标记目录下的内容重建。最后打印耗时（秒）和占用（`du -sh`），以及下一步怎么做（10.5 的前两步）。
- `repo-demo.sh status`：是否建好；每个部分（remotes、mirror、workspace）在不在、项目数、`du -sh`；工作区各项目当前分支（`repo forall -c` 或逐个 git）；AI中心为这个演示建的团队工作区（`<state>/workspaces/workspace-<sha1(workspace 的真实路径) 前 8 位>/` 下的目录）及其大小。只读。
- `repo-demo.sh clean [--yes]`：只删 `$REPO_DEMO_DIR`，而且只在有标记文件时删。先列出要删的目录和大小；终端交互时问 `y/N`，非交互时必须带 `--yes`，否则不删、退出 1。演示产生的团队工作区（同上路径）只列出来并打印删除命令，**不自动删**：它们在 AI中心 的状态目录里，可能还有团队在用（设计 §1“不自动删除”）。用 `rm -rf -- "$dir"` 之前再检查一次路径非空、是绝对路径、以 `/repo-demo` 结尾或等于 `REPO_DEMO_DIR`。
- 其他参数：打印用法，退出 2。

### 10.5 给用户的说明（docs/agent-msg.md，“怎么试”）

1. `~/dotfiles/agents/mcp/agent-msg/repo-demo.sh setup`。
2. 在自己的 tmux 里新开一个窗口，`cd ~/repo-demo/workspace/kernel-demo`，开 Claude 或 Codex，让它“提出一个两人团队改 kernel-demo”。
3. AI中心 出现申请卡片，点 `Review`；看到 `📦 repo 工作区 🟢 on`、`boards/foo.xml @ main`、`🪞 镜像 none`；点镜像行，在目录页选 `~/repo-demo/mirror`，点 `Use this`；点 `Open`。
4. 首页出现同步卡片：`syncing`、`📥 init/sync/branch 进度`、`📂 工作区`；很快变成成员打开。成员在 `team/<团队名>` 分支上，`echo $BR2_DL_DIR`，在 `buildroot-demo` 里 `make help O=output/demo`。
5. 再试：暂停、恢复（工作区还在）；再提一个团队，同步时点 `Cancel`。
6. 清理：AI中心 里暂停或关掉团队；`repo-demo.sh status` 看演示建了哪些团队工作区，按它打印的命令删；`repo-demo.sh clean`。

### 10.6 测试（`tests/repo-demo.sh`）

source `repo-fixture.bash`（用它的私有 tmux、daemon 和点击工具，不用它的 leader），`REPO_DEMO_DIR=$TEST_DIR/repo-demo`，`GIT_ALLOW_PROTOCOL=file`：
1. `setup` 成功；再跑一次 `setup` 退出 0 且说“已经建好”；`status` 显示三个部分和项目数；总大小 < 200 MB；非空无标记目录上 `setup` 和 `clean --yes` 都拒绝。
2. 在 `$REPO_DEMO_DIR/workspace/kernel-demo` 开领导，提出两个人的团队（一个在 `kernel-demo/drivers`，一个在 `buildroot-demo`），按 10.5 第 3 步点：申请页有 repo 行、`boards/foo.xml @ main`，选演示镜像，Open，看到同步卡片，成员打开；成员在 `team/<名>` 分支，目录映射对，`BR2_DL_DIR`、`BR2_CCACHE_DIR` 在；每个项目借用了演示镜像。
3. 暂停、恢复；再提一个团队并真实点击 Cancel；`status` 列出这两个团队工作区；`clean`（非交互不带 `--yes`）拒绝，`clean --yes` 只删演示目录：团队工作区和 `$XDG_CONFIG_HOME/agent-msg` 都不变。
4. 整个过程里 setup 输出、同步日志和 `calls` 里没有 `http://`、`https://`、`ssh://`、`git@`、`repo upload`、`gerrit`。

### 10.7 实现时定下的改动

- 镜像也用 `-m boards/foo.xml` 和同一份 local_manifests 初始化，否则镜像里没有 `boards/foo` 和 `tools`，团队工作区借不到它们的对象。
- 实际大小约 68 MB（remotes 2 MB、mirror 42 MB、workspace 26 MB）：两份 `.repo/repo` 各约 23 MB，镜像里还有一份 git-repo.git。每个团队工作区也各带一份 `.repo/repo`（约 25 MB）。仍低于 200 MB。
- repo 的输出写进 `$REPO_DEMO_DIR/.setup.log`，失败时才打印最后 20 行；脚本 export `GIT_ALLOW_PROTOCOL=file`，保证 git 不会联网。
- 标记文件在 setup 一开始写入，建完追加 `complete`；“已建好”= 有 `complete` 且有 `workspace/.repo/project.list`。中断后再 setup 会删掉重建。
- 没有 git-repo 缓存时，报错里给出 `git clone https://…/git-repo <路径>` 这条命令作为提示，由用户决定是否联网，脚本自己不执行。
- 状态目录和 agent-msg 一致：`AGENT_MSG_STATE_DIR`，否则 `${XDG_STATE_HOME:-~/.local/state}/agent-msg`。
- `status` 的数量：workspace 按 `repo list -p --all`，mirror 按 manifest 的项目名数镜像里的 `<名字>.git`，remotes 写“8 个仓库（7 个项目 + manifest）”。
- 不人为放慢演示的同步（几秒就完成），所以用户多半来不及点 Cancel；取消由 `repo-cancel.sh` 验证，说明里照实写。
- `clean` 列出演示目录下所有顶层条目及大小，不是演示建的标出来。

## 11. 成员的信任框和拒绝通知（#614）

领导在真实 AI中心里走演示时发现两件事。

### 11.1 repo 团队成员停在信任框上

现象：repo 团队的成员（Claude 和 Codex）在团队工作区里必然停在 “Accessing workspace … Yes, I trust this folder” / “Trust this folder?” 上，默认设置下要用户去点。

先查清再改（研发）：
- `openAgent()` 传的 `$3 = {"trustedWorkspaces":[dir]}` 目前只有 agy 用到（`--settings "$3"`），对 Claude 和 Codex 不起作用；`team.mjs` 顶部注释说 Claude 和 Codex 的信任框“kept on purpose”（fbd70ee）。git 团队不弹框，很可能是因为 Codex 按主仓库根信任、Claude 继承了已信任的上级目录，而 repo 团队工作区的每个项目都是一个新的 git 根。要用实际的 Claude 和 Codex 版本核实。
- 找出只信任一个目录、不改全局信任范围的办法：Codex 优先用命令行 `-c` 覆盖（`projects."<路径>".trust_level="trusted"`，只对这次启动有效）；Claude 若没有命令行办法，只能在 `~/.claude.json` 的 `projects["<团队工作区根>"]` 记 `hasTrustDialogAccepted: true`，这要考虑和正在运行的 Claude 同时写这个文件的风险，先报告再做。

定下的规则：
- 只信任这个团队自己的 repo 工作区（`@team_worktree` 的第 2 段，即团队工作区根；成员 dir 都在它里面，Claude 按上级目录继承）。Codex 按项目的 git 根判断，所以对团队工作区里 manifest 的每个项目路径都要信任（`repo list -p --all` 的结果，在工作区根下拼成绝对路径）。不信任领导目录、镜像、`workspaces/` 上级目录。
- 打开成员（`launch`）和恢复（`restore`）都走 `openAgent()`，在那里按 `parseTree(worktree).kind === KIND` 加上，所以两条路径一致。
- 工作区不在了（恢复时回退到领导目录）就不加。
- `prompts.mjs` 的 Low risk 代答：`classify()` 取 `@team_worktree` 第 2 段，对 repo 规格就是团队工作区根，规则一致；但 Codex 在项目里弹的框可能写着 “will apply to the repository root”，那会被判为 other。要核实：信任的是项目的 git 根且它在团队工作区里时，应算 trust-dir。不一致就改 `classify()`，并在 docs/agent-msg.md 写明。

### 11.1.1 查证结果和定下的做法（#648）

- `$3` 的 `trustedWorkspaces` 只有 agy 用；Claude 和 Codex 都把链接的 git worktree 算到主仓库，用户早已信任主仓库，所以 git 团队不弹框。repo 项目的 `.git` 是指向 `.repo/projects/…` 的符号链接，git 根就是项目目录，是新目录，所以弹框。Codex 不认上级目录的信任，Claude 认（家目录除外）。
- **Codex**：用内联表 `-c 'projects={"<路径>"={trust_level="trusted"}}'`（点分带引号的写法实测无效），只对这次启动有效，不写 `config.toml`。只信任成员目录所在项目的 git 根（`git -C <dir> rev-parse --show-toplevel`，且必须在团队工作区里；不在项目里就用成员目录本身），不列全部项目：框只针对启动目录弹一次，几百个项目的参数会超过 tmux 命令长度上限。副作用：这次运行看不到用户 `config.toml` 里其他目录的信任，成员只在自己目录里工作，可以接受。专家成员（`CODEX_HOME` 不同）同样加。
- **Claude**：交互模式没有命令行或 `--settings` 的办法，只能写 `~/.claude.json` 的 `projects["<团队工作区根>"].hasTrustDialogAccepted`。这个文件每个运行中的 Claude 都在写，我们拿不到它的锁，有极小概率覆盖用户刚写的内容。这是改用户真实配置、可能丢数据的事，交给领导和用户决定（#653）。用户选了写，见 11.1.3。
- **classify()**：去掉“框里提到 repository root 就判 other”的一刀切。从框的全文取出所有绝对路径：`/` 出现在行首或空白、引号、括号、冒号、等号之后就算一条路径的开始，到空白、引号、右括号为止，再去掉末尾的 `.,;:`。提到 repository root 时，`repository root:` 后面必须取到一条路径（取不到就 other），并且这条根路径单独校验在团队工作区（`@team_worktree` 第 2 段）里；所有取到的路径都在团队工作区里才是 trust-dir，否则 other。原则：拿不准就 other。git 团队的根算到主仓库、在工作区外，照样是 other。
- 打开和恢复都走 `openAgent()`，按 `parseTree(worktree).kind === KIND` 且团队工作区存在时加；恢复时工作区不在就不加。

### 11.1.3 Claude 成员：写 `~/.claude.json`（用户选了 A，#658）

新模块 `agents/mcp/agent-msg/claude-trust.mjs`（研发），只做这一件事：

```js
// root：团队工作区根（@team_worktree 第 2 段的真实路径），必须在 <state>/workspaces/ 下，否则拒绝。
export function trustClaude(root): { ok: boolean, changed: boolean, note: string }
export function untrustClaude(root): { ok: boolean, changed: boolean, note: string }
// 删掉 <state>/workspaces/ 下已不存在的目录的记录。
export function sweepClaudeTrust(): { removed: string[], notes: string[] }
```

- 文件：`${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json`（和 Claude 自己的规则一致，研发核实）。不存在就什么都不做（返回 ok=false，note 说明），不创建它。
- **只动一个键**：`projects["<root>"].hasTrustDialogAccepted = true`。已经是 true：不写（changed=false）。条目存在但没有这个键：只往这个条目里插这一个键。没有条目：只往 `projects` 里插 `"<root>": {"hasTrustDialogAccepted": true}`。没有 `projects`：在顶层插。删除只删我们加的：条目里只有这一个键就删整个条目，否则只删这个键。
- **逐字节不变**：不能 `JSON.stringify` 整个文件（会改格式）。用一个只认 JSON 结构的小扫描器找到插入/删除位置，做文本拼接；拼好后校验：新文本能解析、解析结果等于旧结果加（减）这一个键、新文本去掉这段拼接的字节等于旧文本。任一不满足就不写。
- **写入步骤**：读文本 A 并解析（解析不了就不写）→ 把 A 复制到 `<state>/claude-json.bak`（权限 600，每次覆盖）→ 生成 B 并校验 → 写到同目录临时文件（权限和原文件一致）→ rename 之前再读一次，不等于 A 就放弃（别的进程刚写过）→ rename → 读回：等于 B 就成功；不等于 B 说明别的进程在我们之后写了，**不恢复备份**（恢复会覆盖它的改动），按它的内容里有没有这个键判断成败。只有读回的内容等于 B 却解析失败这种不可能情况才恢复备份。只试一次，不重试。
- 已知的残余风险：读到 rename 之间（毫秒级）另一个 Claude 写入，会被我们覆盖；rename 前的再读把窗口缩到最小，但不能消除，因为拿不到 Claude 的锁。文档写明。
- **什么时候写**：`build()` 里同步完成、打开成员之前；`restore()` 里团队工作区存在时；`launch()` 给已有 repo 团队加人时。只有成员里有 Claude 时才写。失败不影响打开成员（照旧弹框），给领导的通知里加一句“没能预先信任 Claude 成员的工作区：原因；成员会弹信任框”。
- **什么时候删**：`forget()`（在 AI中心里删掉存档的团队）删这个团队的工作区根；`restore()` 发现工作区不在了时删；`sweepClaudeTrust()` 在 `open()`、`restore()`、`forget()` 开头各跑一次，并由 `repo-demo.sh clean` 调用（`node team.mjs claude-trust-sweep`）。暂停不删。
- **实现时核实的**（claude 2.1.352）：配置目录是 `$CLAUDE_CONFIG_DIR`，否则 `~/.claude`；里面有非空的旧版 `.config.json` 时 Claude 用它，我们不改、只返回原因；否则改 `${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json`，不存在就不创建；是符号链接时改它指向的文件。`CLAUDE_CONFIG_DIR` 取的是 team.mjs 进程的环境：用户只在交互 shell 的 rc 里设它时，成员用的文件可能和我们写的不同，结果只是照旧弹框。
- **手动撤销**：在 `~/.claude.json` 的 `projects` 里删掉键为 `…/agent-msg/workspaces/…` 的条目；或运行 `node ~/dotfiles/agents/mcp/agent-msg/team.mjs claude-trust-sweep`（只删已不存在的）。
- **测试**（测试成员，`tests/repo-trust.sh`，一律 `HOME=临时目录`）：只多一个键、其余逐字节不变；已有键不动；条目存在但没有键；没有 projects；文件不存在；不在 workspaces 下的路径被拒绝；读到 rename 之间被另一进程改动时放弃且不丢它的改动；读回不等于我们写的时不恢复备份；`forget`、工作区被删后的 `restore`、sweep 都删记录；暂停恢复不重复写（文件 mtime 不变）。

### 11.1.2 另外两个没有通知的出口

- 领导的 pane 关掉后申请还留在侧边栏，批准会给不存在的领导开成员（git 团队这条路不查领导）。改：`open()` 开始时（settle 之前）检查领导的 pane 还在，不在就报错“领导已经不在了，点 Refuse 关掉这条申请”，**不 settle**：settle 了申请就从侧边栏消失、错误也看不到了（测试在 155f3a8 发现）。申请留着，每次点 Open 都得到同样的错误，用户点 Refuse 关掉。不改 daemon 的清理逻辑（其他团队也在改 daemon.mjs）。
- 申请放 24 小时被删（daemon 的 `KEEP_QUESTIONS_MS`）时领导收不到通知：删除时给仍在的领导发“「团队」的组队申请（#N）放了 24 小时没有处理，已作废；需要就重新申请或问用户。”改动只在删除申请的那一处。

### 11.2 拒绝组队的通知没写团队名

`refuse()` 发的“用户没有批准组队，没有打开任何成员”不说是哪个团队、哪条申请。改成“用户拒绝了「<团队>」的组队申请（#<编号>），没有打开任何成员。…”。同时盘点所有让申请结束或部分失败的出口（`refuse`、批准后没有全部打开、申请被同一领导的新申请替换、领导离开时申请被清掉等），给领导的通知都要有团队名和申请编号；没有通知、又会让领导误会的出口一并报告。

### 11.3 分工

| 文件 | 负责 |
|---|---|
| `team.mjs`、`prompts.mjs`、`daemon.mjs`、`docs/agent-msg.md` | 研发 |
| 新测试或在 `tests/repo*.sh`、`tests/team.sh` 里加断言（会先失败） | 测试 |
| 本文、CI | 架构 |

完成标准：§9、§10 的全部测试加新断言通过，`git diff --check` 无输出；测试成员在最终提交上跑。

## 12. 没有 agent-msg 链接时的 tmux 钩子（#756）

team.sh 的失败（§11 之后的复核）暴露出一个真问题：`tmux/.tmux.conf` 里直接调用 `$HOME/.local/bin/agent-msg`。新机器 `git pull` 之后还没跑 `./bootstrap.sh --link` 时没有这个链接，`sidebar-follow` 钩子返回 127，tmux 把输出放进 pane 的 copy-mode，侧边栏画面停住。

定下的做法：
- **钩子**（154–157 行的 `session-window-changed`、`client-session-changed`、`client-attached`、`after-new-window`）：找不到可执行的 agent-msg 就静默跳过，写成 `a="$HOME/.local/bin/agent-msg"; [ ! -x "$a" ] || "$a" sidebar-follow #{window_id}`。有链接时行为和原来完全一样（包括它自己的报错），没有链接时退出码 0、没有输出。不用仓库绝对路径兜底：仓库位置每台机器不同，配置里写死不稳。
- **用户主动的按键和点击**（30 行状态栏点击、96 行 Ctrl+点击、223 行 `prefix a`）：找不到时不静默，用 `display-message` 提示“没有 agent-msg：在 dotfiles 里运行 ./bootstrap.sh --link”，不进 copy-mode。
- **状态栏**（161 行 `#(… agent-msg watch 2>/dev/null || …)`）已经有兜底，不改。
- 只用 POSIX sh 写法，macOS 和 Ubuntu 一样。
- 测试 `agents/mcp/agent-msg/tests/tmux-missing.sh`（测试成员）：私有 tmux、临时 HOME（不放 agent-msg 链接），加载 `tmux/.tmux.conf`，把 `@agent_msg_sidebar_on` 设成 1，触发四个钩子（新窗口、切窗口、切会话、attach），断言没有任何 pane 处于 copy-mode（`#{pane_in_mode}` 为 0）、没有 127 报错；按 `prefix a` 时出现提示而不进 copy-mode。修之前会失败。CI 两个平台都跑。
- 文档：docs/agent-msg.md 写明新机器 `git pull` 后要跑 `./bootstrap.sh --link`。

分工：`tmux/.tmux.conf` 和 docs/agent-msg.md 由研发改（这次交给 repo隔离 团队）；测试文件由测试成员写；CI 由架构加。

## 13. repo 工作区隔离默认开启（#799）

用户要求：领导在 repo 工作区里申请团队时，申请页的 `📦 repo 工作区` 默认 `🟢 on`。

定下的做法：
- **什么时候默认 on**：申请里有 `workspace`、没有 `workspace.problem`、领导不在团队自己的 repo 工作区里（`worktree` 为空）、也不是给已有团队加人（`there` 为空）时。`repoIsolation()` 对 `proposal.isolate === false` 不设默认值，但现在 `propose`（team.mjs）和 daemon 都不接收、不保存 `isolate`，领导没有办法传这个值，所以实际上总是默认 on；这条判断只为以后加这个字段时兼容，这次不新增 propose 字段（测试在 #805 指出）。其余情况不变：读不出工作区时显示原因、不能开；已在团队工作区里显示那一行；加人时不显示开关。用户仍可以点成 off，off 时团队和领导共用目录。
- **只改 repo**：git 隔离的默认值（`proposal.isolate ?? proposal.shared`）不变。实现只在 `repoIsolation()` 里：用 `draft.repoDefault` 记住“已经按 repo 的默认值设过一次”，第一次画这条申请时把 `draft.isolate` 设成 true；之后完全听用户的点击。不动 `buildTeam()` 里那一行（其他团队也在改 sidebar.mjs）。
- **镜像**：默认 on 时，上次用过、对这个 manifest 地址仍然有效的镜像照旧自动带上（已有逻辑，`repoMirrors[url]`）。没有可用镜像时开关仍是 on，镜像行下面的提示从 dim 改成 wait 色，并加图标 `ICONS.wait`（🔔），NO_COLOR 下靠图标区分：`🔔 没选镜像：会从服务器完整下载，更慢、更占空间`。不替用户选目录，不阻止 Open。
- **为什么没有镜像也默认 on**：隔离保护的是领导的工作区。共用时成员的提交、切分支和构建输出会直接落在领导的 repo 工作区里，事后很难分开。没有镜像只是慢和占空间，提示写在 Open 上方，用户看得到，可以点 off 或选镜像，代价是可见、可撤回的。反过来，没有镜像时默认 off，用户很容易没注意就让团队在自己的工作区里改，损失不可见、不好撤回。
- **不受影响**：已经打开的团队、可恢复的团队（不经过申请页）。
- **测试**（测试成员，加在 `tests/repo-screens.sh`，或新文件 `tests/repo-default.sh`，由测试成员定）：repo 工作区申请页默认 on；有可用镜像时默认带上；没有镜像时 on，镜像提示行是 wait 色且有 🔔；点 off 后 Open，团队和领导共用目录、没有同步卡片；有 `workspace.problem` 时仍不能开；git 工作区申请默认值不变。26/36/60 列和 NO_COLOR 下对齐。修之前会失败。
- **文档**：docs/agent-msg.md 的 repo 一节写默认 on 和没镜像的提示；“怎么试”第 3 步去掉手动打开开关的说法。

## 14. repo 工作区放在哪（#998）

> 设置键、申请页的入口和 Buildroot 以第 15 节最终版为准；本节的校验规则、清单、信任范围和恢复路径仍然有效。

目标：用户可以指定 repo 团队工作区的根目录，不必连整个状态目录一起挪。默认值不变：`<stateDir>/workspaces`。

不做：搬动已有的工作区；删除团队时自动删工作区目录（仍是手动 `rm -rf`，见文档）；改 git 团队的 worktree 位置。

### 14.1 生效值和来源（repo.mjs，研发）

```js
export const REPO_WORKSPACES_ENV = "AGENT_MSG_REPO_WORKSPACES";
export const LOW_SPACE = 20 * 2 ** 30; // 字节，低于它就提醒
// 当前生效的根目录。env 非空时用 env，否则设置文件 team.json 的 repoWorkspaces，否则默认。
// path 已展开 ~、是绝对路径；problem 是 checkWorkspaceRoot 的原因（不合格时）。不合格时不退回默认：
// 用户指定了位置，悄悄换地方放上百 GB 的 Buildroot 输出更糟。
export function workspaceRoot(): { path: string, source: "env" | "settings" | "default", problem: string }
// 校验一个用户输入。create=true 时（设置页保存）会 mkdir -p（0700）来确认能创建；
// 预览时 create=false，只检查最近的已存在上级目录可写。
export function checkWorkspaceRoot(input: string, { create = false } = {}): { ok: boolean, path: string, note: string }
// 申请页预览：这条申请批准后会建在哪；不建目录。free 是最近的已存在上级目录所在文件系统的可用字节（statfsSync）。
export function previewWorkspace(leaderRoot: string, team: string): { path: string, free: number | null, problem: string }
// 我们建过的全部团队工作区路径（realpath），去重。
export function recordedWorkspaces(): string[]
```

校验规则（`checkWorkspaceRoot`），每条不合格都给中文原因：
- 必须是绝对路径或 `~`/`~/` 开头；空字符串在设置页表示“恢复默认”，不走校验。
- 不能是 `/`，也不能是 `$HOME` 本身（realpath 比较）。
- 不能在 git 或 repo 工作区里面：从该路径（不存在时从最近的已存在上级）一路往上到 `/`，任何一层有 `.git`（文件或目录）或 `.repo` 目录就拒绝。
- 已存在时必须是目录且可写（`accessSync W_OK`）；不存在时 create=true 就建出来，create=false 就要求最近的已存在上级可写。

`workspacePath(root, team)` 改用 `workspaceRoot().path` 代替 `file("workspaces")`，命名不变（`<领导工作区名>-<sha1前8位>/<团队>`）。`problem` 非空就抛出 `Error(problem)`，team.mjs 现有的错误路径会把原因显示在申请页并告诉领导。建好目录后把 `realpath(path)` 追加一行到 `<stateDir>/repo-workspaces.list`（`appendFileSync`，一行一个路径；追加是原子的，两个团队同时批准也不会丢）。这个清单只增不删，一个团队一行，量很小。

环境变量要在 tmux 服务器的环境里才对侧边栏和 team.mjs 生效（`tmux set-environment -g` 或在启动 tmux 前设置），文档里写明。

### 14.2 只影响新建的工作区

已核实：恢复（team.mjs restore）和删除（forget）用的是团队记录里的 `@team_worktree`（`root‖path‖branch‖repo`），是绝对路径，不重新计算；archive.mjs 原样保存它。Low risk 代答（prompts.mjs classify）比较的是这个 pane 自己的 `@team_worktree` 路径，不看状态目录，所以不用改。

### 14.3 Claude 信任的范围（claude-trust.mjs，研发）

原来只认 `<state>/workspaces/` 下的路径。改为：一个路径（realpath）可以被 trust/untrust/sweep，当且仅当
- 它在旧的默认目录 `<state>/workspaces/` 下（兼容已有团队），或
- 它等于 `recordedWorkspaces()` 里的某一项，或在某一项下面。

不认“当前生效根目录下的任何路径”：根目录可能是用户自己的目录（例如 `~/work`），里面别的项目的信任键不归我们管。清单里只有我们自己建的工作区，所以范围没有放宽到任意目录。拒绝时的原因写“不是 agent-msg 建的团队工作区”。sweep 只清理满足上述条件且目录已不存在的键；仍然没有要删的就只读不写。

### 14.4 repo-demo.sh（研发）

status 和 clean 找演示建的工作区时，查三处：当前生效根目录下的 `workspace-<sha8>`、默认目录下的同名目录、`repo-workspaces.list` 里父目录名是 `workspace-<sha8>` 的条目。为此 team.mjs 加子命令 `node team.mjs repo-workspaces <领导工作区根>`，每行打印一个属于这个领导工作区的团队工作区路径（存在的）。clean 的安全策略不变：团队工作区**不自动删**（可能还有团队在用），只列出它们和 `rm -rf -- '<路径>' '<路径>.sync.log'` 命令，由用户自己删；clean 只删演示目录，然后照旧 sweep。这次只是让它在新根目录下也能找到并列出这些工作区。

### 14.5 界面（sidebar.mjs，研发；界面重设计团队也在改这个文件，改动只放两处）

设置页（`buildSettings`）：在 `...leaveRows(width),` 后加一行 `...workspaceRows(width),`，新函数 `workspaceRows` 放在 `leaveRows` 旁边：
- 标题行 `  📦 Workspaces`。
- 值行：左边 `shortPath(生效路径)`，右边来源（`env`、`set`、`default` 之一，dim）和 `📝 Edit` 按钮。
- 来源是 env 时多一行 dim：`由 AGENT_MSG_REPO_WORKSPACES 指定，设置页的值不生效`。
- problem 非空时一行 bad：`❌ <原因>`。
- 一行 dim：`只影响以后新建的团队工作区，已有的不动`。
- Edit 用现有的 `edit(text, row)` 输入框，初值是设置文件里的值（没有就是默认路径）。`edit()` 对空输入返回 null（不改），所以不靠清空来恢复默认：来源是 `set` 时值行右边多一个 `🔄 Reset` 按钮，点了删掉 `repoWorkspaces`、恢复默认，settingStatus 写“已恢复默认 …”。`edit()` 不改。Edit 得到输入后 `checkWorkspaceRoot(input, { create: true })`，合格就 `saveSettings({ repoWorkspaces: input })`（存用户写的原样，保留 ~），`settingStatus` 显示“已改成 …”；不合格 settingStatus 写“没改：<原因>”（含“没改”二字，让现有的失败判断显示成红色：把 `failed` 的正则加上“没改”）。

申请页（`repoIsolation()`，只在开关是 on 时）：在 manifest 那一行后面加
- `     📂 <路径>`：`previewWorkspace(workspace.root, draft.team)` 的路径，宽度不够时用 `shortPath` 截断中间（dim）。
- free 不为 null 且低于 `LOW_SPACE` 时一行 wait 色：`     🔔 只剩 <N> GB，Buildroot 的输出可能放不下`（N 取整数）。NO_COLOR 下靠 🔔 区分。
- problem 非空时路径行变成 bad：`     ❌ 工作区根目录不能用：<原因>，在 Settings 里改`。不在页面上挡 Open：批准时 team.mjs 会因 workspacePath 抛错而失败并报出同一原因。
- 计算放在每次绘制里；`previewWorkspace` 不建目录，statfs 很快。

#### 14.5.1 用目录浏览器选根目录（#1005 补充）

复用现有的 `browse()` / `buildBrowser()`（成员目录、镜像用的同一个页面）。给传进 `browse()` 的对象加三个可选字段，现有调用不传就和原来一样：
- `check(dir) => string`：非空就是不能选的原因。显示在页面底部（bad），`Use this` 点了不生效（按钮用 offButton 样式）；`Type path` 输入的目录也先过 check，不合格写进 note、不结束浏览。
- `hint: string`：底部一行 dim 说明。
- `free: true`：在路径下面一行 dim 显示 `可用 <N> GB`（`freeSpace(dir)`，读不到就不显示）。
- `global: true`：不依赖申请。现在没有申请时 `browsing` 会被清掉、也不会画浏览页（render 里 `if (!proposal) deciding = browsing = picking = undefined;` 和下一行）；改成 `browsing?.member.global` 时保留并画，`project` 用 `proposal?.dir ?? homedir()`。

repo.mjs 多导出 `freeSpace(dir): number | null`（最近的已存在上级所在文件系统的可用字节，previewWorkspace 也用它）。

sidebar.mjs 新函数 `browseWorkspaceRoot()`（放在 workspaceRows 旁边）：
- 起点：生效根目录，不存在就往上找到存在的那一级。
- title `📦 repo 工作区放在哪`；hint `以后新建的团队工作区都放这里，已有的不动`；free: true；global: true。
- check：`checkWorkspaceRoot(dir).ok ? "" : note`。
- 选中（setter）：`checkWorkspaceRoot(dir, { create: true })` 合格就 `saveSettings({ repoWorkspaces: home(dir) })`，settingStatus 写“已改成 …”；不合格写“没改：<原因>”。

入口：
- 设置页值行：右边按钮是 `📂 Browse` 和 `📝 Edit`（来源是 set 时还有 `🔄 Reset`）；窄宽度下按钮一起缩成图标。
- 来源是 env 时：三个按钮都不显示，值行下一行 dim `由环境变量 AGENT_MSG_REPO_WORKSPACES 决定`，点击值行也不打开浏览。
- 申请页的 `📂 <路径>` 行：点它打开同一个浏览器（env 时不可点）；返回后申请页按新设置重算路径。

测试补充：浏览选中合法目录后设置生效、申请页路径随之改变；非法目录（git 仓库里、$HOME）在浏览页显示原因、Use this 不生效；env 覆盖时设置页没有 Browse/Edit/Reset、申请页路径行点了不进浏览页；浏览页显示可用空间。

sidebar.mjs 改动位置（汇报给集成团队用）：buildSettings 一行、failed 正则、新函数 workspaceRows 和 browseWorkspaceRoot、repoIsolation()、buildBrowser()、render 里画浏览页的两行。

界面文字：短标签英文（Workspaces、Edit、env/set/default），讲后果的整句中文，符合界面重设计的英文化原则。

### 14.6 文档（研发）

docs/agent-msg.md 的 repo 一节：工作区默认在哪；怎么在 Settings → Workspaces 改、或用 `AGENT_MSG_REPO_WORKSPACES`（要在 tmux 环境里）；只影响以后新建的，已有和恢复的团队仍用原路径；删除方法（在 AI Hub 删掉团队后 `rm -rf <路径> <路径>.sync.log`，或演示用 `repo-demo.sh clean`）；信任键只给 agent-msg 建的工作区。

### 14.7 测试（测试成员；先在旧代码上失败）

新文件 `tests/repo-root.sh`（CI 两个平台已加），临时 HOME、临时状态目录和 XDG_CONFIG_HOME：
- 默认值仍是 `<state>/workspaces`；设置文件的 repoWorkspaces 生效（新团队建在那里，`~` 被展开）；环境变量优先于设置。
- 非法路径各被拒并给出原因：相对路径、`/`、`$HOME`、git 仓库里、`.repo` 工作区里、不可写的目录。
- 设置改了之后，暂停再恢复的旧团队仍在原路径。
- repo-workspaces.list 记下新路径；两个团队同时批准两行都在。
扩展 `tests/repo-trust.sh`：新根目录下的团队工作区能 trust、forget 时 untrust、sweep 清理已删除的；新根目录下但不在清单里的键（用户自己的）不被 trust 也不被 sweep；旧默认目录下的仍可。
扩展 `tests/repo-screens.sh`：申请页显示 📂 路径（26/36/60 列截断中间、对齐，NO_COLOR 下也对齐）；可用空间低时 🔔 提示（用一个很小的阈值环境不好造时，允许测试用 `AGENT_MSG_LOW_SPACE` 字节数覆盖 LOW_SPACE，只供测试，文档不写）；根目录不合格时 ❌ 行；设置页 Workspaces 行、Edit 成功和失败、Reset 恢复默认。
扩展 `tests/repo-demo.sh`：设置了新根目录时 status 和 clean 都能列出新根目录下的演示工作区及删除命令；clean 仍不删团队工作区。
相关测试（按新规则只跑这些）：syntax.sh、repo.sh、repo-root.sh、repo-trust.sh、repo-screens.sh、repo-demo.sh、restore.sh、sidebar.sh，加 `git diff --check`。

### 14.8 分工

| 文件 | 谁 |
|---|---|
| repo.mjs、claude-trust.mjs、team.mjs、sidebar.mjs、repo-demo.sh、docs/agent-msg.md | 研发 |
| tests/repo-root.sh、tests/repo-trust.sh、tests/repo-screens.sh、tests/repo-demo.sh、tests/repo-fixture.bash | 测试 |
| 本文、CI | 架构 |

## 15. repo 配置统一（最终版；#1013、#1033、#1039、#1056、#1060、#1066、#1069、#1074）

用户觉得 repo 相关的配置太散，要“统一一下”。最终做法：
- 用户只在 🔧 Settings 页的 `📦 Repo` 小节里看和改 repo 的全局配置。
- 申请页只显示“这次会怎么做”，镜像就近选。

本节取代第 14 节里与它不同的部分：设置键、申请页的浏览入口、Buildroot。

不做：
- 搬动已有的工作区、镜像或缓存；
- 自动删工作区；
- 新建、init 或 sync 镜像，也不替用户执行任何命令；
- 把隔离默认值放进设置：仍然固定默认 on（#799），申请页可以只关这一次；
- 改 git 团队的 worktree。

### 15.1 实证

**普通工作区作 `--reference`（#1010，测试成员，离线，repo c306084，Git 2.34.1）。** 3 个项目，各两版 1 MiB 随机 blob。不借用时团队工作区 34020 KiB。A–E 的 `repo sync`、`repo start` 都成功，每个项目 `git fsck --full` 都是 0。

| 参考目录 | 团队工作区 | 借的是 |
|---|---|---|
| A 普通 `repo init` + sync | 27572 KiB | `<ref>/.repo/project-objects/<name>.git/objects` |
| B `repo init --worktree` | 27588 KiB | `<ref>/.repo/worktrees/<name>.git/objects` |
| C `--partial-clone --clone-filter=blob:none` | 30668 KiB | 同 A；缺的 blob 从服务器取 |
| D `--depth=1` | 30808 KiB | 同 A；参考端是 shallow |
| E `--mirror` | 27584 KiB | `<ref>/<name>.git/objects` |

这与 repo 源码 project.py:5005-5040 的查找顺序一致。

风险：
- 参考端删分支、清 reflog 后执行 `gc --prune=now`，团队工作区 fsck 失败。
- `repo sync --auto-gc` 遇到两周前的不可达对象时会 prune，团队工作区同样 fsck 失败。
- 参考目录移走后，团队工作区报 bad object。

用户据此决定（#1069）：团队工作区只借 `--mirror` 镜像，普通工作区直接拒绝。普通工作区可以作 `--reference` 的这条结论，用在下面的 How to mirror：用它快速建出一个正规镜像。

**从普通工作区建 `--mirror` 镜像（#1066 第 2 条，#1067）：** 能用，对象全从本地借，`--dissociate` 后不依赖原工作区；partial 或 depth 工作区借不到。详见 15.5 末尾。`--dissociate` 是 repo v1.13.0（2018，提交 09f0abb）加的。

### 15.2 Settings 页的 `📦 Repo` 小节

放在界面重设计的新设置页（docs/evolve-tab-design.md 图 E）里，`📖 Auto-leave browse` 之后、`🌱 Rules & skills` 之前。草图见 15.10 的图 R1、R2。

**Workspaces**（团队工作区根目录，只在这里改）：
- 来源（`env`、`set` 或 `default`）、📂 Browse、📝 Edit；来源是 `set` 时多一个 🔄 Reset。放不下时先省掉来源，再把按钮一起缩成图标，不能截掉按钮。
- 下面几行依次是：
  - 路径，太长时截断中间；
  - 可用空间，低于 20 GB 时用 wait 色写 `🔔 只剩 N G`；
  - `buildroot dl, ccache 也在这里`；
  - `只影响以后新建的团队工作区`。
- 环境变量 `AGENT_MSG_REPO_WORKSPACES` 决定时：三个按钮都不显示，写“由 AGENT_MSG_REPO_WORKSPACES 决定”。
- 校验规则见 14.1。浏览用 buildBrowser，传 check、hint、free、global（14.5.1）。Edit 用 `edit()`；`edit()` 本身不改。

**Mirrors**：显示个数和失效个数，按钮 Open 进镜像列表页（图 R3）。
- 每个 manifest 一组：路径、✅ 或 ❌ 加原因，按钮 Change（打开镜像浏览）、Clear。
- 以前记住的普通工作区标 ❌“不是 --mirror 镜像”，并有 How to mirror。
- 有失效的时候，标题栏有 `Clear bad`，一次清掉全部失效的。

### 15.3 镜像规则

- 只接受 `repo init --mirror` 建的、已经 sync 过的镜像：`checkMirror` 要求 `repo.mirror = true`，并且至少有一个项目。
- 拒绝时的原因：
  - 没有 `.repo` 的目录：“不是 repo 镜像”；
  - 有 `.repo` 但不是 mirror：“这是普通 repo 工作区，不能当镜像”，这包括 `--worktree`、partial、depth 工作区；
  - 是 mirror 但没有项目：“镜像里还没有项目，请先 repo sync”。
- 镜像浏览用 buildBrowser 的 `check`：不合格时底部写原因，Use this 不生效，Type path 也一样。是普通工作区时，原因行右边有 How to mirror。
- browse 对象可选字段 `mark(dir)`：镜像浏览传 `looksLikeMirror`，给合格的子目录加 🪞。
  - `looksLikeMirror` 只用 stat：`.repo/manifests.git` 存在，并且顶层至少有一个 `*.git` 目录。真正的判断仍以 `checkMirror` 为准。
  - 每个列表最多查前 200 个子目录。
- 镜像跟着 manifest 走，在申请页就近选。选中合格的镜像会记到这个 manifest（`repo.mirrors[url]`）和 `repo.last`。
- 不新建镜像，也不自动选。上次记住、而且仍然有效的镜像照旧自动带上。

### 15.4 申请页（只改 repoIsolation() 那一段）

图 R4。repo 部分固定三行，必要时多出提示：
1. `📦 Repo workspace  🟢 on`：点了只改这一次。
2. `📂 <工作区会建在哪>`：只显示路径，没有浏览入口。
   - 点了跳到 Settings 页，并定位到 📦 Repo 小节：设 `configuring = true` 和一次性的 `settingsFocus = "repo"`。
   - render 分派是 `browsing`、`picking` 优先，然后 `configuring` 优先于 `proposal`。
   - Settings 的 🔙 Back 回到原来的申请页，草稿在 `drafts` 里不变；每次绘制都重算路径，所以 Settings 里的改动马上显示出来。
   - 根目录不合格时，这一行变成 bad：“工作区根目录不能用：<原因>，在 Settings 里改”。批准时 team.mjs 同样报这个原因。
   - 可用空间低时，下面一行 🔔。
3. `🪞 <路径>` 加 Clear，或 `🪞 none` 加 Pick。点了打开镜像浏览，hint 写“以后用 <manifest> 的团队都用它”。Clear 只清这一次的选择，不动记住的。
   - none 时下面一行 🔔“会从服务器完整下载，更慢、更占空间”（#799）。
   - 记住的镜像失效时，镜像行变成 bad，下面是原因；是普通工作区的话再加 How to mirror。

### 15.5 How to mirror 卡片（repo-view.mjs）

图 R5。从三处打开同一页：镜像浏览页的原因行、镜像列表里的普通工作区、申请页失效的镜像。
- 内容：用这个工作区的真实值填好的命令，一行一条完整命令，前后加中文说明。
- 标题栏有 `📎 Copy`：用 `tmux load-buffer -w -` 复制全部命令（换行分隔），2 秒内显示 Copied 或 Copy failed。
- AI Hub 只显示，不执行。

`mirrorRecipe(ws) => { commands: string[], notes: string[] }`（repo.mjs，只读文件，不跑 repo）：
- `-u`：`<ws>/.repo/manifests.git/config` 的 `remote.origin.url`。
- `-b`：同一文件的 `branch.default.merge`，去掉 `refs/heads/`。
- `-m`：`<ws>/.repo/manifest.xml`。新版 repo 里它是 `<include name="X"/>`，取 X；旧版是符号链接，取链接目标的文件名。
- `-g`：`manifest.groups`，不是 repo 的默认值（空、`default`、`default,platform-<系统>`）时才带上，和工作区一致（实证第 5 条）。
- 目标目录：`$HOME/mirror/<工作区目录名>`，展开成绝对路径。说明里写“目录名只是建议，可以改”。
- 每个值都用单引号转义。读不到的值写成 `<url>` 这样的占位符，notes 里写“这一项读不到，请自己填”。

工作区状态检查：写在拒绝原因下面（dim），同样附 How to mirror：
- `repo.partialclone` 或 `repo.depth`：“这个工作区是 partial/浅克隆，建镜像时借到的对象少，更多要从服务器下载”。
- `.repo` 下有 `*.lock`（只查 `.repo/repo`、`.repo/manifests.git` 和项目 git 目录的顶层）：“这个工作区可能正在 sync，等它结束再建镜像”。
- manifest 地址和领导工作区的不同：“manifest 地址和领导的不同，建出的镜像只有同名项目能借”。

**命令实证结论**（#1067、#1076，测试成员，离线，repo c306084，Git 2.34.1；3 个项目，各两版 1 MiB 随机文件，`-m boards/foo.xml`）：
1. 已同步的普通工作区作 `--reference`，加 `--dissociate`：`repo init --mirror` 和 `repo sync -j8` 都成功。镜像里 manifest 和各项目都没有 alternates，`git fsck --full` 全是 0。
2. 用 GIT_TRACE_PACKFILE 计数，3 个项目从服务器收到的 pack 从 6,295,752 B 降到 0 B，全部从本地借到。
3. 移走原工作区后，新镜像 fsck 全是 0。用新镜像建团队工作区（init、sync、start）也正常：alternates 指向 `新镜像/<项目>.git/objects`，fsck 全是 0。
4. 不带 `--dissociate` 时，镜像的 alternates 指向原工作区的 `.repo/project-objects` 和 `.repo/manifests.git`，仍然依赖原工作区。所以命令必须带它；repo 早于 v1.13.0 时没有这个参数，说明里写先升级 repo。
5. `-g`：原工作区 `-g chip` 只有 kernel 一个项目。镜像带同样的 `-g` 时只取这一个项目，没有项目 pack；不带 `-g` 时取全部 3 个项目，多下载 4,197,169 B。决定：工作区有非默认 groups 时，命令照样带 `-g`，和工作区一致、下载最少；说明里加一句“去掉 -g 可以建全量镜像，但要从服务器多下载”。
6. partial clone 的工作区：命令能成功，也没有 alternates，但项目 pack 等于全量，借不到对象。`--depth=1` 的工作区：manifest 有历史时 `repo init` 失败（Failed to traverse parents）。决定：工作区是 partial 或 depth 时，卡片里的命令不带 `--reference` 和 `--dissociate`，说明改成“这个工作区是 partial/浅克隆，借不到对象，镜像要从服务器完整下载”。

所以卡片的命令有两种：
- 普通工作区：`mkdir -p '<目标>' && cd '<目标>'`，`repo init --mirror -u '<url>' -b '<branch>' -m '<file>' [-g '<groups>'] --reference='<ws>' --dissociate`，`repo sync -j8`。
- partial 或 depth 工作区：同上，但去掉 `--reference` 和 `--dissociate`。

实证脚本在测试成员的临时目录里，没有提交。

### 15.6 Buildroot 缓存

- 不单独设置。`BR2_DL_DIR` 默认是 `<Workspaces 根目录>/buildroot/dl`，`BR2_CCACHE_DIR` 默认是 `<Workspaces 根目录>/buildroot/ccache`，全部团队共享一份，环境变量优先。
- `buildrootEnv()`（repo-settings.mjs）在开成员时按当时生效的根目录生成 export 语句。改了根目录后，新开的成员用新位置，已开的不变。根目录不合格时，用默认根目录下的这两个目录。
- `buildroot` 这个目录名不会和团队工作区重名：团队工作区目录名是 `<领导工作区名>-<sha1前8位>`。
- 旧位置 `${XDG_CACHE_HOME:-~/.cache}/buildroot/{dl,ccache}` 不自动搬。旧目录非空、新目录为空或不存在时，Workspaces 下多一行 wait 提示（B 类），再显示搬的命令（绝对路径、单引号）和 `📎 Copy`。
- team.mjs 给成员的 Buildroot 说明、docs 照此写。

### 15.7 存储格式和迁移

现有设置文件（common.mjs 的 `settingsFile`）里的一个对象：

```json
{ "repo": {
    "workspaces": "~/work/teams",
    "mirrors": { "https://h/manifest.git": { "path": "~/mirror/aosp" }, "ssh://h/old.git": { "path": "" } },
    "last": "~/mirror/aosp" } }
```

- 每个键都可以没有，没有就是默认值。
- 路径存用户写的原样，保留 `~`，用的时候再展开。
- 是否有效每次用时由 `checkMirror` 判断，不存。
- `"path": ""` 表示用户清掉了这个 manifest 的镜像。

迁移，只读旧键、写新键：
- 读的时候：`mirrors = { ...旧 repoMirrors 转成 {path}, ...repo.mirrors }`，新键优先；`last = repo.last ?? 旧 repoMirror`。
- 写的时候：只写整个 `repo` 对象，里面带上合并进来的旧镜像。旧键不删，其他机器上的旧版本照样能读。
- Clear 一个从旧键来的镜像时写 `"path": ""`，免得它从旧键冒回来。
- #998 实现里用过的 `repoWorkspaces` 没有发布过，不迁移。

### 15.8 模块和接口

- **repo-settings.mjs**（新）：
  - `readRepoSettings() => { workspaces: { value, source }, mirrors, last }`，带迁移；
  - `saveRepoSettings(change)`：读整个文件，只替换 `repo`，写临时文件再 rename；
  - `buildrootEnv()`；
  - `oldBuildrootCache() => { from, to, command } | null`。
- **repo-view.mjs**（新，照 retro-view.mjs 从 sidebar.mjs 取 button、ICONS 等）：`repoRows(width)`（设置页小节）、`buildMirrors(height, width)`（镜像列表页）、`buildRecipe(height, width)`（How to mirror）、`repoProposalRows(proposal, draft, width)`（申请页）。
- **repo.mjs**：
  - 已提交：`checkWorkspaceRoot`、`workspaceRoot`（改读 `repo.workspaces`）、`previewWorkspace`、`recordedWorkspaces`、`leaderWorkspaces`、`workspacePath`；
  - 新增：`defaultWorkspaceRoot`、`freeSpace`、`looksLikeMirror`、`mirrorRecipe`、`workspaceState(ws)`；
  - `checkMirror` 返回 `{ ok, note, kind }`，其中 kind 是 `mirror`、`workspace` 或 `none`，用来决定是否显示 How to mirror。
- **team.mjs**：用 `buildrootEnv()`；子命令 `repo-workspaces`（已提交）。
- **sidebar.mjs**：只有这几处，名字给集成团队对照：
  - import；
  - buildSettings 一行 `...repoRows(width)`，加上 `settingsFocus` 定位；
  - `repoIsolation()` 的函数体换成调用 `repoProposalRows`；
  - buildBrowser 的可选字段 `check`、`hint`、`free`、`global`、`mark`；
  - render 分派：configuring 优先于 proposal，加上镜像列表页和卡片页；
  - draw() 里 global 浏览那两行。
- **agent-msg.sh**：PROGRAM_FILES 加 repo-settings.mjs、repo-view.mjs。

### 15.9 安全规则

- Claude 信任键的 trust、untrust、sweep，以及 forget 时的清理，只认旧默认目录 `<state>/workspaces/` 和 `repo-workspaces.list` 里记下的、我们自己建的工作区（14.3，c83146b），不认根目录下的任意路径。
- Low risk 代答比较的是 pane 自己记录的 `@team_worktree`。
- 恢复、删除团队用团队记录里的绝对路径（14.2）。
- 所有复制给用户的命令都用绝对路径、单引号转义，AI Hub 不执行任何一条。

### 15.10 草图

用脚本按显示宽度排过；┆ 是面板最后一列，← 后面是注释。

图 R1：36 列 Settings 页的 📦 Repo 小节（在 📖 Auto-leave browse 之后、🌱 Rules & skills 之前）
```
  📦 Repo                          ┆ ← bold
  Workspaces          set 📂 📝 🔄 ┆ ← 来源 dim；Browse/Edit/Reset 缩成图标
  ~/work/teams                     ┆ ← 路径，太长时中间截断
  1.2T free                        ┆ ← dim；低于 20G 时 wait：🔔 只剩 12G
  buildroot dl, ccache 也在这里    ┆ ← dim，B 类；env 时写“由 BR2_DL_DIR 决定”
  只影响以后新建的团队工作区       ┆ ← dim，B 类
                                   ┆
  Mirrors 2 · 1 bad           Open ┆ ← bad 计数 bad 色；Open 进镜像列表页
```

图 R2：26 列同一小节
```
  📦 Repo                ┆
  Workspaces    📂 📝 🔄 ┆ ← 来源放不下时省掉
  ~/work/teams           ┆
  1.2T free              ┆
  buildroot dl, ccache 也┆
  在这里                 ┆
  只影响以后新建的团队工 ┆
  作区                   ┆
                         ┆
  Mirrors 2 · 1     Open ┆
```

图 R3：36 列镜像列表页
```
 🔙 Back                           ┆
                                   ┆
▌🪞 Mirrors 2            Clear bad ┆ ← 有失效的才有 Clear bad
                                   ┆
  kernel.xml                       ┆ ← manifest 地址末段，bold
  ✅ ~/mirror/aosp                 ┆ ← dim
                     Change  Clear ┆ ← 次要按钮
  board.xml                        ┆
  ❌ ~/work/board                  ┆ ← bad
  不是 --mirror 镜像               ┆ ← bad，B 类
              How to mirror  Clear ┆ ← How to mirror 打开命令卡片
```

图 R4：36 列申请页的 repo 部分，三种情况
```
  📦 Repo workspace          🟢 on ┆ ← 整行可点，只改这一次
  📂 ~/work/teams/kernel-1a…/固件  ┆ ← dim；点了跳到 Settings 的 📦 Repo
  🪞 ~/mirror/aosp           Clear ┆ ← 有镜像；点了打开镜像浏览
                                   ┆
  📦 Repo workspace          🟢 on ┆
  📂 ~/work/teams/kernel-1a…/固件  ┆
  🪞 none                     Pick ┆ ← 无镜像
  🔔 会从服务器完整下载，更慢、    ┆ ← wait（#799）
  更占空间                         ┆
                                   ┆
  📦 Repo workspace          🟢 on ┆
  📂 ~/work/teams/kernel-1a…/固件  ┆
  🪞 ~/work/board            Clear ┆ ← 记住的镜像失效：bad
  ❌ 这是普通 repo 工作区，不能当  ┆ ← bad，B 类
  镜像                             ┆
                     How to mirror ┆ ← 打开命令卡片
```

图 R5：36 列 How to mirror 命令卡片（浏览页、镜像列表、申请页三处打开同一页）
```
 🔙 Back                           ┆
                                   ┆
▌🪞 How to mirror          📎 Copy ┆ ← Copy 复制全部命令
                                   ┆
  用这个工作区建一个 --mirror 镜   ┆ ← B 类说明，dim
  像：对象从本地借，只从服务器补   ┆
  缺的；--dissociate 让镜像拷成    ┆
  自己的，之后原工作区怎么 gc 都   ┆
  不影响它。                       ┆
                                   ┆
  mkdir -p '/home/u/mirror/board'  ┆ ← 命令，bold，按宽度折行
  && cd '/home/u/mirror/board'     ┆
  repo init --mirror -u 'ssh://h/  ┆
  m.git' -b 'main' -m 'board.xml'  ┆
  --reference='/home/u/work/board' ┆
  --dissociate                     ┆
  repo sync -j8                    ┆
                                   ┆
  以后在镜像里定期 repo sync；建   ┆ ← B 类
  好后回申请页点 Pick 选它。repo   ┆
  太旧（没有 --dissociate）时先    ┆
  升级 repo。                      ┆
```

### 15.11 分工

| 文件 | 谁 |
|---|---|
| repo-settings.mjs、repo-view.mjs、repo.mjs、team.mjs、sidebar.mjs、agent-msg.sh、repo-demo.sh、claude-trust.mjs、docs/agent-msg.md | 研发 |
| tests/repo-root.sh、repo-reference.sh、repo-trust.sh、repo-screens.sh、repo-demo.sh、repo.sh、repo-fixture.bash | 测试 |
| 本文、CI | 架构 |

### 15.12 测试和完成标准

新用例要先在旧代码上失败；全部用临时 HOME、XDG_CONFIG_HOME、状态目录和 CLAUDE_CONFIG_DIR。要覆盖：
- 根目录：设置生效、环境变量优先、非法路径被拒、旧团队恢复用原路径、两个团队同时建、Settings 页 Browse/Edit/Reset。
- 申请页 📂 行跳到 Settings 的 Repo 小节，Back 回来草稿不变、路径刷新。
- Buildroot 两个目录跟着根目录走，环境变量优先；有旧缓存时出现提示和 Copy，复制出的命令能执行，含空格路径也行。
- 镜像：
  - `--mirror` 能选，列表里有 🪞；
  - 空镜像被拒；
  - 普通工作区（含 `--worktree`、partial、depth）被拒，并出现 How to mirror；
  - 命令里的值读得对；有非默认 groups 时带 `-g`，默认时不带；partial 或 depth 工作区的命令不带 `--reference` 和 `--dissociate`；
  - 三种状态提示；
  - 镜像列表页的 Change、Clear、Clear bad；
  - 旧键迁移，Clear 能压住旧键。
- trust 和清理只认我们建的工作区。
- 26、36、60 列和 NO_COLOR 下都对齐。

最终提交上测试成员只跑：repo*.sh、restore.sh、sidebar.sh、tmux-missing.sh、syntax.sh 和 `git diff --check`。

### 15.13 实现时的偏差（研发 #1083，架构已确认）

1. 隔离关掉时，申请页在开关下面留一行 dim“团队和领导共用这个目录…”（shared 时加“建议隔离”）。15.4 原来说“并进 Open 上方的说明”，但那段代码在 buildTeam，不在这次可以改的范围。
2. 记住的镜像失效时，这次按“没有镜像”打开，不挡 Open。镜像行是红的，并写出原因。用户自己 Pick 的坏镜像仍然挡 Open。理由：记住的镜像坏了不是用户这一次的操作造成的，不该让申请打不开。
3. 镜像浏览页的 workspaceState 提示放在 hint（dim）里，在拒绝原因行的上面。
4. browse 对象多一个可选字段 `action(dir)`：放在拒绝原因行右边的按钮，用来放 How to mirror。sidebar.mjs 另外还改了 codeVersion 的监视列表（加 repo-view.mjs，不然改了它侧边栏不会重载），并在 export 行加了 repo-view.mjs 要用的名字。
5. `checkWorkspaceRoot` 拒绝含控制字符的路径，因为路径会进成员的启动命令。`workspaceState` 只认 git 自己的 `.lock` 文件名，因为 `.repo/repo` 里本来就有 `run_tests.uv.lock`。

## 16. CI 修复：任务文件只有一个写者（#1248）

CI run 50373528191 里 repo-fail.sh「解析」用例两个平台都失败，本机通过。查到两个原因：

1. **产品问题（Ubuntu 的失败）**：§1 定的是任务文件“只有一个写者（工作进程）”，但实现里 `openWorkspace()` 在 spawn 成功后还写了一次（`writeJob({...loadJob(id), open, pid})`），和刚启动的工作进程同时写。`writeJob` 两边都用同一个 `<id>.json.tmp`：一方先 rename 走了，另一方 rename 就 `ENOENT`。工作进程里这次写发生在进度回调中，于是 `syncWorkspace` 带着 `ENOENT ... rename` 失败在 init 步（日志里正好是“同步失败：ENOENT: no such file or directory, rename '…/sync/<id>.json.tmp'”）。另外 load-再写 还可能把工作进程刚写的 failed 覆盖回 syncing。坏 XML 本身由 repo 在 sync 阶段报错（`error parsing manifest … local_manifests/extra.xml`，见 macOS 日志），与 repo 版本无关：local_manifests 只在 init 之后的命令里读，所以断言 `sync` 不变。
   修法：
   - `openWorkspace()` 在 spawn 成功后**不再写任务文件**。`build()` 开始时立即 `writeJob({...job, pid: process.pid})`，在任何别的事之前。spawn 失败时（工作进程根本没起来）仍由 open 写 failed，这时没有第二个写者。
   - `writeJob` 的临时文件名带进程号：`<id>.json.<pid>.tmp`（同 integration.mjs），即使以后再有两个写者也只会“后写者赢”，不会抛错。
   - `cancel` 的规则不变：pid 为 0 且不到 5 秒时报“同步正在启动”。
2. **测试问题（macOS 的失败）**：给组长的通知 #14 停在假 agent 的输入框里，一直没有 `<<GOT`，于是后面的失败通知 #15 排在它后面，30 秒内到不了。tests/fake-agent.mjs 按每次 `data` 事件把输入切成 `\x1b[200~`/`\x1b[201~`；较长的粘贴在 macOS 的 pty 上会分几次读到，结束标记若被切在两次读之间就认不出来，`pasting` 一直为 true，之后所有回车都被当作粘贴里的字符忽略。真实的 Claude/Codex 会处理被切开的转义序列，所以这是假 agent 的问题，不是投递的问题。
   修法：fake-agent.mjs 把每次 `data` 末尾可能是 `\x1b[20` 前缀的未完成转义序列留到下一次再拼起来处理。

分工：repo.mjs、team.mjs → 研发；tests/fake-agent.mjs 和验证 → 测试。断言一律不放宽。

实现：19e95be、b56c45d（研发）、4a4cd3b（测试）。与上面的不同：open 在 spawn **之前**再写一次任务文件，存下 settle 返回的申请（原来靠 spawn 之后那次写）；这时工作进程还没起来，仍然只有一个写者。测试在本机 pty 里复现了结束标记被切开后回车全部失效，修好后十种切法和逐字节输入都和整块输入一致；CI 没记录当次的实际切分位置。

## 17. CI 修复：macOS 上投递越来越慢（#1290）

§16 第 2 条的推断（粘贴结束标记被切开或被丢）被诊断 run 50391468866（分支 diag/repo隔离-macos-paste）否定：假组长每次都完整收到 `\e[200~…\e[201~`，从没处于“粘贴中”；但从粘贴到回车的间隔一条比一条长（0.5、0.9、1.4、3.6、7.4、13.5、17、29 秒），「解析」那条通知粘贴进去后回车始终没来。history 里也没有 stuck，只是 deliver 一直没跑完。

根因（产品问题）：agent-msg.sh `box_text()` 用 `rest=${ABOVE//[!$'\n']/}` 数光标上面有几行。这个替换对多字节文本是平方级的：本机 bash 5.1、C.UTF-8 下，屏幕上 10/40/89 行中文分别要 24/314/1675 毫秒（macOS 的 runner 更慢）。deliver 粘贴后每 0.2 秒 `read_screen && holds` 一次（最多 20 次），按回车后 `submitted` 又每 0.2 秒查一次（最多 15 次），每次都走 box_text，屏幕被中文填满后一条消息就要几十秒。真实用户的面板满是中文时同样会慢，不只是测试问题。

修法：parse_screen 已经读到光标行号 y，把它存成 `CURSOR_Y`，box_text 用 `cursor=$((CURSOR_Y + 2))`，不再对整屏做替换（ABOVE 每行前面一个换行，换行数正好是 y）。其余逻辑不变。

验证：新增测试 tests/box-speed.sh：私有 tmux 里一个 300×120 的面板写满中文、光标在最后的输入框，`agent-msg.sh` 的 read_screen+holds 跑 10 次总共少于 2 秒；旧代码应明显超过（先在旧代码上看到失败）。ci.yml 把它加进 main 组。

分工：agent-msg.sh → 研发（agent-msg.sh 也被投递修复队改过，本次只动 parse_screen 和 box_text 两处）；tests/box-speed.sh → 测试；ci.yml → 架构。

## 18. 两个团队同时打开同一个 Claude 专家时的竞态（#1344）

集成第十五轮 repo-root.sh 偶发失败：“打开成员失败：ENOTEMPTY, Directory not empty: '…/state/experts/<id>'”。repo-root.sh 同时批准甲组、乙组，两个都有 Claude 专家「架构」；两个同步工作进程各自在打开成员时调用 experts.mjs `expertOptions()`，对同一个 `state/experts/<id>` 做 `rmSync` → `mkdirSync` → 写 plugin.json → `cpSync` skills。一个在删的同时另一个在往里写，`rmSync` 就报 ENOTEMPTY。用户连续批准两个带同一专家的团队（repo 或 git 隔离都一样）也会遇到，是产品问题。

修法（只改 `expertOptions()` 里 Claude 分支建插件目录那几行）：
1. 先在 `experts/<id>.<pid>.tmp` 里建好完整内容（先 `rmSync` 这个临时目录，它只属于本进程）。
2. 把现有的 `experts/<id>` rename 成 `experts/<id>.<pid>.old`（不存在则跳过）。
3. 把临时目录 rename 成 `experts/<id>`。若失败且错误是 ENOTEMPTY/EEXIST（别的进程刚放好了一份同样的内容），删掉自己的临时目录，用它那份。
4. 删掉 `experts/<id>.<pid>.old`（`force: true`）。
每一步都是原子的 rename 或只动自己的目录，不会再出现两个进程删写同一目录。插件目录只在 agent 启动时读，第 2、3 步之间极短的缺失不影响已在运行的 agent。

验证：tests/experts-race.sh：临时 HOME/XDG/状态目录里放一个带 skills 的 Claude 专家，8 个 node 进程同时各调用 `expertOptions()` 30 次，全部不抛错，最后 `experts/<id>` 内容完整（plugin.json、skills 都在），没有残留的 `.tmp`、`.old`。旧代码上应能看到 ENOTEMPTY 或 ENOENT。加进 CI 的 team 组。

分工：experts.mjs → 研发（这个文件 dotfiles开发 的模型功能也改过，只动这几行）；tests/experts-race.sh → 测试；ci.yml → 架构。

## 19. 取消同步后点 [Close] 落空（#1380）

集成第十六轮 macOS 的 repo.sh 连续两次失败在 `close_job 'canceled'`：点了「取消组」卡片的 [Close]，20 秒后卡片还在，卡片上也没有 “working…”（说明点击根本没触发 `syncAction`）。

根因：点 [Cancel] 后，侧边栏 `syncAction` 给卡片加一行 “working…”，等 `team cancel` 整个跑完才去掉。而 `cancel()` 先把任务写成 canceled，再用 `tell` 通知领导；通知在 macOS 上要好几秒。于是卡片已经显示 “🚫 canceled” 和 [Close]，下面还多着一行 “working…”。测试（以及真实用户）这时点 [Close]：按当时屏幕算出的行号发出点击，等侧边栏处理时通知刚好完成，“working…” 那行没了，[Close] 上移一行，点击落在卡片下边的空行上，什么也没发生。不是 Close 删不掉文件，也和默认提案卡片（集成验证，在下方）无关。上一轮能过只是时机不同。

修法（只改 sidebar.mjs 的 syncAction/syncRows 几行）：`syncBusy` 从 Set 改成 Map：job id → 点击时任务的 status。卡片上 “working…” 只在任务 status 还等于点击时的 status 时显示；status 一变（如 syncing → canceled），状态本身就是反馈，不再显示 “working…”，按钮位置随之稳定。命令结束后若有错误，照旧显示错误。

验证：repo.sh 在 `wait_for '🚫 canceled'` 之后立刻断言卡片里没有 “working…”，再 `close_job`。先在旧代码上看能否看到失败（Linux 上通知可能太快，看不到要如实说）。相关测试：repo.sh、repo-cancel.sh、repo-fail.sh。

分工：sidebar.mjs → 研发（只动这几行）；tests/repo.sh → 测试。

## 20. repo 测试的两种偶发：别的测试让侧边栏重启、点击时布局还在变（#1394）

集成验证报了两次偶发，重跑都能过：

1. 第十六轮 repo.sh："'🚀 Open 2' did not appear"，屏幕回到主页，只有「内核」的卡片，没有集成验证卡片。原因：evolve.sh 第 210 行为测“改代码后侧边栏自动重启”去 `touch "$PROGRAM_DIR/markdown.mjs"`，而这个 PROGRAM_DIR 是整个检出目录。同一检出里所有侧边栏（并行跑的其他测试的、用户自己的）都会看到 .mjs 变了而重启，重启后回到主页，打开着的提案页就丢了。集成日志里 evolve.sh（06:46:59–06:48:40）和 repo.sh（06:47:40–06:48:55）正好重叠。test.sh 早就为同一个问题先把程序复制到临时目录再 touch（test.sh 第 22–29 行），evolve.sh 漏了。
2. 第十八轮 repo-screens.sh 第 275 行：重新打开侧边栏、resize 到 112 列后点 '🔧 Settings'，结果打开了集成验证提案（点卡片任意处都会打开它）。这时没有别的测试 touch .mjs。最可能的原因和 §19 同类：`click` 按某一刻的截屏算行号，侧边栏随后又按新宽度或新内容重画，行号对应的已是提案卡片。没能在本机复现，这一条是推断。

不改 integration.mjs：连带提出和卡片顺序（连带提案排在领导自己的后面）都是对的；测试也不预先写 integration.json 屏蔽它，repo 测试照样要在有它的情况下点对。

修法（只改测试）：
- evolve.sh：照 test.sh 的做法，在 source team-fixture.bash 之后、start_sidebar_team 之前，把 `agents/experts` 和 agent-msg 程序目录复制进 `$TEST_DIR/agents/...`，把 PROGRAM_DIR 指向这份副本，于是 touch 只让本测试的侧边栏重启。
- repo-fixture.bash 的 `click`：算行号前先等屏幕稳定，连续两次截屏（间隔 0.2 秒）一样才算，最多等 10 秒；算出行号后照旧发点击。`click_action` 同样处理。不放宽任何断言。

验证：evolve.sh 跑一次；在它跑到 touch 的同时并行跑 repo.sh，确认 repo.sh 不再受影响（旧 evolve.sh 上先看能否让 repo.sh 失败）。repo.sh、repo-screens.sh、repo-cancel.sh 各跑一次。

分工：tests/evolve.sh → 研发（只动复制 PROGRAM_DIR 那几行）；tests/repo-fixture.bash → 测试。

## 21. repo 测试不再有「集成验证」连带卡片（#1539）

§20 让 click 等画面稳定，但 CI 50432487632（main 623395c）macOS repo-screens.sh 第 275 行又停在「集成验证」的申请页（New team 集成验证 2/2），和第十六、十八轮同一类。原因是 offerIntegration() 在领导的第一个隔离团队打开时连带提出「集成验证」，这张卡片在 repo 测试里一直挂着没人处理。具体哪一下点击把它打开没能确定；repo 测试不测连带提出，所以不在测试里绕它，直接不让它出现。

设计（与集成验证架构 %32 商定，见 team/集成验证 b6120c3 的 docs/integration-design.md §4.3）：
- integration.mjs `offerIntegration()`：紧接 `if (!isolated || team === INTEGRATION_TEAM) return "";` 之后加一行，注释照抄：
  `if (process.env.AGENT_MSG_NO_INTEGRATION_OFFER === "1") return ""; // tests only: see 4.3 in docs/integration-design.md`
  只有值为 "1" 才生效；不写 integration.json，不改别处。不设时产品行为不变。
- tests/repo-fixture.bash：在第 26 行的 export 里加 `AGENT_MSG_NO_INTEGRATION_OFFER=1`。它在 `t new-session` 之前，tmux 服务器启动时把这时的环境放进全局环境，侧边栏、成员和同步进程都继承。再在 new-session 之后 `t set-environment -g AGENT_MSG_NO_INTEGRATION_OFFER 1`，确定不受 tmux 版本影响。
- team.sh、integration.sh 专门测连带提出，不设；restore.sh 开隔离团队但不点侧边栏，不设。
- 文档：docs/agent-msg.md「集成验证」的“默认会被提出”一条加一句（架构已改）。

验证（断言不放宽）：
1. repo-root.sh 在第二个隔离团队（乙组）打开之后，断言侧边栏屏幕上和 queue.json 的申请（或 `msg list --all`，如果它列出申请）里都没有「集成验证」，并断言 `t show-environment -g AGENT_MSG_NO_INTEGRATION_OFFER` 是 1。
2. integration.sh 原有的连带提出断言照旧要过（不设时行为没变）；team.sh 也跑一次。
3. repo-screens.sh 连跑 3 次，repo.sh、repo-root.sh 各 2 次；syntax.sh；git diff --check main...HEAD。

分工：测试成员这时已关、正在补回，按领导 #1539 改由研发做：integration.mjs、tests/repo-fixture.bash、tests/repo-root.sh 都归研发，测试也由研发跑。docs → 架构。

## 22. 镜像改坏后点 Open 落空：`missing row: 🚀 Open 2`（#1770）

CI 50456319087 第一次（main c39f5e8）macOS repo-fail.sh 在「损坏」一例失败。和滚动、👥 Agents 标签无关。repo-fail.sh 末尾的 移走/损坏 循环先把镜像（或它的 manifests.git/config）挪走，再点 Open，好测 team open 的第二次校验。但侧边栏每次重画（refresh 约 1 秒一次）都会在 repo-view.mjs 里重新 checkMirror，镜像坏了就把 draft.badMirror 设上，「🚀 Open 2」变成灰的「🚀 Open」，点了也不动。只要挪走和点击之间有一次重画，wait_for 还看得见旧画面，stable_view 却已经读到新画面，于是报错。§20 的 stable_view 至少多等 0.2 秒，把这个窗口拉长了。

设计（只改测试，产品不改，断言不放宽）：
- tests/repo-fail.sh 的 移走/损坏 循环：先 `wait_for '🚀 Open 2'`，取侧边栏的 `#{pane_pid}`，确认它的命令行里有 `sidebar.mjs`（不是就 fail），然后 `kill -STOP` 让侧边栏暂停，再挪走镜像、`approve`，之后 `kill -CONT`。暂停时画面不变，click 读到的就是挪走之前画的那一屏，侧边栏恢复后先处理已经到达的点击（按最后一次画的行和按钮），这时还认为镜像是好的，于是交给 team open，由它报「不能用」。
- approve 失败时也要先 `kill -CONT` 再退出，不留停着的进程：`(approve) || { kill -CONT "$pid"; exit 1; }`。
- 只停这个测试自己私有 tmux 里的侧边栏进程，不动别的进程。
- 后面的 `wait_for '不能用'` 和 retry_open 照旧，证明报错来自 team open（侧边栏自己的提示是「镜像不对…」）。

验证：repo-fail.sh 连跑 3 次；syntax.sh；git diff --check main...HEAD。

分工：tests/repo-fail.sh → 研发；跑测试 → 测试-2；docs → 架构。

修订（#1821）：原先用 `ps -o comm=` 判断是不是 node，CI 50464746635 的 Ubuntu 上 node 的 comm 是线程名 `MainThread`，判断失败。改看命令行：`ps -o args= -p "$pid"` 含 `sidebar.mjs`。Linux 的 procps 和 macOS 的 ps 都支持 `-o args=`，显示完整命令行（侧边栏 pane 直接执行 `"$node" .../sidebar.mjs`，pane_pid 就是它）。保护不变：pid 仍取自本测试私有 tmux 里侧边栏 pane 的 `#{pane_pid}`，只停这一个进程。分工同上：tests/repo-fail.sh → 研发；跑 repo-fail.sh 3 次 → 测试-2。
