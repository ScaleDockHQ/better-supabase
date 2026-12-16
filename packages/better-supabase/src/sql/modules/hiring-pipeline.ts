import type { BlockSqlContext } from "../context.ts";

/** The application state each stage category writes. */
const APPLICATION_STATES: Readonly<Record<string, string>> = Object.fromEntries(
  ["active", "hired", "rejected", "withdrawn"].map((state) => [state, state]),
);

/** The stage categories and stages of an application's first pipeline. */
const APPLICATION_PIPELINE: Readonly<Record<string, unknown>> = {
  variant: "recruiting",
  categories: {
    active: "open",
    hired: "success",
    rejected: "failure",
    withdrawn: "failure",
  },
  stages: [
    { key: "applied", name: "Applied", category: "active" },
    { key: "screening", name: "Screening", category: "active" },
    { key: "interview", name: "Interview", category: "active" },
    { key: "offer", name: "Offer", category: "active" },
    { key: "hired", name: "Hired", category: "hired" },
    { key: "rejected", name: "Rejected", category: "rejected" },
    { key: "withdrawn", name: "Withdrawn", category: "withdrawn" },
  ],
};

/** How applications run on pipelines, in the columns of `own`'s table. */
export function applicationPipeline(
  own: BlockSqlContext,
): Readonly<Record<string, unknown>> {
  const column = (logical: string): string | undefined =>
    own.has("applications", logical)
      ? own.colName("applications", logical)
      : undefined;

  return {
    stage: column("stage"),
    pipeline: column("pipeline"),
    enteredAt: column("stageEnteredAt"),
    owner: column("owner"),
    scope: column("job"),
    ...APPLICATION_PIPELINE,
    status: {
      column: column("state"),
      values: Object.fromEntries(
        Object.entries(APPLICATION_STATES).flatMap(([category, label]) => {
          const [value] = own.appValues("applications", "state", label);

          return value === undefined ? [] : [[category, value]];
        }),
      ),
    },
  };
}
