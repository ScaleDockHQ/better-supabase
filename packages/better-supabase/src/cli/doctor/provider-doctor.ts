import { execFile } from "node:child_process";
import { resolve } from "node:path";

import type { FindingInput, Rule } from "./rules.ts";

import { isRecord } from "../guards.ts";

const SEVERITIES = new Set(["error", "warning", "info"]);
const DEFAULT_PROVIDER_DOCTOR_TIMEOUT_MS = 60_000;

function run(
  command: readonly string[],
  cwd: string,
  timeoutMs: number,
  signal: AbortSignal | undefined,
): Promise<{ readonly stdout: string } | { readonly failure: string }> {
  const [file, ...args] = command;

  if (file === undefined) {
    return Promise.resolve({ failure: "the command is empty" });
  }

  return new Promise((done) => {
    execFile(
      file,
      args,
      {
        cwd,
        timeout: timeoutMs,
        maxBuffer: 16 * 1024 * 1024,
        ...(signal ? { signal } : {}),
      },
      (error, stdout) => {
        // A provider doctor exits non-zero when it has findings, so the output
        // decides; only a missing or empty output is a failure.
        if (error?.killed === true) {
          done({
            failure: `it did not finish within ${String(timeoutMs)} ms; raise authorization.doctor.timeoutMs`,
          });
        } else if (stdout.trim() === "") {
          done({ failure: error?.message ?? "it printed nothing" });
        } else {
          done({ stdout });
        }
      },
    );
  });
}

/** The findings in a provider doctor's JSON: `{ findings: [...] }` or a list. */
export function providerFindings(stdout: string): FindingInput[] | undefined {
  let parsed: unknown;

  try {
    parsed = JSON.parse(stdout);
  } catch {
    return undefined;
  }

  const list = Array.isArray(parsed)
    ? parsed
    : isRecord(parsed)
      ? parsed["findings"]
      : undefined;

  if (!Array.isArray(list)) {
    return undefined;
  }

  const found: FindingInput[] = [];

  // SAFETY: Array.isArray narrowed `list` to any[]; each entry is checked below.
  for (const entry of list as unknown[]) {
    if (
      !isRecord(entry) ||
      typeof entry["code"] !== "string" ||
      typeof entry["message"] !== "string"
    ) {
      return undefined;
    }

    const where = entry["target"];

    const given = entry["severity"];

    // SAFETY: SEVERITIES holds exactly these three strings.
    const severity =
      typeof given === "string" && SEVERITIES.has(given)
        ? (given as "error" | "warning" | "info")
        : "warning";

    found.push({
      severity,
      title:
        typeof entry["title"] === "string" ? entry["title"] : entry["code"],
      message: entry["message"],
      // The provider's own code leads the target, so each finding keeps its own
      // baseline entry under the one BS705 code.
      target:
        typeof where === "string" ? `${entry["code"]} ${where}` : entry["code"],
      ...(typeof entry["help"] === "string" ? { help: entry["help"] } : {}),
    });
  }

  return found;
}

export async function providerDoctor(
  context: Parameters<Rule["check"]>[0],
  signal?: AbortSignal,
): Promise<FindingInput[]> {
  const doctor = context.config.authorization?.doctor;
  const command = doctor?.command;

  if (command === undefined) {
    return [];
  }

  const cwd =
    doctor?.cwd === undefined
      ? context.config.root
      : resolve(context.config.root, doctor.cwd);

  const result = await run(
    command,
    cwd,
    doctor?.timeoutMs ?? DEFAULT_PROVIDER_DOCTOR_TIMEOUT_MS,
    signal,
  );

  if ("failure" in result) {
    return [
      {
        message: `The authorization provider's doctor (${command.join(" ")}) gave no findings: ${result.failure}.`,
        target: command.join(" "),
      },
    ];
  }

  return (
    providerFindings(result.stdout) ?? [
      {
        message: `The authorization provider's doctor (${command.join(" ")}) printed JSON that is not { findings: [{ code, message }] }.`,
        target: command.join(" "),
      },
    ]
  );
}

export const PROVIDER_DOCTOR_RULES: readonly Rule[] = [
  {
    code: "BS705",
    severity: "warning",
    title: "The authorization provider's doctor reports a finding",
    description:
      "When `authorization.doctor.command` is set, doctor runs it in the project root (or in `authorization.doctor.cwd`, resolved relative to the project root, for at most `authorization.doctor.timeoutMs`, 60000 by default; a timeout is a finding that names the setting) and reads `{ findings: [{ code, severity?, title?, message, target?, help? }] }` from its output. Each finding is reported under BS705 with the provider's code first in its target, and the baseline can accept it like any other finding.",
    check: (context) => context.providerDoctor ?? providerDoctor(context),
  },
];
