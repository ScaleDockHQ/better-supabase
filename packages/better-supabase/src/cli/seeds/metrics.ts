import type { PgQueryable } from "../db.ts";

/** The most backfill calls per metric before the seed stops and says so. */
const MAX_CALLS = 50;

interface BackfillRow {
  readonly result: {
    readonly metrics?: readonly {
      readonly metric: string;
      readonly complete: boolean;
      readonly before: string | null;
    }[];
  } | null;
}

/**
 * Rolls up the metrics history of the seeded organizations (`null`: every
 * organization), so charts show the seeded rows. Each call runs in its own
 * statement and carries on from where the last one stopped. Resolves to the
 * metrics it could not finish within `MAX_CALLS` calls.
 */
export async function backfillSeededMetrics(
  client: PgQueryable,
  fn: string,
  tenants: readonly (string | null)[],
): Promise<readonly string[]> {
  const unfinished = new Set<string>();

  for (const tenant of tenants) {
    let pending: { metric: string | null; before: string | null }[] = [
      { metric: null, before: new Date().toISOString() },
    ];

    for (let call = 0; call < MAX_CALLS && pending.length > 0; call += 1) {
      const next: typeof pending = [];

      for (const item of pending) {
        const { rows } = await client.query<BackfillRow>(
          `select ${fn}($1, $2, $3, null) as result`,
          [item.metric, tenant, item.before],
        );

        for (const metric of rows[0]?.result?.metrics ?? []) {
          if (!metric.complete) {
            next.push({ metric: metric.metric, before: metric.before });
          }
        }
      }

      pending = next;
    }

    for (const item of pending) {
      if (item.metric !== null) {
        unfinished.add(item.metric);
      }
    }
  }

  return [...unfinished];
}

/** The line a seed prints after the backfill. */
export function backfillLine(unfinished: readonly string[]): string {
  return unfinished.length === 0
    ? "Rolled up the metrics for the seeded rows."
    : `Rolled up part of the metrics history; run \`metrics.backfill()\` again for ${unfinished.join(", ")}.`;
}
