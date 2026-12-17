import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, writeFile, chmod, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isStopReply, runDvStop } from "../dist/killswitch.js";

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

test("runDvStop runs the dv script with 'stop' and reports success", async () => {
  const dir = await mkdtemp(join(tmpdir(), "dv-"));
  const script = join(dir, "dv");
  const marker = join(dir, "called");
  await writeFile(script, `#!/bin/sh\necho "$1" > "${marker}"\n`);
  await chmod(script, 0o700);
  assert.equal(await runDvStop(script), "stopped");
  assert.equal((await readFile(marker, "utf8")).trim(), "stop");
});

test("runDvStop reports a missing script", async () => {
  assert.equal(await runDvStop("/nonexistent/dv"), "missing");
});

test("runDvStop reports a failing script", async () => {
  const dir = await mkdtemp(join(tmpdir(), "dv-"));
  const script = join(dir, "dv");
  await writeFile(script, "#!/bin/sh\nexit 1\n");
  await chmod(script, 0o700);
  assert.equal(await runDvStop(script), "failed");
});
