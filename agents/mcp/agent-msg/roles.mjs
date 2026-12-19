// Which type of agent a team member gets. The architect and developers are Claude, all other
// roles Codex: an agent of the other type finds more problems when it checks the work.

import { accessSync, constants, statSync } from "node:fs";
import { delimiter, join } from "node:path";

export const DEVELOPERS = /架构|研发|开发|实现|architect|develop|implement|engineer|coder/i;
export const OTHERS = /测试|审查|审美|评审|组长|验证|test|review|qa|lead|coordinat/i;
// Testers, for the rules of a team that are meant for them, see rules.mjs.
export const TESTERS = /测试|test|qa/i;
// For the model of a member, see models.mjs: who only runs checks counts as a tester there.
export const VERIFIERS = /验证|verif/i;
export const REVIEWERS = /审查|评审|review/i;
export const DESIGNERS = /审美|设计|界面|design|\bui\b|\bux\b/i;
export const LEADS = /组长|lead|coordinat/i;
const TYPES = ["claude", "codex"];

// The name says the role first; only a name that says nothing leaves it to the role.
export function typeForRole({ name = "", role = "" } = {}) {
  if (DEVELOPERS.test(name)) return "claude";
  if (OTHERS.test(name)) return "codex";
  return DEVELOPERS.test(role) ? "claude" : "codex";
}

const runnable = (path) => {
  try {
    accessSync(path, constants.X_OK);
    return statSync(path).isFile();
  } catch {
    return false;
  }
};

// The types whose program is in PATH and can be run.
export function installedTypes(path = process.env.PATH ?? "") {
  const dirs = path.split(delimiter).filter(Boolean);
  return new Set(TYPES.filter((type) => dirs.some((dir) => runnable(join(dir, type)))));
}

// The type of a member: what the leader or the user asked for, as it is; else the type of its
// expert or of its role, or the other type when only that one is installed.
export function memberType({ asked, expertType, member = {}, installed = installedTypes() }) {
  if (asked) return asked;
  const type = expertType || typeForRole(member);
  const other = TYPES.find((each) => each !== type);
  return !installed.has(type) && installed.has(other) ? other : type;
}
