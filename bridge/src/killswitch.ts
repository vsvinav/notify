import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { Question } from "./protocol.ts";

export const DV_SCRIPT = join(homedir(), ".copilot", "dv", "bin", "dv");

const isStop = (value: string) => value.trim().toUpperCase() === "STOP";

// A reply consisting of the single word STOP, in any question, is the emergency stop,
// unless the question itself offered "Stop" as one of its options.
export function isStopReply(answers: Record<string, string[]> | undefined, questions: Question[] = []): boolean {
  if (!answers) return false;
  if (questions.some(question => question.options.some(option => isStop(option.label)))) return false;
  return Object.values(answers).some(values => values.length === 1 && isStop(values[0]));
}

export type StopResult = "stopped" | "missing" | "failed";

export function runDvStop(script = DV_SCRIPT): Promise<StopResult> {
  return new Promise(resolve => {
    execFile(script, ["stop"], { timeout: 10_000 }, error => {
      if (!error) resolve("stopped");
      else resolve((error as NodeJS.ErrnoException).code === "ENOENT" ? "missing" : "failed");
    });
  });
}

// Indirection so tests can stub the kill switch without touching the real script.
export const killSwitch = { run: runDvStop };
