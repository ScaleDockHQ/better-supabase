import type { CommandHelpData } from "../core/parse.ts";

import { SOURCE_ARGS } from "./shared-args.ts";

export const DOCTOR_ARGS = {
  format: {
    type: "string",
    description:
      "text, sarif (code scanning) or github (workflow annotations); also tooling.doctor.format, default text. --json for the JSON report",
    valueHint: "format",
  },
  out: {
    type: "string",
    description: "Write the report to a file; also tooling.doctor.output",
    valueHint: "file",
  },
  only: {
    type: "string",
    description:
      "Run only these checks, e.g. --only BS100,BS304; also tooling.doctor.only",
    valueHint: "codes",
  },
  ignore: {
    type: "string",
    description: "Skip checks; also tooling.doctor.ignore in the config",
    valueHint: "codes",
  },
  "fail-on": {
    type: "string",
    description:
      "Exit 1 on findings at this level: error (the default), warning (the default with tooling.doctor.strict) or never",
    valueHint: "level",
  },
  metadata: {
    type: "string",
    description:
      "Check a GeneratorMetadata document (- for stdin); checks it lacks data for are skipped",
    valueHint: "path|-",
  },
  stats: {
    type: "boolean",
    description:
      "Report slow frequent statements from pg_stat_statements (BS209), and ask index_advisor about them when it is installed (BS248)",
  },
  explain: {
    type: "string",
    description:
      "EXPLAIN ANALYZE these tables or functions (rs_*, *_payload) under RLS, rolled back (BS212)",
    valueHint: "tables",
  },
  "explain-write": {
    type: "string",
    description:
      "EXPLAIN ANALYZE an insert (a copy of one row with fresh keys) and an update on these tables, with trigger times, rolled back (BS212)",
    valueHint: "tables",
  },
  args: {
    type: "string",
    description:
      "Arguments for a function passed to --explain: a JSON array (positional) or object (named)",
    valueHint: "json",
  },
  as: {
    type: "string",
    description:
      "Plan as this authenticated user, and measure the claims the custom access token hook returns for them (BS405)",
    valueHint: "uuid",
  },
  claims: {
    type: "string",
    description: 'Plan with these JWT claims ({"role":"authenticated",...})',
    valueHint: "json",
  },
  "fix-grants": {
    type: "boolean",
    description:
      "Print the grant and revoke SQL BS404 asks for, to add to your schema or migration",
  },
  vercel: {
    type: "boolean",
    description:
      "Check the variables of each Vercel environment from `vercel pull` (.vercel/.env.<name>.local): missing names, a secret under a browser prefix, preview and production on one project (BS513 to BS515)",
  },
  "update-baseline": {
    type: "boolean",
    alias: "update",
    description:
      "Rewrite tooling.doctor.baseline to accept this run's errors and warnings, keeping each entry's reason",
  },
} as const;

export const DOCTOR_LISTS = [
  "only",
  "ignore",
  "explain",
  "explain-write",
] as const;

export const doctorHelp: CommandHelpData = {
  args: { ...SOURCE_ARGS, ...DOCTOR_ARGS },
  lists: DOCTOR_LISTS,
};
