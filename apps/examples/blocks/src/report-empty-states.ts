import type { BlockTransport } from "better-supabase/blocks/metrics";
import type {
  ReportDefinition,
  ReportFilterNode,
} from "better-supabase/blocks/reports";

import { createMetrics } from "better-supabase/blocks/metrics";
import { createReports } from "better-supabase/blocks/reports";

/** What a dashboard card shows instead of an empty chart. */
export type PanelState =
  | { readonly kind: "ready" }
  | { readonly kind: "no-data" }
  | { readonly kind: "filtered" }
  | { readonly kind: "preparing" };

/**
 * A report card: runs the report as the caller and maps an empty run to the
 * message it needs, no data yet or filters that exclude everything.
 */
export async function reportPanelState(
  transport: BlockTransport,
  organizationId: string,
  definition: ReportDefinition,
  filter?: ReportFilterNode,
): Promise<PanelState> {
  const reports = createReports({ transport, tenant: organizationId });

  const run = await reports
    .run(filter === undefined ? { definition } : { definition, filter })
    .orThrow();

  switch (run.empty) {
    case undefined: {
      return { kind: "ready" };
    }

    case "no_rows": {
      return { kind: "no-data" };
    }

    case "filtered": {
      return { kind: "filtered" };
    }

    default: {
      const unknown: never = run.empty;

      throw new Error(`Unknown empty reason ${String(unknown)}`);
    }
  }
}

/**
 * A metric card: a rollup that hasn't reached the organization's rows yet is
 * "preparing", not "no data". The server starts a backfill for it.
 */
export async function metricPanelState(
  transport: BlockTransport,
  service: BlockTransport,
  organizationId: string,
  metric: string,
): Promise<PanelState> {
  const metrics = createMetrics({ transport, service });
  const status = await metrics.status({ metric, organizationId }).orThrow();

  if (status.pending) {
    await metrics.backfill({ metric, organizationId }).orThrow();

    return { kind: "preparing" };
  }

  return status.oldestRow === null ? { kind: "no-data" } : { kind: "ready" };
}
