#!/usr/bin/env bash
# Tests which type of agent a member gets (roles.mjs) and the types of the experts that come
# with agent-msg: developers and the architect are Claude, all other roles Codex, so that the
# other type checks the work. test.sh runs it; it also runs on its own. No tmux is needed.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-roles.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
fail() {
  echo "roles test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg roles test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}
expect() { [[ "$2" == "$3" ]] || fail "$1: expected '$3', got: $2"; }
# roles <expression>: the value of a JavaScript expression with the exports of roles.mjs.
roles() {
  MODULE="${PROGRAM_DIR}/roles.mjs" EXPRESSION="$1" node --input-type=module -e '
    const roles = await import(process.env.MODULE);
    const value = new Function(...Object.keys(roles), `return (${process.env.EXPRESSION});`)(...Object.values(roles));
    console.log(value instanceof Set ? [...value].sort().join(",") : value);' 2>&1
}
# expect_value <label> <expression> <expected>: the expression goes in as a plain argument,
# never written inside "$( )": bash 3.2 (macOS) brace-expands a word like
# "$(roles "f({ a: 1, b: 2 })")", as if the inner quotes had ended the outer ones, and passes
# f( a: 1) and f( b: 2 ) as two arguments.
expect_value() { expect "$1" "$(roles "$2")" "$3"; }

# The name says the role first.
for name in 架构 研发 开发 前端开发; do
  expect_value "type for $name" "typeForRole({ name: '$name', role: '' })" claude
done
for name in 测试 审查 界面审美 组长; do
  expect_value "type for $name" "typeForRole({ name: '$name', role: '' })" codex
done
# A name that says nothing: the role decides.
expect_value "a neutral name that implements" "typeForRole({ name: '小王', role: '实现登录接口' })" claude
expect_value "a neutral name that develops" "typeForRole({ name: '小王', role: '负责开发页面' })" claude
expect_value "a neutral name that checks" "typeForRole({ name: '小王', role: '检查文档是否完整' })" codex
expect_value "nothing at all" "typeForRole({})" codex
# A name of another role wins over a role that mentions developers.
expect_value "a tester that checks developers" "typeForRole({ name: '测试', role: '检查研发的改动' })" codex

# What was asked is kept, even if it is not installed; else the default, or the other type
# when the default is not installed.
both="new Set(['claude', 'codex'])"
expect_value "asked" "memberType({ asked: 'claude', member: { name: '测试', role: 'x' }, installed: $both })" claude
expect_value "asked, not installed" "memberType({ asked: 'codex', member: { name: '研发', role: 'x' }, installed: new Set(['claude']) })" codex
expect_value "the type of an expert" "memberType({ expertType: 'codex', member: { name: '研发', role: 'x' }, installed: $both })" codex
expect_value "by the role" "memberType({ member: { name: '测试', role: 'x' }, installed: $both })" codex
expect_value "by the role" "memberType({ member: { name: '研发', role: 'x' }, installed: $both })" claude
expect_value "no Codex" "memberType({ member: { name: '测试', role: 'x' }, installed: new Set(['claude']) })" claude
expect_value "no Codex, an expert" "memberType({ expertType: 'codex', member: { name: '组长', role: 'x' }, installed: new Set(['claude']) })" claude
expect_value "no Claude" "memberType({ member: { name: '研发', role: 'x' }, installed: new Set(['codex']) })" codex

# What is installed: programs in PATH that can be run.
mkdir -p "${TEST_DIR}/a" "${TEST_DIR}/b"
printf '#!/bin/sh\n' >"${TEST_DIR}/a/claude"
printf '#!/bin/sh\n' >"${TEST_DIR}/b/codex"
chmod +x "${TEST_DIR}/a/claude" "${TEST_DIR}/b/codex"
printf '#!/bin/sh\n' >"${TEST_DIR}/a/codex" # cannot be run
expect_value "installed" "installedTypes('${TEST_DIR}/a')" claude
expect_value "installed in two folders" "installedTypes('${TEST_DIR}/a:${TEST_DIR}/b')" claude,codex
expect_value "nothing installed" "installedTypes('${TEST_DIR}/nothing')" ''

# The experts that come with agent-msg, as list_experts shows them.
listed="$(XDG_CONFIG_HOME="${TEST_DIR}/config" "${PROGRAM_DIR}/agent-msg.sh" experts 2>&1 | cut -f 1,2)"
for expert in 架构$'\t'claude 组长$'\t'codex 界面审美$'\t'codex 代码审查$'\t'codex; do
  [[ $'\n'"$listed"$'\n' == *$'\n'"$expert"$'\n'* ]] || fail "expert '${expert//$'\t'/ }' is not listed so: $listed"
done
# #886: the built-in architect and lead run only related tests and leave the full suite to integration.
for expert in 架构 组长; do
  for phrase in '只跑和本次改动相关的测试' '全套测试只在集成合并后跑一次'; do
    grep -Fq "$phrase" "${PROGRAM_DIR}/../../experts/${expert}/instructions.md" || fail "${expert} instructions lack: ${phrase}"
  done
done
echo "agent-msg roles tests passed"
