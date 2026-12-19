#!/usr/bin/env bash
# Tests models.mjs (#1079): which model and effort a new member gets, the arguments for them,
# the lists of models, the checks, and errors on the screen. Fake claude and codex answer
# --version, --help and "codex debug models" in the formats of the real ones; nothing reads or
# writes the user's ~/.codex or ~/.claude. test.sh runs it; it also runs on its own. No tmux.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-models.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
fail() {
  echo "models test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg models test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}
mkdir -p "${TEST_DIR}/bin" "${TEST_DIR}/home" "${TEST_DIR}/config/agent-msg" "${TEST_DIR}/state" "${TEST_DIR}/codex" "${TEST_DIR}/claude"
export HOME="${TEST_DIR}/home" XDG_CONFIG_HOME="${TEST_DIR}/config" AGENT_MSG_STATE_DIR="${TEST_DIR}/state"
export CODEX_HOME="${TEST_DIR}/codex" CLAUDE_CONFIG_DIR="${TEST_DIR}/claude" PATH="${TEST_DIR}/bin:${PATH}"
unset TMUX TMUX_PANE

# Stand-ins for claude and codex, see fake-model-cli.sh. Here "codex debug models" also has a new
# model that models.json does not know, and a hidden one.
"${PROGRAM_DIR}/tests/fake-model-cli.sh" "${TEST_DIR}/bin"
levels() { local out="" level; for level in "$@"; do out+="${out:+,}{\"effort\":\"${level}\",\"description\":\"x\"}"; done; echo "[$out]"; }
model() { printf '{"slug":"%s","display_name":"%s","default_reasoning_level":"%s","supported_reasoning_levels":%s,"visibility":"%s","priority":%s}' "$@"; }
export FAKE_CODEX_MODELS="${TEST_DIR}/codex-models.json"
printf '{"models":[%s,%s,%s,%s,%s]}\n' \
  "$(model gpt-6.3-astra GPT-6.3-Astra medium "$(levels low medium high xhigh max)" list 1)" \
  "$(model gpt-6.2-sol GPT-6.2-Sol medium "$(levels low medium high)" list 3)" \
  "$(model gpt-6-luna GPT-6-Luna medium "$(levels low medium)" list 8)" \
  "$(model gpt-7-nova GPT-7-Nova medium "$(levels low medium high)" list 2)" \
  "$(model gpt-hidden-x Hidden low "$(levels low)" hide 99)" >"$FAKE_CODEX_MODELS"

# js <what> <script>: runs a module with the exports of models.mjs as "m", node:assert as
# "assert", and eq(a, b, what) for a deep equality with a readable message.
js() {
  local what=$1 output
  output="$(MODULE="${PROGRAM_DIR}/models.mjs" WHAT="$what" node --input-type=module -e "
    const m = await import(process.env.MODULE);
    const assert = (await import('node:assert')).default;
    const eq = (a, b, what) => assert.deepStrictEqual(a, b, \`\${what}: expected \${JSON.stringify(b)}, got \${JSON.stringify(a)}\`);
    $2
  " 2>&1)" || fail "${what}: ${output}"
}

# The list in the repository: relative tiers, which the top of the file says are not prices.
js "models.json" '
  const { readFileSync } = await import("node:fs");
  const list = JSON.parse(readFileSync(process.env.MODULE.replace(/models\.mjs$/, "models.json"), "utf8"));
  assert.match(JSON.stringify(list.note ?? ""), /相对档位，非官方价格/, "the note on tiers");
  const tier = (type, id) => list[type].find((entry) => entry.id === id)?.tier;
  for (const [type, order] of [["claude", ["fable", "opus", "sonnet"]], ["codex", ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-luna"]]])
    for (let i = 1; i < order.length; i++)
      assert.ok(tier(type, order[i - 1]) > tier(type, order[i]), `${order[i - 1]} (${tier(type, order[i - 1])}) above ${order[i]} (${tier(type, order[i])})`);
  const opus = list.claude.find((entry) => entry.id === "opus");
  for (const key of ["architect", "developer"]) assert.ok(opus.recommend?.includes(key), `opus is recommended for ${key}`);
  assert.ok(Array.isArray(list.errors) && list.errors.length, "patterns of model errors");
  for (const pattern of list.errors) new RegExp(pattern, "i");
  for (const type of ["claude", "codex"]) assert.ok(list.efforts?.[type]?.includes("low"), `efforts of ${type}`);
'

# #1085: without a "models" setting only the tester gets a cheaper model; all else is Default.
js "the defaults" '
  eq(m.DEFAULT_MODELS, { tester: { codex: { model: "gpt-6.2-sol", effort: "low" }, claude: { model: "sonnet", effort: "low" } } }, "DEFAULT_MODELS");
'

# Order: this time only, the expert, the settings, the agent itself. "" is Default.
js "modelFor" '
  const pick = (args) => { const { model, effort } = m.modelFor(args); return { model, effort }; };
  const none = {};
  eq(pick({ key: "tester", type: "codex", settings: none }), { model: "gpt-6.2-sol", effort: "low" }, "a tester without settings, Codex");
  eq(pick({ key: "tester", type: "claude", settings: none }), { model: "sonnet", effort: "low" }, "a tester without settings, Claude");
  for (const key of ["architect", "developer", "reviewer", "designer", "lead", "other"])
    for (const type of ["claude", "codex"]) {
      const got = m.modelFor({ key, type, settings: none });
      eq({ model: got.model, effort: got.effort, source: got.source }, { model: "", effort: "", source: "default" }, `${key} as ${type} without settings`);
    }
  const settings = { models: { developer: { claude: { model: "opus", effort: "high" } }, tester: { codex: { model: "gpt-6-luna", effort: "" } }, reviewer: { codex: { model: "", effort: "high" } } } };
  eq(m.modelFor({ key: "developer", type: "claude", settings }), { model: "opus", effort: "high", source: "settings" }, "a setting");
  eq(pick({ key: "developer", type: "codex", settings }), { model: "", effort: "" }, "the other type of the role is not set");
  eq(pick({ key: "tester", type: "codex", settings }), { model: "gpt-6-luna", effort: "" }, "a model without an effort");
  eq(pick({ key: "tester", type: "claude", settings }), { model: "", effort: "" }, "with a models setting, a role that is not in it is Default");
  eq(pick({ key: "reviewer", type: "codex", settings }).model, "", "an empty model is Default");
  const expert = { name: "专家", type: "claude", model: "sonnet", effort: "max" };
  eq(m.modelFor({ key: "developer", type: "claude", expert, settings }), { model: "sonnet", effort: "max", source: "expert" }, "the expert before the settings");
  eq(pick({ key: "developer", type: "codex", expert, settings: none }), { model: "", effort: "" }, "an expert of another type does not count");
  const once = { model: "fable", effort: "low" };
  eq(m.modelFor({ key: "developer", type: "claude", expert, once, settings }), { model: "fable", effort: "low", source: "once" }, "this time only, before the expert");
  eq(m.modelFor({ key: "tester", type: "codex", once: { model: "", effort: "" }, settings: none }), { model: "", effort: "", source: "once" }, "Default this time only");
'

# The arguments: none for Default, and only those that this version of the CLI has.
js "modelArgs" '
  eq(await m.modelArgs("claude", { model: "sonnet", effort: "low" }), ["--model", "sonnet", "--effort", "low"], "Claude");
  eq(await m.modelArgs("claude", { model: "opus", effort: "" }), ["--model", "opus"], "Claude without an effort");
  eq(await m.modelArgs("claude", { model: "", effort: "" }), [], "Claude, Default");
  const codex = await m.modelArgs("codex", { model: "gpt-6.2-sol", effort: "low" });
  eq(codex.slice(0, 3), ["-m", "gpt-6.2-sol", "-c"], "Codex");
  assert.match(codex[3] ?? "", /^model_reasoning_effort="?low"?$/, `the effort of Codex: ${JSON.stringify(codex)}`);
  eq(codex.length, 4, "nothing more for Codex");
  eq(await m.modelArgs("codex", { model: "", effort: "" }), [], "Codex, Default");
  eq(await m.modelArgs("agy", { model: "x", effort: "low" }), [], "agy");
  eq(await m.cliSupports("claude"), { model: true, effort: true }, "what Claude supports");
'
FAKE_CLAUDE_OLD=1 js "a Claude without --effort" '
  eq(await m.cliSupports("claude"), { model: true, effort: false }, "what the older Claude supports");
  eq(await m.modelArgs("claude", { model: "sonnet", effort: "low" }), ["--model", "sonnet"], "no --effort that it would refuse");
'

# The list of Codex models: models.json until "codex debug models" was read, then its models
# with the tiers of models.json, without hidden ones. A broken cache or CLI keeps models.json.
js "the lists" '
  const ids = async (type) => (await m.catalog(type)).map(({ id }) => id);
  assert.ok((await ids("codex")).includes("gpt-6.2-sol"), "the Codex list before it was read");
  assert.ok((await ids("claude")).includes("opus"), "the Claude list");
  await m.refreshCodexCatalog();
  const list = await m.catalog("codex");
  const entry = (id) => list.find((each) => each.id === id);
  assert.ok(entry("gpt-7-nova"), `a model that only the CLI knows: ${JSON.stringify(list)}`);
  assert.ok(!(entry("gpt-7-nova").tier >= 1), "it has no tier");
  assert.ok(!entry("gpt-hidden-x"), "a hidden model is not offered");
  assert.ok(entry("gpt-6.2-sol").tier >= 1, "the tier from models.json");
  eq(entry("gpt-6.2-sol").efforts, ["low", "medium", "high"], "the efforts of a model");
  assert.ok(entry("gpt-6.2-sol").tier > entry("gpt-6-luna").tier, "sol above luna");
'
[[ -s "${AGENT_MSG_STATE_DIR}/models-codex.json" ]] || fail "the list of Codex models is not kept in the state"

# Checks before a member starts: unknown models, and efforts that a model does not have.
js "checkModel" '
  const check = async (type, model, effort = "") => m.checkModel(type, { model, effort });
  const chinese = /[\u4e00-\u9fff]/;
  for (const [type, model, effort] of [["codex", "gpt-6.2-sol", "low"], ["codex", "", ""], ["claude", "opus", "high"], ["claude", "claude-opus-5-5", ""], ["claude", "", ""]])
    assert.ok((await check(type, model, effort)).ok, `${type} ${model || "Default"} ${effort} is fine`);
  for (const [type, model] of [["codex", "gpt-nope"], ["claude", "gpt-6.2-sol"]]) {
    const { ok, note } = await check(type, model);
    assert.ok(!ok, `${type} does not know ${model}`);
    assert.match(note ?? "", chinese, `a note in Chinese on ${model}`);
  }
  const { note } = await check("codex", "gpt-6-luna", "max");
  assert.match(note ?? "", /medium/, `an effort that the model does not have names one it has: ${note}`);
'
printf 'not json' >"${AGENT_MSG_STATE_DIR}/models-codex.json"
js "a broken list" '
  const ids = (await m.catalog("codex")).map(({ id }) => id);
  assert.ok(ids.includes("gpt-6.2-sol") && ids.includes("gpt-6-luna"), `models.json, when the kept list is broken: ${ids}`);
'
rm -f "${AGENT_MSG_STATE_DIR}/models-codex.json"
FAKE_CODEX_FAIL=1 js "a failing CLI" '
  await m.refreshCodexCatalog();
  const ids = (await m.catalog("codex")).map(({ id }) => id);
  assert.ok(ids.includes("gpt-6.2-sol"), `models.json, when codex debug models fails: ${ids}`);
'

# Errors on the screen of a member that just started.
js "modelProblem" '
  const screen = (...lines) => lines.join("\n");
  assert.match(m.modelProblem(screen("Starting…", "Error: model \"gpt-nope\" not found", "")), /not found/, "a missing model");
  assert.match(m.modelProblem(screen("API Error: invalid model: fable-x")), /invalid model/i, "an invalid model");
  assert.match(m.modelProblem(screen("You don'"'"'t have access to this model")), /access/, "no access");
  eq(m.modelProblem(screen("╭────╮", "│ >  │", "╰────╯", "? for shortcuts")), "", "a screen without errors");
'

echo "agent-msg models tests passed"
