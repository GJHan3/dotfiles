---
name: review-checklist
description: Checklist for reviewing a code change. Use it when you review changes for correctness, edge cases, tests and readability.
---

# 代码审查清单

1. 改动和目的一致吗？有没有顺手改了无关的东西？
2. 错误处理：失败、超时、空值、并发时会怎样？
3. 边界：空列表、一个元素、很大的输入、特殊字符和中文。
4. 测试：新行为有测试吗？测试会在旧代码上失败吗？
5. 安全：外部输入有没有经过检查，有没有泄露密钥或个人信息。
6. 可读性：命名、注释和项目里的习惯一致吗？
