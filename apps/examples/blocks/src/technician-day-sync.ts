import type {
  Dispatch,
  WorkOrderTransition,
} from "better-supabase/blocks/dispatch";
import type {
  CrudEntryLike,
  PackLocalTable,
  PackTableRoute,
  UploadConnector,
  UploadConnectorOptions,
} from "better-supabase/powersync";

import { dbError, err, ok } from "better-supabase";
import { createUploadConnector, packRoutes } from "better-supabase/powersync";

import { technicianDay } from "./technician-day.ts";

const TRANSITIONS: readonly WorkOrderTransition[] = [
  "en_route",
  "on_site",
  "done",
  "cancelled",
];

const isTransition = (value: unknown): value is WorkOrderTransition =>
  TRANSITIONS.some((each) => each === value);

/**
 * The job route: a status change replays through `setStatus`, which checks the
 * technician may move the job, and the conflict rule reads the server's row
 * through `get`, keyed by the device's column names.
 */
export function jobRoute(
  dispatch: Pick<Dispatch, "get" | "setStatus">,
): PackTableRoute {
  return {
    read: async (id) => {
      const job = await dispatch.get(id);

      if (!job.ok) {
        return job.error.kind === "not_found" ? ok(null) : job;
      }

      return ok({
        status: job.data.status,
        completion_note: job.data.completionNote ?? null,
        updated_at: job.data.updatedAt.toString(),
      });
    },
    write: (entry: CrudEntryLike) => {
      const status = entry.opData?.["status"];

      if (entry.op !== "PATCH" || !isTransition(status)) {
        return Promise.resolve(
          err(dbError("unsupported", "the device only moves a job on")),
        );
      }

      const note = entry.opData?.["completion_note"];

      return dispatch.setStatus({
        id: entry.id,
        status,
        note: note === null || note === undefined ? undefined : String(note),
      });
    },
  };
}

/**
 * The upload connector of a technician app on Expo: every table of the
 * `technician_day` pack, the job through the dispatch block, and the checklist,
 * worksheet, part and signature routes the app wires to their blocks. `local`
 * is `packTables.technician_day` from the `schema.ts` that `better-supabase
 * powersync streams` writes.
 */
export function technicianDayConnector(options: {
  readonly endpoint: string;
  readonly supabase: UploadConnectorOptions["supabase"];
  readonly local: Readonly<Record<string, PackLocalTable>>;
  readonly dispatch: Pick<Dispatch, "get" | "setStatus">;
  readonly routes: {
    readonly parts: PackTableRoute;
    readonly checklist: PackTableRoute;
    readonly worksheets: PackTableRoute;
    readonly signatures: PackTableRoute;
  };
}): UploadConnector {
  return createUploadConnector({
    endpoint: options.endpoint,
    supabase: options.supabase,
    tables: packRoutes(technicianDay, options.local, {
      jobs: jobRoute(options.dispatch),
      ...options.routes,
    }),
  });
}
