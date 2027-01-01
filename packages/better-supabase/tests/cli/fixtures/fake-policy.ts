import type { PgQueryable } from "../../../src/cli/db.ts";

/** The row of `better_supabase.database_policies`, as the driver returns it. */
export interface FakePolicyRow {
  readonly change?: unknown;
  readonly data_loss?: unknown;
  readonly access_widening?: unknown;
}

interface FakePolicy {
  /** `null`: the table is there and empty. Unset: the table is missing. */
  readonly row?: FakePolicyRow | null;
  /** Row level security hides the row from the role. */
  readonly hidden?: boolean;
  /** Restrictive policies, as `schema.table.policy`. */
  readonly restrictive?: readonly string[];
}

/** The rows of a query the database policy module sends, or `undefined`. */
export function policyAnswer(
  text: string,
  { row, hidden = false, restrictive = [] }: FakePolicy = {},
): readonly unknown[] | undefined {
  if (text.includes("row_security_active")) {
    return row === undefined ? [] : [{ hidden }];
  }

  if (text.startsWith("select change, data_loss")) {
    return row
      ? [
          {
            change: ["migrate", "reconcile"],
            data_loss: "consent",
            access_widening: "consent",
            updated_at: "2026-10-21 08:00:00+00",
            updated_by: "postgres",
            ...row,
          },
        ]
      : [];
  }

  if (text.includes("permissive = 'RESTRICTIVE'")) {
    return restrictive.map((policy) => ({ policy }));
  }

  return undefined;
}

/**
 * `client` in front of a database with this policy; none is recorded by
 * default.
 */
export function withPolicy(
  client: PgQueryable,
  policy: FakePolicy = {},
): PgQueryable {
  return {
    query: <R>(text: string, values?: unknown[]) => {
      const rows = policyAnswer(text, policy);

      if (rows === undefined) {
        return client.query<R>(text, values);
      }

      // SAFETY: policyAnswer returns the columns the policy queries select.
      return Promise.resolve({ rows: rows as R[] });
    },
  };
}
