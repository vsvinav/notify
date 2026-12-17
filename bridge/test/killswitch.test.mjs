import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, mkdir, writeFile, chmod, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isStopReply, runStop, stopCommandPath } from "../dist/killswitch.js";

test("isStopReply matches only an exact STOP answer", () => {
  assert.equal(isStopReply({ a: ["STOP"] }), true);
  assert.equal(isStopReply({ a: [" stop "] }), true);
  assert.equal(isStopReply({ a: ["STOP", "B"] }), false);
  assert.equal(isStopReply({ a: ["Stop the build"] }), false);
  assert.equal(isStopReply(undefined), false);
});

test("isStopReply ignores STOP when it is one of the offered option labels", () => {
  const questions = [{ id: "choice", text: "", multiple: false, allowFreeform: false, options: [{ label: "Stop", description: "" }] }];
  assert.equal(isStopReply({ choice: ["STOP"] }, questions), false);
  assert.equal(isStopReply({ choice: ["STOP"] }, []), true);
});

async function home(persona, body, mode = 0o700) {
  const dir = await mkdtemp(join(tmpdir(), "notify-home-"));
  const command = stopCommandPath(persona, dir);
  await mkdir(join(command, ".."), { recursive: true });
  await writeFile(command, body);
  await chmod(command, mode);
  return dir;
}

test("stopCommandPath is fixed per persona under the Notify support folder", () => {
  assert.equal(stopCommandPath("ops-bot", "/h"), "/h/Library/Application Support/Notify/personas/ops-bot/stop");
});

test("runStop runs the persona's stop command with no arguments and reports success", async () => {
  const dir = await mkdtemp(join(tmpdir(), "notify-marker-"));
  const marker = join(dir, "called");
  const h = await home("ops-bot", `#!/bin/sh\necho "argc=$#" > "${marker}"\n`);
  assert.equal(await runStop("ops-bot", h), "stopped");
  assert.equal((await readFile(marker, "utf8")).trim(), "argc=0");
});

test("runStop reports a persona without a stop command", async () => {
  const h = await home("ops-bot", "#!/bin/sh\nexit 0\n");
  assert.equal(await runStop("other", h), "missing");
});

test("runStop treats a non-executable stop file as missing", async () => {
  const h = await home("ops-bot", "#!/bin/sh\nexit 0\n", 0o644);
  assert.equal(await runStop("ops-bot", h), "missing");
});

test("runStop reports a failing stop command", async () => {
  const h = await home("ops-bot", "#!/bin/sh\nexit 1\n");
  assert.equal(await runStop("ops-bot", h), "failed");
});
