import type { DoctorContext, Finding, Rule } from "./rules.ts";

import { INCOMPLETE_CHECK, incompleteFinding } from "./incomplete.ts";

/**
 * BS250: a rule that throws. `runRules` reports it in the rule's place and goes
 * on with the other rules, so one broken check never ends the run.
 */
export const RULE_FAILURE: Rule = {
  code: "BS250",
  severity: "error",
  title: "A doctor rule failed",
  description:
    "A rule stopped with an internal error, so its own findings are missing from this run. Doctor reports the rule's code as the target and the error's message, and runs the other rules. This is a bug in better-supabase: report it with the message. `--ignore <code>` leaves the failing rule out until a fix ships.",
  // runRules reports a failure itself; there is nothing to check up front.
  check: () => [],
};

/** The rules about doctor's own run: BS250 and BS252. */
export const DOCTOR_RULES: readonly Rule[] = [RULE_FAILURE, INCOMPLETE_CHECK];

/**
 * Runs one rule and fills in its code, severity, title and help, or returns the
 * BS250 finding when the rule throws. A finding with `incomplete` set becomes a
 * BS252 finding.
 */
export async function checkRule(
  rule: Rule,
  context: DoctorContext,
  help: string,
  docsUrl: string,
): Promise<Finding[]> {
  try {
    return (await rule.check(context)).map((input) =>
      input.incomplete === undefined
        ? {
            code: rule.code,
            severity: rule.severity,
            title: rule.title,
            help,
            ...input,
          }
        : incompleteFinding(
            rule,
            { ...input, incomplete: input.incomplete },
            context,
            docsUrl,
          ),
    );
  } catch (error) {
    return [ruleFailure(rule, error, docsUrl)];
  }
}

function ruleFailure(
  rule: Pick<Rule, "code">,
  error: unknown,
  docsUrl: string,
): Finding {
  const reason = error instanceof Error ? error.message : String(error);

  return {
    code: RULE_FAILURE.code,
    severity: RULE_FAILURE.severity,
    title: RULE_FAILURE.title,
    help: `${docsUrl}#${RULE_FAILURE.code.toLowerCase()}`,
    target: rule.code,
    message: `${rule.code} stopped with an internal error: ${reason} Its findings are missing from this run; the other rules ran.`,
  };
}
