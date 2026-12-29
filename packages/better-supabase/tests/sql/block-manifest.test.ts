import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";
import type { BlockManifest } from "../../src/sql/block-manifest.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { blocksByName, resolveInstances } from "../../src/config/instances.ts";
import { renderBlocks } from "../../src/sql/index.ts";

const BASE = ["data-lifecycle", "permissions", "audit"];

const files = (
  names: readonly string[],
  layout: BlockSqlLayout = {},
): ReadonlyMap<string, string> =>
  new Map(
    renderBlocks(names, layout)
      .filter((file) => file.kind === "schema")
      .map((file) => [file.instance ?? file.module, file.contents]),
  );

const sqlOf = (rendered: ReadonlyMap<string, string>, block: string): string =>
  rendered.get(block) ?? "";

/** Every function of a file by name, with its whole definition. */
const functionsOf = (sql: string): ReadonlyMap<string, string> =>
  new Map(
    sql
      .split(/\n(?=create or replace function)/)
      .slice(1)
      .map((text) => [
        /function\s+([^\s(]+)/.exec(text)?.[1]?.replaceAll('"', "") ?? "",
        text,
      ]),
  );

const manifestOf = (sql: string): BlockManifest => {
  const json =
    /block_manifest_\w+"?\(\)[\s\S]*?select '([\s\S]*?)'::jsonb/.exec(sql)?.[1];

  return JSON.parse((json ?? "null").replaceAll("''", "'")) as BlockManifest;
};

/**
 * The functions of another block that adding `block` rewrites. Two branches
 * that each add such a block need a migration of their own when they meet.
 */
const rewrittenBy = (block: string): string[] => {
  const before = files(BASE);
  const after = files([...BASE, block]);

  return [...before].flatMap(([owner, sql]) => {
    const now = functionsOf(sqlOf(after, owner));

    return [...functionsOf(sql)]
      .filter(([name, text]) => now.get(name) !== text)
      .map(([name]) => name);
  });
};

describe("block manifests", () => {
  it.each(["telephony", "warranty", "connections", "deadlines", "webhooks"])(
    "adding %s rewrites no function of another block",
    (block) => {
      expect(rewrittenBy(block)).toEqual([]);
    },
  );

  // Fiscal retention and erasure still list their tables: the known remainder.
  it("only fiscal retention and erasure change for a fiscal block", () => {
    expect(rewrittenBy("invoices")).toEqual([
      "better_supabase.fiscal_stamp",
      "better_supabase.archive_fiscal_rows",
      "better_supabase.erase_data_subject",
    ]);
  });

  it("holds a block's tables, record columns and permission keys", () => {
    const manifest = manifestOf(
      sqlOf(files([...BASE, "custom-fields"]), "custom-fields"),
    );

    expect(manifest.block).toBe("custom-fields");
    expect(manifest.operations?.["manage"]).toBe("custom_fields.manage");

    expect(
      manifest.tables?.find(
        (table) => table.name === "better_supabase.field_values",
      ),
    ).toEqual({
      name: "better_supabase.field_values",
      table: '"better_supabase"."field_values"',
      tenant: "tenant_id",
      record: { type: "subject_type", id: "subject_id", tenant: "tenant_id" },
    });
  });

  it("marks what exports leave out, restores refuse and a purge revokes", () => {
    const manifest = manifestOf(
      sqlOf(files([...BASE, "webhooks"]), "webhooks"),
    );

    expect(manifest.tables?.some((table) => table.restore === false)).toBe(
      true,
    );
    expect(manifest.tables?.some((table) => table.credentials)).toBe(true);

    for (const table of manifest.tables ?? []) {
      for (const { column } of table.credentials ?? []) {
        expect(table.omit).toContain(column);
      }
    }
  });

  it("puts a block above every block it requires", () => {
    const rendered = files([...BASE, "invoices"]);

    expect(manifestOf(sqlOf(rendered, "invoices")).level).toBeGreaterThan(
      manifestOf(sqlOf(rendered, "permissions")).level,
    );
  });

  it("keeps renamed keys in the block's own manifest", () => {
    const rendered = files([...BASE, "webhooks"], {
      modules: { webhooks: { permissions: { manage: "hooks.admin" } } },
    });

    expect(manifestOf(sqlOf(rendered, "webhooks")).operations?.["manage"]).toBe(
      "hooks.admin",
    );

    expect(sqlOf(rendered, "permissions")).not.toContain("hooks.admin");
  });

  it("holds the tables of a custom block in the reader itself", () => {
    const rendered = files([...BASE, "webhooks"], {
      modules: { webhooks: { mode: "custom" } },
    });

    expect(sqlOf(rendered, "webhooks")).not.toContain("block_manifest_");

    expect(
      functionsOf(sqlOf(rendered, "data-lifecycle")).get(
        "better_supabase.block_manifests",
      ),
    ).toContain('"block":"webhooks"');
  });

  it("gives another instance a manifest of its own and rewrites no other", () => {
    const tasks = {
      block: "tasks",
      entities: { task: "ticket", project: "queue" },
    };

    const names = [...BASE, "tasks"];

    const layout = (blocks: AnyBlocksConfig): BlockSqlLayout => {
      const instances = resolveInstances(blocks);

      return { instances, modules: blocksByName(instances) };
    };

    const before = files(names, layout({ tasks: {} }));
    const after = files(names, layout({ tasks: {}, helpdesk: tasks }));
    const manifest = manifestOf(sqlOf(after, "helpdesk"));

    expect(manifest.block).toBe("helpdesk");
    expect(manifest.level).toBe(manifestOf(sqlOf(after, "tasks")).level);
    expect(manifest.tables?.map((table) => table.name)).toContain(
      "better_supabase.tickets",
    );
    expect(manifest.operations).toBeUndefined();

    for (const block of ["tasks", "data-lifecycle", "permissions"]) {
      const manifests = [before, after].map((rendered) =>
        [...functionsOf(sqlOf(rendered, block))].filter(([name]) =>
          /block_manifest|data_lifecycle_tables|operation_permission/.test(
            name,
          ),
        ),
      );

      expect(manifests[1]).toEqual(manifests[0]);
    }
  });

  it("holds the tables of a custom instance in the reader itself", () => {
    const instances = resolveInstances({
      tasks: {},
      helpdesk: {
        block: "tasks",
        mode: "custom",
        entities: { task: "ticket", project: "queue" },
      },
    });

    const reader = functionsOf(
      sqlOf(
        files([...BASE, "tasks"], {
          instances,
          modules: blocksByName(instances),
        }),
        "data-lifecycle",
      ),
    ).get("better_supabase.block_manifests");

    expect(reader).toContain('"block":"helpdesk"');
    expect(reader).not.toContain('"block":"tasks"');
  });

  it("refuses a manifest function another role owns", () => {
    expect(sqlOf(files(BASE), "data-lifecycle")).toContain(
      "has another owner than block_manifests",
    );
  });

  it("writes no manifest without a shared function that reads it", () => {
    expect(sqlOf(files(["audit"]), "audit")).not.toContain("block_manifest_");
  });
});
