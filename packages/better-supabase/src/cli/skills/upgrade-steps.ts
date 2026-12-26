import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";

import { compareVersions } from "../peers.ts";

/** Where the upgrade steps live inside a `skills/` folder. */
export const UPGRADES_DIR = "better-supabase/upgrades";

/** A step's folder: `<from>-to-<to>`, both `major.minor`. */
const STEP_FOLDER = /^(\d+\.\d+)-to-(\d+\.\d+)$/;

/** The frontmatter of an `upgrades/<from>-to-<to>/instructions.md`. */
export interface UpgradeStep {
  /** The `major.minor` before the release. */
  readonly from: string;
  /** The `major.minor` that asks for the change. */
  readonly to: string;
  /** What an app has to change, by a stable id, in the order of the file. */
  readonly breaking: Readonly<Record<string, string>>;
  /** Commands that rewrite code for this step, in the order to run them. */
  readonly codemods: readonly string[];
}

export interface UpgradeStepFile extends UpgradeStep {
  /** Relative to the `skills/` folder, with `/` separators. */
  readonly file: string;
}

/** An instructions file whose frontmatter does not have the step shape. */
export class UpgradeStepError extends Error {
  constructor(file: string, problem: string) {
    super(`${file}: ${problem}`);
    this.name = "UpgradeStepError";
  }
}

const QUOTED = /^"(?:[^"\\]|\\.)*"$/;

/**
 * Reads a step's frontmatter. It takes one shape, so no YAML parser is needed:
 * `from` and `to` as quoted versions, `breaking` as a map of kebab-case ids to
 * quoted sentences, and `codemods` as `[]` or a list of quoted commands.
 */
export function parseUpgradeStep(file: string, text: string): UpgradeStep {
  const fail = (problem: string): never => {
    throw new UpgradeStepError(file, problem);
  };

  const block = /^---\r?\n([\s\S]*?)\r?\n---\r?\n/.exec(text)?.[1];

  if (block === undefined) {
    return fail("has no frontmatter between --- lines");
  }

  const quoted = (value: string, line: string): string => {
    if (!QUOTED.test(value)) {
      return fail(`"${line.trim()}" needs a double-quoted value`);
    }

    // SAFETY: QUOTED only matches a JSON string.
    return JSON.parse(value) as string;
  };

  const versions = new Map<string, string>();
  const breaking: Record<string, string> = {};
  const codemods: string[] = [];
  let list: string | undefined;

  for (const line of block.split(/\r?\n/)) {
    const field = /^([a-z]+):\s*(.*)$/.exec(line);
    const entry = /^ {2}([a-z0-9]+(?:-[a-z0-9]+)*):\s*(.*)$/.exec(line);
    const item = /^ {2}- (.*)$/.exec(line);

    if (field?.[1] === "from" || field?.[1] === "to") {
      versions.set(field[1], quoted(field[2] ?? "", line));
      list = undefined;
    } else if (field?.[1] === "breaking" && field[2] === "") {
      list = "breaking";
    } else if (
      field?.[1] === "codemods" &&
      /^(?:\[\])?$/.test(field[2] ?? "")
    ) {
      list = field[2] === "" ? "codemods" : undefined;
      versions.set("codemods", "");
    } else if (list === "breaking" && entry?.[1] !== undefined) {
      breaking[entry[1]] = quoted(entry[2] ?? "", line);
    } else if (list === "codemods" && item) {
      codemods.push(quoted(item[1] ?? "", line));
    } else {
      return fail(`"${line.trim()}" is not a field this file may have`);
    }
  }

  const from = versions.get("from") ?? fail('has no "from" version');
  const to = versions.get("to") ?? fail('has no "to" version');

  if (Object.keys(breaking).length === 0) {
    return fail('has no entry under "breaking"');
  }

  if (!versions.has("codemods")) {
    return fail('has no "codemods" list; write [] when there is none');
  }

  return { from, to, breaking, codemods };
}

/** Every upgrade step under `root` (a `skills/` folder), oldest first. */
export async function upgradeSteps(root: string): Promise<UpgradeStepFile[]> {
  const folder = join(root, UPGRADES_DIR);
  const steps: UpgradeStepFile[] = [];

  for (const name of existsSync(folder) ? await readdir(folder) : []) {
    const file = `${UPGRADES_DIR}/${name}/instructions.md`;
    const match = STEP_FOLDER.exec(name);

    if (!match) {
      throw new UpgradeStepError(
        `${UPGRADES_DIR}/${name}`,
        "a step folder is named <from>-to-<to>, such as 0.122-to-0.123",
      );
    }

    const step = parseUpgradeStep(
      file,
      await readFile(join(root, file), "utf-8"),
    );

    if (step.from !== match[1] || step.to !== match[2]) {
      throw new UpgradeStepError(
        file,
        `the frontmatter says ${step.from} to ${step.to}, the folder ${name}`,
      );
    }

    steps.push({ ...step, file });
  }

  return steps.toSorted((a, b) => compareVersions(a.to, b.to) ?? 0);
}

/** `major.minor` of a version: `0.123.1` is `0.123`. */
export const minorOf = (version: string): string =>
  version.replace(/^v/, "").split(".").slice(0, 2).join(".");

/**
 * The steps an app walks from `from` to `to`, oldest first. A breaking change
 * ships in a minor, so patch versions don't count: from 0.122.3 the first step
 * is the one to 0.123.
 */
export function stepsBetween<T extends UpgradeStep>(
  steps: readonly T[],
  from: string,
  to: string,
): T[] {
  const start = minorOf(from);
  const end = minorOf(to);

  return steps.filter(
    (step) =>
      (compareVersions(step.to, start) ?? 0) > 0 &&
      (compareVersions(step.to, end) ?? 1) <= 0,
  );
}
