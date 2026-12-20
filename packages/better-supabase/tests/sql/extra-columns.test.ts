import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../src/sql/render.ts";
import { withAppColumns } from "./app-columns.ts";

/**
 * Each module whose managed table takes `extraColumns`, and what its SQL must
 * show for a `region text` column.
 */
const CASES: readonly {
  readonly module: string;
  readonly table: string;
  /** The write: a key check or a populate from the input. */
  readonly writes: readonly string[];
  /** The read: where the column comes back. */
  readonly reads: readonly string[];
  /** A column the table already has. */
  readonly taken?: string;
}[] = [
  {
    module: "flags",
    table: "flags",
    taken: "key",
    writes: [`"region" = case when d -> 'fields' ? 'region'`],
    reads: [`'fields', jsonb_build_object('region', x."region")`],
  },
  {
    module: "hiring",
    table: "jobs",
    writes: [`"region" = case when upsert_job.attrs -> 'fields' ? 'region'`],
    reads: [
      `jsonb_build_object('fields', jsonb_build_object('region', v_job."region"))`,
    ],
  },
  {
    module: "activities",
    table: "activities",
    writes: [
      `"region" = case when log_activity.attrs -> 'fields' ? 'region'`,
      `"region" = case when update_activity.attrs -> 'fields' ? 'region'`,
    ],
    reads: [`'fields', jsonb_build_object('region', x."region")`],
  },
  {
    module: "forms",
    table: "forms",
    writes: [
      `"region" = case when create_form.fields ? 'region'`,
      `"region" = case when update_form.fields ? 'region'`,
    ],
    reads: [`'fields', jsonb_build_object('region', x."region")`],
  },
  {
    module: "inventory",
    table: "locations",
    writes: [`"region" = case when upsert_location.fields ? 'region'`],
    reads: [
      `jsonb_build_object('fields', jsonb_build_object('region', x."region"))`,
    ],
  },
  {
    module: "deals",
    table: "deals",
    writes: [
      `"region" = case when create_deal.attrs ? 'region'`,
      "when 'region' then",
    ],
    reads: ["to_jsonb(x)"],
  },
  {
    module: "invoices",
    table: "invoices",
    writes: [`jsonb_build_object('region', create_invoice.attrs -> 'region')`],
    reads: ["to_jsonb(x)"],
  },
];

const body = (module: string, options: Record<string, unknown>): string =>
  renderBlocks([module], withAppColumns(module, options))
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

describe("extraColumns", () => {
  it.each(CASES)(
    "$module adds, writes and returns the extra columns of $table",
    ({ module, writes, reads }) => {
      const sql = body(module, { extraColumns: { region: "text" } });

      expect(sql).not.toContain('add column "region"');

      for (const write of writes) {
        expect(sql).toContain(write);
      }

      for (const read of reads) {
        expect(sql).toContain(read);
      }

      expect(body(module, {})).not.toContain('"region"');
    },
  );

  it.each(CASES)("$module skips a column named like one it has", (entry) => {
    const name = entry.taken ?? "id";

    expect(body(entry.module, { extraColumns: { [name]: "text" } })).toBe(
      body(entry.module, {}),
    );
  });
});
