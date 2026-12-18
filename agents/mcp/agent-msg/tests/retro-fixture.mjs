// Both retrospectives and skills are exercised through the CLI and standard MCP transport.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const [, , team, lead] = process.argv;
const state = process.env.AGENT_MSG_STATE_DIR;
const cli = fileURLToPath(new URL("../agent-msg.sh", import.meta.url));
const read = (path) => JSON.parse(readFileSync(path, "utf8"));
const msg = (...args) => execFileSync(cli, args, { encoding: "utf8" });
const file = (round) => state + "/retros/" + team + "/" + round + ".json";

function call(name, args, error = false, from = lead) {
  const params = { name, arguments: { from, ...args } };
  const input = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params }) + "\n";
  const reply = JSON.parse(execFileSync(cli, ["mcp"], { input, encoding: "utf8" }));
  assert.equal(reply.result?.isError, error, JSON.stringify({ params, reply }));
  return reply.result.content[0].text;
}

async function waitFor(check, description) {
  for (let i = 0; i < 100; i++) {
    if (check()) return;
    await delay(100);
  }
  assert.fail("Timed out waiting for " + description);
}

export { call, cli, file, msg, read, state, waitFor };
