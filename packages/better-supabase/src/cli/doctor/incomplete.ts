import type { ResolvedConfig } from "../../config/index.ts";
import type { RestatedProbe } from "../restated-probe.ts";
import type { DoctorContext, Finding, FindingInput, Rule } from "./rules.ts";

import { probeRestatedReport } from "../restated-probe.ts";

/**
 * How far a check got when it stopped early (BS252). `checked` of `total`
 * counts what the check looks at, when it counts it.
 */
export interface IncompleteCheck {
  /** The code of the check that did not finish. */
  readonly check: string;
  /**
   * `time-limit` and `work-limit`: the check reached its own limit. `timeout`:
   * a request it needed took too long. `unreachable`: a request failed.
   * `truncated`: it lists only part of what it found.
   */
  readonly reason:
    | "time-limit"
    | "work-limit"
    | "timeout"
    | "unreachable"
    | "truncated";
  readonly checked?: number;
  readonly total?: number;
}

/**
 * BS252: a check that stopped before it looked at everything. A rule returns a
 * finding with `incomplete` set, and `checkRule` reports it under this code in
 * the rule's place, so a CI run can tell "nothing found" from "did not
 * finish".
 */
export const INCOMPLETE_CHECK: Rule = {
  code: "BS252",
  severity: "info",
  title: "A doctor check did not finish",
  description:
    "A check stopped before it looked at everything: it reached its time limit or its work limit, a request it needed timed out or failed, or it lists only part of what it found. The finding names the check as its target and says how much it checked of how much, why it stopped, and how to run it to completion or leave it out (`--ignore <code>`). The JSON report carries the same facts in the finding's `incomplete` object, and `summary.incomplete` counts them. It is a hint (info), and an error under `tooling.doctor.strict`, so a strict CI run fails instead of passing on a partial check. `--ignore BS252` drops these findings.",
  // checkRule reports an incomplete check itself; there is nothing to check.
  check: () => [],
};

/**
 * The finding for a rule's input with `incomplete` set: BS252, with the rule's
 * code (and the input's target after a colon) as the target.
 */
export function incompleteFinding(
  rule: Pick<Rule, "code">,
  input: FindingInput & { readonly incomplete: IncompleteCheck },
  context: Pick<DoctorContext, "config">,
  docsUrl: string,
): Finding {
  return {
    ...input,
    code: INCOMPLETE_CHECK.code,
    severity: context.config.doctor.strict ? "error" : "info",
    title: INCOMPLETE_CHECK.title,
    help: `${docsUrl}#${INCOMPLETE_CHECK.code.toLowerCase()}`,
    target:
      input.target === undefined ? rule.code : `${rule.code}:${input.target}`,
    incomplete: input.incomplete,
  };
}

const seconds = (ms: number): string => `${(ms / 1000).toFixed(1)} s`;

/** The BS252 input for a BS427 probe that stopped before it decided every entry. */
export function stoppedProbe(
  probe: RestatedProbe,
  budgetMs: number,
): FindingInput[] {
  if (probe.stopped === undefined) {
    return [];
  }

  const limit =
    probe.stopped === "time"
      ? `its ${seconds(budgetMs)} limit (tooling.doctor.probeBudgetMs)`
      : `its limit of ${String(probe.trials)} trial renders`;

  const rest = `so it does not know whether the other ${String(probe.total - probe.settled)} repeat a default`;

  // The entries the first render read with a fallback of another value need
  // no trial, so they are decided even when no trial ran.
  const byFallback =
    probe.verdicts.differs === 0
      ? ""
      : ` (${String(probe.verdicts.differs)} of them by the fallback the first render read them with)`;

  // A first render that takes the whole budget leaves no time for a trial;
  // saying "0 of N" alone would hide that the project is what is slow.
  const progress =
    probe.trials === 0
      ? probe.settled === 0
        ? `BS427 spent ${seconds(probe.baseMs)} on the first render of the blocks, past ${limit}, so it tried none of the ${String(probe.total)} block and record type entries`
        : `BS427 spent ${seconds(probe.baseMs)} on the first render of the blocks, past ${limit}, so it ran no trial render and decided ${String(probe.settled)} of the ${String(probe.total)} block and record type entries by the fallback that render read them with, ${rest}`
      : `BS427 decided ${String(probe.settled)} of the ${String(probe.total)} block and record type entries${byFallback} in ${String(probe.trials)} trial renders (${seconds(probe.elapsedMs)}, ${seconds(probe.baseMs)} of it on the first render) before ${limit}, ${rest}`;

  return [
    {
      message: `${progress}. Set tooling.doctor.probeBudgetMs to 0 to check every entry, or pass --ignore BS427 to skip the check.`,
      incomplete: {
        check: "BS427",
        reason: probe.stopped === "time" ? "time-limit" : "work-limit",
        checked: probe.settled,
        total: probe.total,
      },
    },
  ];
}

/**
 * The BS427 probe under `tooling.doctor.probeBudgetMs` (`0` lifts both of its
 * limits), with the notes doctor reports in place of the entries it could not
 * decide: a BS252 input when it stopped early, or one finding on `blocks` when
 * it could not render them.
 */
export async function doctorProbe(
  config: ResolvedConfig,
): Promise<{
  readonly entries: RestatedProbe["entries"];
  readonly notes: FindingInput[];
}> {
  const budgetMs = config.doctor.probeBudgetMs;

  try {
    const probe = await probeRestatedReport(
      config,
      budgetMs === 0 ? { maxRenders: Infinity } : { budgetMs },
    );

    return { entries: probe.entries, notes: stoppedProbe(probe, budgetMs) };
  } catch (error) {
    const reason = error instanceof Error ? error.message : String(error);

    return {
      entries: [],
      notes: [
        {
          message: `Doctor could not render the blocks to check which block entries repeat a default, so it reports none of them: ${reason}`,
          target: "blocks",
        },
      ],
    };
  }
}
