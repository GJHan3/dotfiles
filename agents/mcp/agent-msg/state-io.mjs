// Writing the state files of agent-msg: whole files at once, and a lock for the files that
// several processes read, change and write back.
import { mkdirSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { basename } from "node:path";
import { readJson } from "./common.mjs";

// Writes text to path through a temporary file of this process: `${path}.${process.pid}.tmp`,
// then rename. options as writeFileSync's (mode). Two processes never share a temporary file.
export function writeAtomic(path, text, options) {
  const temporary = `${path}.${process.pid}.tmp`;
  writeFileSync(temporary, text, options);
  renameSync(temporary, path);
}

// The lock of a file is the directory `${path}.lock`, as mkdir is atomic: whoever reads, changes
// and writes the file does so while holding it, so that one never writes back what it read
// before another one wrote. One older than 30 seconds was left by a process that ended, and
// goes. Waiting more than 10 seconds throws. Locks may nest, teams.json outside plans.json, but
// a file is never locked again inside its own lock: that waits 10 seconds and throws.
const LOCK_STALE_MS = 30000;
const LOCK_WAIT_MS = 10000;
// Takes the lock if it can: true, or false to wait and try again.
function tryLock(lock, start, message) {
  try {
    mkdirSync(lock);
    return true;
  } catch (error) {
    if (error.code !== "EEXIST") throw error;
    const since = statSync(lock, { throwIfNoEntry: false })?.mtimeMs;
    if (since !== undefined && Date.now() - since > LOCK_STALE_MS) rmSync(lock, { recursive: true, force: true });
    else if (Date.now() - start > LOCK_WAIT_MS) throw new Error(message);
    return false;
  }
}
const lockMessage = (path) => `${basename(path)} is locked by another process`;

// fn may be async; returns what it returns.
export async function withFileLock(path, fn, message = lockMessage(path)) {
  const lock = `${path}.lock`;
  for (const start = Date.now(); !tryLock(lock, start, message); ) await new Promise((resolve) => setTimeout(resolve, 50));
  try {
    return await fn();
  } finally {
    rmSync(lock, { recursive: true, force: true });
  }
}

// The same for a fn that is not async: it waits without giving up the thread.
const pause = new Int32Array(new SharedArrayBuffer(4));
export function withFileLockSync(path, fn, message = lockMessage(path)) {
  const lock = `${path}.lock`;
  for (const start = Date.now(); !tryLock(lock, start, message); ) Atomics.wait(pause, 0, 0, 50);
  try {
    return fn();
  } finally {
    rmSync(lock, { recursive: true, force: true });
  }
}

// Under the lock of path: change(what it holds, or fallback), written back as JSON; returns the
// result. indent as JSON.stringify's, mode as writeFileSync's.
export function updateJson(path, fallback, change, { mode, indent } = {}) {
  return withFileLockSync(path, () => {
    const result = change(readJson(path, fallback));
    writeAtomic(path, JSON.stringify(result, null, indent), mode === undefined ? undefined : { mode });
    return result;
  });
}
