"use server";

import { ok } from "better-supabase";
import {
  createDataExporter,
  createDataLifecycle,
  rpcTransport,
} from "better-supabase/blocks/data-lifecycle";
import { refresh } from "next/cache";
import * as v from "valibot";

import { blockConfig } from "@/lib/supabase/blocks.config";
import { tags } from "@/lib/supabase/generated.tags";
import { bsb } from "@/lib/supabase/server";

const SCHEMA = blockConfig["data-lifecycle"].api;
const ID = v.pipe(v.string(), v.uuid());

/**
 * Writes the export's files right away with the service role. An app with a
 * queue runs `exporter.job` from a worker instead.
 */
async function runExport(exportId: string): Promise<void> {
  const service = bsb.admin().$client;

  await createDataExporter({
    transport: rpcTransport(service, { schema: SCHEMA }),
    storage: service.storage,
    schema: SCHEMA,
    // The files say what their columns hold, for whoever imports them.
    metadata: { title: "Workspace export" },
  }).run({ exportId });
}

/** Exports the caller's own data. */
export const requestMyExport = bsb.action(
  { tags: () => [tags.privacy()], refresh: true },
  async (_input, { db }) => {
    const requested = await db.dataLifecycle.requestExport();

    if (!requested.ok) {
      return requested;
    }

    await runExport(requested.data.id);

    return ok(requested.data.id);
  },
);

/** Exports the active organization's data (`data_lifecycle.export`). */
export const requestOrganizationExport = bsb.action(
  {
    requireTenant: true,
    permission: "data_lifecycle.export",
    tags: () => [tags.privacy()],
    refresh: true,
  },
  async (_input, { tenant, db }) => {
    const requested = await db.dataLifecycle.requestExport({
      organizationId: tenant,
    });

    if (!requested.ok) {
      return requested;
    }

    await runExport(requested.data.id);

    return ok(requested.data.id);
  },
);

/** Signed download URLs for a ready export, one per table. */
export const downloadExport = bsb.action(
  { input: v.object({ id: ID }) },
  async ({ id }, { supabase }) => {
    const download = await createDataLifecycle({
      transport: rpcTransport(supabase, { schema: SCHEMA }),
      storage: supabase.storage,
      schema: SCHEMA,
    }).download(id);

    return download.ok ? ok(download.data.files) : download;
  },
);

/**
 * Disables the organization and schedules its purge after the module's grace
 * period (`organization.delete`).
 */
export const requestOrganizationDeletion = bsb.action(
  {
    requireTenant: true,
    permission: "organization.delete",
    tags: () => [tags.privacy()],
    refresh: true,
  },
  async (_input, { tenant, db }) => {
    const requested = await db.dataLifecycle.requestOrganizationDeletion({
      organizationId: tenant,
    });

    if (!requested.ok) {
      return requested;
    }

    return ok(requested.data.purgeAfter.toString());
  },
);

/** Cancels the pending purge and enables the organization again. */
export const cancelOrganizationDeletion = bsb.action(
  { requireTenant: true, tags: () => [tags.privacy()], refresh: true },
  async (_input, { tenant, db }) => {
    const cancelled = await db.dataLifecycle.cancelOrganizationDeletion(tenant);

    if (!cancelled.ok) {
      return cancelled;
    }

    return ok(cancelled.data !== undefined);
  },
);

// oxlint-disable-next-line typescript/require-await -- a Server Action must be async, and refresh() returns nothing to await
export async function refreshPrivacy() {
  refresh();
}
