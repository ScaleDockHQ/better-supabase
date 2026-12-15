import type { ProblemType } from "../lib/problem-types";

import { CODE_PROBLEMS, KIND_PROBLEMS } from "../lib/problem-types";

export interface ProblemTypesProps {
  /** `kinds` for problems named after an error kind, `codes` for the others. */
  readonly of: "codes" | "kinds";
}

export const problemTypesOf = ({
  of,
}: ProblemTypesProps): readonly ProblemType[] =>
  of === "kinds" ? KIND_PROBLEMS : CODE_PROBLEMS;

/**
 * Problem types with an anchor each, so `https://bettersupabase.com/problems/
 * <type>` can redirect to the entry that explains it (RFC 9457 section 3.1.1).
 */
export function ProblemTypes({ of }: ProblemTypesProps) {
  return (
    <dl className="not-prose divide-y text-sm">
      {problemTypesOf({ of }).map(({ id, code, meaning }) => (
        <div
          key={id}
          id={id}
          className="scroll-mt-24 px-2 py-3 target:bg-fd-accent"
        >
          <dt>
            <a href={`#${id}`} className="font-mono break-all hover:underline">
              {code}
            </a>
          </dt>
          <dd className="mt-1 text-fd-muted-foreground">
            {meaning.replaceAll("`", "")}
          </dd>
        </div>
      ))}
    </dl>
  );
}
