import type { RestatedProbe } from "../restated-probe.ts";
import type { DoctorContext, Finding, FindingInput, Rule } from "./rules.ts";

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

/** The BS252 input for a BS427 probe that stopped before it tried every entry. */
export function stoppedProbe(
  probe: RestatedProbe,
  budgetMs: number,
): FindingInput[] {
  if (probe.stopped === undefined) {
    return [];
  }

  const limit =
    probe.stopped === "time"
      ? `its ${String(budgetMs / 1000)} s limit (tooling.doctor.probeBudgetMs)`
      : `its limit of ${String(probe.checked)} trial renders`;

  return [
    {
      message: `BS427 rendered the blocks without ${String(probe.checked)} of the ${String(probe.total)} block and record type entries before ${limit}, so it does not know whether the other ${String(probe.total - probe.checked)} repeat a default. Set tooling.doctor.probeBudgetMs to 0 to check every entry, or pass --ignore BS427 to skip the check.`,
      incomplete: {
        check: "BS427",
        reason: probe.stopped === "time" ? "time-limit" : "work-limit",
        checked: probe.checked,
        total: probe.total,
      },
    },
  ];
}
