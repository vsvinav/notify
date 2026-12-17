import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";

export const DV_SCRIPT = join(homedir(), ".copilot", "dv", "bin", "dv");

// A reply consisting of the single word STOP, in any question, is the emergency stop.
export function isStopReply(answers: Record<string, string[]> | undefined): boolean {
  if (!answers) return false;
  return Object.values(answers).some(values => values.length === 1 && values[0].trim().toUpperCase() === "STOP");
}

export function runDvStop(script = DV_SCRIPT): Promise<boolean> {
  return new Promise(resolve => {
    execFile(script, ["stop"], { timeout: 10_000 }, error => resolve(!error));
  });
}

// Indirection so tests can stub the kill switch without touching the real script.
export const killSwitch = { run: runDvStop };
