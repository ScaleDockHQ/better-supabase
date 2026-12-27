import type { DatabaseError } from "../lib/database-errors";

import { CODE_ERRORS, KIND_ERRORS } from "../lib/database-errors";

export interface DatabaseErrorsProps {
  /** `kinds` for the `DB.*` codes, `codes` for SQLSTATEs and PostgREST codes. */
  readonly of: "codes" | "kinds";
}

export const databaseErrorsOf = ({
  of,
}: DatabaseErrorsProps): readonly DatabaseError[] =>
  of === "kinds" ? KIND_ERRORS : CODE_ERRORS;

/** The severity, and whether a retry or a person helps, as one line. */
export const databaseErrorFlags = ({ serialized }: DatabaseError): string =>
  [
    serialized.severity,
    ...(serialized.retryable ? ["retryable"] : []),
    ...(serialized.userActionRequired ? ["needs a person"] : []),
  ].join(", ");

/** One anchor per entry, which the `docsUrl` of a serialized error links to. */
export function DatabaseErrors({ of }: DatabaseErrorsProps) {
  return (
    <dl className="not-prose divide-y text-sm">
      {databaseErrorsOf({ of }).map((entry) => (
        <div
          key={entry.id}
          id={entry.id}
          className="scroll-mt-24 px-2 py-3 target:bg-fd-accent"
        >
          <dt className="flex flex-wrap items-baseline gap-2">
            <a
              href={`#${entry.id}`}
              className="font-mono break-all hover:underline"
            >
              {entry.label}
            </a>
            <span className="text-xs text-fd-muted-foreground">
              {databaseErrorFlags(entry)}
            </span>
          </dt>
          <dd className="mt-1 text-fd-muted-foreground">
            {entry.serialized.why?.replaceAll("`", "")}
          </dd>
          <dd className="mt-1">{entry.serialized.fix?.replaceAll("`", "")}</dd>
        </div>
      ))}
    </dl>
  );
}
