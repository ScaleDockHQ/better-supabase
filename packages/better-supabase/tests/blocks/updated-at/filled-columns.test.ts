import { describe, expect, it } from "vitest";

import type { Insert, TableMeta } from "../../../src/schema/types.ts";
import type {
  Database,
  Functions,
  Models,
} from "../../fixtures/generated-camel.ts";

import { updatedAtExtension } from "../../../src/blocks/updated-at/index.ts";
import { createSupabase } from "../../../src/core/define.ts";
import { defineSchema } from "../../../src/schema/define.ts";
import { capturingClient } from "../../fixtures/client.ts";
import { schema } from "../../fixtures/generated-camel.ts";

const NOW = Temporal.Instant.from("2026-09-24T10:00:00Z");
const ORG = "00000000-0000-4000-8000-000000000001";
const CUSTOMER = "00000000-0000-4000-8000-000000000002";
const SET = "2020-01-01T00:00:00Z";

/**
 * An auto-updatable view over `locations`, as `gen` describes it: the same
 * columns and flags, but no defaults, since Postgres reports none on a view.
 */
type ViewModels = Models & { locationsView: Models["locations"] };

const locations = schema.meta.tables["locations"]!;

const locationsView: TableMeta = {
  ...locations,
  key: "locationsView",
  name: "locations_view",
  kind: "view",
  relations: {},
  columns: Object.fromEntries(
    Object.entries(locations.columns).map(([name, column]) => {
      const { hasDefault: _, ...rest } = column;

      return [name, rest];
    }),
  ),
};

const viewSchema = defineSchema<ViewModels, Database, Functions>({
  ...schema.meta,
  tables: { ...schema.meta.tables, locationsView },
});

const row = {
  organizationId: ORG,
  customerId: CUSTOMER,
  label: "HQ",
} satisfies Insert<ViewModels, "locationsView">;

type Key = "locations" | "locationsView";

describe.each(["client", "trigger"] as const)(
  "filled columns with stamp %s",
  (stamp) => {
    const connect = () => {
      const { client, requests } = capturingClient(() => ({
        status: 201,
        body: [{ id: "l" }],
      }));

      const db = createSupabase(viewSchema, { now: () => NOW })
        .use(updatedAtExtension({ stamp }))
        .connect(client);

      return { db, requests };
    };

    const stamped = (written: Record<string, unknown>, created: boolean) =>
      stamp === "trigger"
        ? written
        : {
            ...written,
            ...(created ? { created_at: NOW.toString() } : {}),
            updated_at: NOW.toString(),
          };

    const body = { organization_id: ORG, customer_id: CUSTOMER, label: "HQ" };

    // Each write method, on the table and on the view: leaving the columns out
    // works, passing them fails without override and is kept with it.
    const writes = {
      create: (
        db: ReturnType<typeof connect>["db"],
        key: Key,
        extra: object,
        override = false,
      ) => db[key].create({ ...row, ...extra }, { select: ["id"], override }),
      createMany: (
        db: ReturnType<typeof connect>["db"],
        key: Key,
        extra: object,
        override = false,
      ) => db[key].create([{ ...row, ...extra }], { select: ["id"], override }),
      upsert: (
        db: ReturnType<typeof connect>["db"],
        key: Key,
        extra: object,
        override = false,
      ) =>
        db[key].upsert(
          { ...row, ...extra },
          { ignoreDuplicates: true, select: ["id"], override },
        ),
      update: (
        db: ReturnType<typeof connect>["db"],
        key: Key,
        extra: object,
        override = false,
      ) =>
        db[key].update(
          "l",
          { label: "HQ", ...extra },
          { select: ["id"], override },
        ),
    };

    describe.each(["locations", "locationsView"] as const)("%s", (key) => {
      it.each(Object.keys(writes) as (keyof typeof writes)[])(
        "%s leaves the columns to the extension",
        async (method) => {
          const { db, requests } = connect();
          const result = await writes[method](db, key, {});

          expect(result.error).toBeNull();

          const sent = requests[0]?.body;
          const first = Array.isArray(sent) ? sent[0] : sent;

          expect(first).toEqual(
            method === "update"
              ? stamped({ label: "HQ" }, false)
              : stamped(body, true),
          );
        },
      );

      it.each(Object.keys(writes) as (keyof typeof writes)[])(
        "%s refuses a filled column without override and keeps it with override",
        async (method) => {
          const { db, requests } = connect();
          const refused = await writes[method](db, key, { createdAt: SET });

          expect(refused.error).toMatchObject({
            kind: "invalid_request",
            message: `"created_at" on ${key} is filled by timestamps(); pass { override: true } to set it yourself`,
          });
          expect(requests).toHaveLength(0);

          const kept = await writes[method](db, key, { createdAt: SET }, true);

          expect(kept.error).toBeNull();

          const sent = requests[0]?.body;
          const first = Array.isArray(sent) ? sent[0] : sent;

          expect(first).toMatchObject({ created_at: SET });
        },
      );
    });
  },
);
