import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { Question } from "./protocol.ts";

/// A persona declares its stop command by placing an executable at this path. Run with no arguments.
export function stopCommandPath(persona: string, home = homedir()): string {
  return join(home, "Library", "Application Support", "Notify", "personas", persona, "stop");
}

const isStop = (value: string) => value.trim().toUpperCase() === "STOP";

// A reply consisting of the single word STOP, in any question, is the emergency stop,
// unless the question itself offered "Stop" as one of its options.
export function isStopReply(answers: Record<string, string[]> | undefined, questions: Question[] = []): boolean {
  if (!answers) return false;
  if (questions.some(question => question.options.some(option => isStop(option.label)))) return false;
  return Object.values(answers).some(values => values.length === 1 && isStop(values[0]));
}

export type StopResult = "stopped" | "missing" | "failed";

export function runStop(persona: string, home?: string): Promise<StopResult> {
  return new Promise(resolve => {
    execFile(stopCommandPath(persona, home), [], { timeout: 10_000 }, error => {
      if (!error) resolve("stopped");
      else resolve((error as NodeJS.ErrnoException).code === "ENOENT" ? "missing" : "failed");
    });
  });
}

// Indirection so tests can stub the kill switch without touching the real command.
export const killSwitch = { run: runStop };
