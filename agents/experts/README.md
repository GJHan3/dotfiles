# 专家

组队时可以直接选用的成员：它的专长说明、技能、MCP 和模型都事先配好。用法见 [docs/agent-msg.md](../../docs/agent-msg.md)。

每个专家是一个文件夹，文件夹名就是专家的名字。放在这里的会进仓库，换电脑也能用；只给自己用的放在本机的 `~/.config/agent-msg/experts/`，两处有同名的以本机为准。

```
代码审查/
├ expert.json       必填
├ instructions.md   专长说明，加进它的系统提示
├ skills/           只给它用的技能，每个技能一个文件夹，里面放 SKILL.md
└ mcp.json          只给它用的 MCP，格式 {"mcpServers": {...}}
```

`expert.json` 的字段都可以省略：

| 字段 | 含义 |
|---|---|
| `type` | 目前只支持 `claude`，因为只有它能为单次运行加载技能 |
| `description` | 一句话介绍，领导组队时靠它挑人 |
| `role` | 默认职责，组队时可以改 |
| `model` | 模型，例如 `opus`、`sonnet` |
| `access` | 默认权限：`ask`、`auto` 或 `full`，组队时可以改 |

- 这里的仓库是公开的：不要放密钥或公司内部资料。MCP 需要的密钥在 `mcp.json` 里写成 `${变量名}`，放在本机的环境变量里，例如 `~/.zsh.secrets`。
- 专家用的技能和 MCP 只在它自己的会话里加载，不影响你平时用的 Claude；它仍然有 agent-msg，能和团队通信。
- 改了文件夹里的内容，下次打开这个专家时生效。
