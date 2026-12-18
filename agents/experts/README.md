# 专家

组队时可以直接选用的成员：它的专长说明、技能、MCP 和模型都事先配好。用法见 [docs/agent-msg.md](../../docs/agent-msg.md)。

`架构` 和 `组长` 是团队的内置角色：每个新团队自动带一个架构，领导要求时再加一个专门的组长，不能像其他专家那样随意选用。改它们的做法，就在本机放一份同名的文件夹。

`集成负责人` 和 `架构`、`组长` 一样是内置角色：它是「集成验证」团队的架构兼组长，领导申请名为「集成验证」的团队时由 agent-msg 自动加上，不能写进名单。和它搭配的 `验证员` 是普通专家。见 [docs/agent-msg.md](../../docs/agent-msg.md) 的“集成验证团队”。

每个专家是一个文件夹，文件夹名就是专家的名字。放在这里的会进仓库，换电脑也能用；只给自己用的放在本机的 `~/.config/agent-msg/experts/`，两处有同名的以本机为准。

```
代码审查/
├ expert.json       必填
├ instructions.md   专长说明，加进它的系统提示
├ skills/           只给它用的技能，每个技能一个文件夹，里面放 SKILL.md
└ mcp.json          只给它用的 MCP，格式 {"mcpServers": {...}}
```

## 添加一个专家

以“数据库”专家为例，只给自己用，所以放在本机：

1. 新建文件夹，名字就是专家的名字：

   ```sh
   mkdir -p ~/.config/agent-msg/experts/数据库/skills
   ```

2. 写 `expert.json`，至少写一句介绍，领导靠它挑人：

   ```json
   {
     "type": "claude",
     "description": "设计表结构、写和优化 SQL，只用只读账号查数据",
     "role": "负责数据库相关的设计和查询，改表结构前先说明影响",
     "model": "opus",
     "access": "auto"
   }
   ```

3. 写 `instructions.md`：它的工作方法和注意事项，像给新同事的交接说明。

4. 需要技能就放进 `skills/`，每个技能一个文件夹，里面是 `SKILL.md`，开头写 `name` 和 `description`。已有的技能可以直接复制过来，例如从 `~/.agents/skills/`。

5. 需要 MCP 就写 `mcp.json`，格式和 Claude 的 `.mcp.json` 一样；密钥写成 `${变量名}`：

   ```json
   {
     "mcpServers": {
       "postgres": {
         "command": "npx",
         "args": ["-y", "@modelcontextprotocol/server-postgres"],
         "env": { "DATABASE_URL": "${DATABASE_URL}" }
       }
     }
   }
   ```

   然后把 `export DATABASE_URL=...` 写进 `~/.zsh.secrets`，并重新打开终端。

6. 检查：运行 `agent-msg experts`，应该列出“数据库”。然后让领导组队，或在申请页点 `选专家` 选它。

改了专家的文件，下次打开这个专家时生效，不用重启任何东西。想放进仓库给所有电脑用，就把文件夹放在 `agents/experts/` 下并提交，但不要放密钥和公司内部资料。

## 文件说明

`expert.json` 的字段都可以省略：

| 字段 | 含义 |
|---|---|
| `type` | `claude` 或 `codex`，两者能加载的内容不同，见下表。省略时是 `claude`。按团队的规则，架构、开发、研发类专家用 `claude`，测试、审查、界面审美、组长等其他角色用 `codex`（另一种类型检查更容易发现问题），所以自带专家里架构是 `claude`，组长、界面审美、代码审查是 `codex`。专家的类型没装、另一种装了时，组队时改用另一种。Gemini（agy）不能当团队成员，所以没有 Gemini 专家 |
| `description` | 一句话介绍，领导组队时靠它挑人 |
| `role` | 默认职责，组队时可以改 |
| `model` | 模型，例如 `opus`、`sonnet`；只在成员的类型和专家相同时生效，优先于设置页 `🤖 Models` 里按角色的默认，申请页上的 `Model` 再优先于它 |
| `effort` | 思考强度：`low`、`medium`、`high`、`xhigh` 或 `max`；Claude 加 `--effort`，Codex 写进专家配置档的 `model_reasoning_effort`。和 `model` 一样只在类型相同时生效 |
| `access` | 默认权限：`ask`、`auto` 或 `full`，组队时可以改 |
| `architect` | `true` 表示它担任团队的架构，代替内置的 `架构`，例如 `集成负责人`。一般不用写 |

两种 agent 能为单次运行加载的内容不同：

| | Claude | Codex |
|---|---|---|
| 专长说明 | 加进系统提示 | 加进开发者说明（Codex 配置档） |
| 技能 | 直接加载 | 直接加载，你原有的技能也在 |
| `mcp.json` | 加载 | 加载 |
| 模型 | 支持 | 支持 |
| 强度（`effort`） | 支持 | 支持 |

Codex 专家有一个自己的 Codex 目录，放在 `~/.local/state/agent-msg/codex/` 下：里面除了技能，都是指向 `~/.codex` 的软链接，所以登录、设置和对话记录都和你平时的 Codex 共用，在专家里确认的设置也会存进你的主配置。专长说明和 MCP 写在这个目录的配置档里，每次打开专家时重写；`${变量名}` 写的密钥由 Codex 从环境变量传给 MCP，不会写进配置档。

- 这里的仓库是公开的：不要放密钥或公司内部资料。MCP 需要的密钥在 `mcp.json` 里写成 `${变量名}`，放在本机的环境变量里，例如 `~/.zsh.secrets`。
- 专家用的技能和 MCP 只在它自己的会话里加载，不影响你平时用的 Claude；它仍然有 agent-msg，能和团队通信。
- 改了文件夹里的内容，下次打开这个专家时生效。
