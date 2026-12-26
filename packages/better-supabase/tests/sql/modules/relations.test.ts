import { describe, expect, it } from "vitest";

import { modulePermissionKeys } from "../../../src/sql/introspect.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { entryOf } from "../../fixtures/block-entry.ts";

const sqlOf = (
  layout: Parameters<typeof renderBlocks>[1] = {},
  modules: readonly string[] = ["relations"],
): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "relations")
    .map((file) => file.contents)
    .join("\n");

const withOptions = (options: Record<string, unknown>) => ({
  modules: { relations: entryOf(options) },
});

describe("relations module", () => {
  it("creates the table with a unique edge and no self links", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      `unique ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id")`,
    );
    expect(sql).toContain(
      `check (not ("source_type" = "target_type" and "source_id" = "target_id"))`,
    );
    expect(sql).toContain("relations_target_idx");
  });

  it("lists every kind and inverse name with its flags", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      `('blocks', 'blocks', false, true, false, false, 'blocked_by')`,
    );
    expect(sql).toContain(
      `('blocked_by', 'blocks', true, true, false, false, 'blocks')`,
    );
    expect(sql).toContain(
      `('parent', 'parent', false, true, true, false, 'children')`,
    );
    expect(sql).toContain(
      `('relates', 'relates', false, false, false, true, 'relates')`,
    );
  });

  it("takes the kinds from options", () => {
    const sql = sqlOf(
      withOptions({
        kinds: { reports_to: { cardinality: "one", acyclic: true } },
      }),
    );

    expect(sql).toContain(
      `('reports_to', 'reports_to', false, true, true, false, 'reports_to')`,
    );
    expect(sql).not.toContain("'blocked_by'");
  });

  it("rejects kinds that clash or contradict", () => {
    expect(() =>
      sqlOf(withOptions({ kinds: { blocks: { inverse: "blocks" } } })),
    ).toThrow(/named twice/);
    expect(() => sqlOf(withOptions({ kinds: { "Bad-Name": {} } }))).toThrow(
      /lowercase/,
    );
    expect(() =>
      sqlOf(
        withOptions({ kinds: { relates: { symmetric: true, inverse: "x" } } }),
      ),
    ).toThrow(/symmetric kind/);
    expect(() =>
      sqlOf(withOptions({ kinds: { x: { cardinality: "two" } } })),
    ).toThrow(/one or many/);
    expect(() => sqlOf(withOptions({ kinds: { x: { size: 1 } } }))).toThrow(
      /not an option/,
    );
    expect(() => sqlOf(withOptions({ kinds: [] }))).toThrow(
      /must be an object/,
    );
  });

  it("checks both ends against the subjects and locks acyclic kinds", () => {
    const sql = sqlOf(
      withOptions({
        on: {
          task: {
            table: "public.tasks",
            permission: "tasks.read",
            idType: "uuid",
          },
        },
      }),
    );

    expect(sql).toContain(
      `when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (link.target_id)::uuid`,
    );
    expect(sql).toContain(
      "pg_advisory_xact_lock(hashtext(link.tenant::text || ':relation:' || v_kind))",
    );
    expect(sql).toContain(
      `when 'task' then v_table := '"public"."tasks"'; v_id_col := 'id'; v_tenant_col := 'organization_id';`,
    );
  });

  it("checks the subject types a kind names, in the stored direction", () => {
    expect(sqlOf()).not.toContain("RELATION_TYPE_NOT_ALLOWED");

    const sql = sqlOf(
      withOptions({
        kinds: {
          affects: { inverse: "affected_by", types: { source: ["case"] } },
          mitigated_by: {
            types: { source: ["risk"], target: ["control", "task"] },
          },
          pairs: { symmetric: true, types: { source: ["a"], target: ["b"] } },
        },
      }),
    );

    expect(sql).toContain(
      `if v_kind = 'affects' and not (v_source_type in ('case')) then`,
    );
    expect(sql).toContain(
      `if v_kind = 'mitigated_by' and not (v_source_type in ('risk') and v_target_type in ('control', 'task')) then`,
    );
    expect(sql).toContain(
      `if v_kind = 'pairs' and not ((v_source_type in ('a') and v_target_type in ('b')) or (v_target_type in ('a') and v_source_type in ('b'))) then`,
    );
    expect(sql).toContain(
      "using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';",
    );
  });

  it("rejects malformed types", () => {
    expect(() =>
      sqlOf(withOptions({ kinds: { x: { types: ["case"] } } })),
    ).toThrow(/source and target/);
    expect(() =>
      sqlOf(withOptions({ kinds: { x: { types: { from: ["case"] } } } })),
    ).toThrow(/not an option. Options: source, target/);
    expect(() =>
      sqlOf(withOptions({ kinds: { x: { types: { source: [] } } } })),
    ).toThrow(/non-empty list/);
    expect(() =>
      sqlOf(withOptions({ kinds: { x: { types: { target: ["Case"] } } } })),
    ).toThrow(/non-empty list/);
  });

  it("accepts a list of type pairs, each allowed on its own", () => {
    const sql = sqlOf(
      withOptions({
        kinds: {
          participant: {
            types: [
              { source: ["contact"], target: ["calendar_event"] },
              { source: ["employee"], target: ["task"] },
            ],
          },
          near: {
            symmetric: true,
            types: [{ source: ["a"], target: ["b"] }, { source: ["c"] }],
          },
        },
      }),
    );

    expect(sql).toContain(
      `if v_kind = 'participant' and not ((v_source_type in ('contact') and v_target_type in ('calendar_event')) or (v_source_type in ('employee') and v_target_type in ('task'))) then`,
    );
    expect(sql).toContain(
      `if v_kind = 'near' and not (((v_source_type in ('a') and v_target_type in ('b')) or (v_target_type in ('a') and v_source_type in ('b'))) or ((v_source_type in ('c')) or (v_target_type in ('c')))) then`,
    );
    expect(() => sqlOf(withOptions({ kinds: { x: { types: [] } } }))).toThrow(
      /non-empty list/,
    );
    expect(() => sqlOf(withOptions({ kinds: { x: { types: [{}] } } }))).toThrow(
      /types\[0\] must name source, target or both/,
    );
    expect(() =>
      sqlOf(withOptions({ kinds: { x: { types: [{ to: ["a"] }] } } })),
    ).toThrow(/types\[0\]\.to is not an option/);
  });

  it("checks a kind's own keys and the block's keys for the others", () => {
    const sql = sqlOf(
      withOptions({
        kinds: {
          blocks: { inverse: "blocked_by" },
          about: { permissions: { read: "inbox.read", manage: "inbox.link" } },
          near: { permissions: { read: "inbox.read" } },
        },
      }),
    );

    expect(sql).toContain(
      `("kind" not in ('about', 'near') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('relations.read'))))`,
    );
    expect(sql).toContain(
      `("kind" in ('about', 'near') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('inbox.read'))))`,
    );

    for (const fn of ["link", "unlink"]) {
      expect(sql).toMatch(
        new RegExp(
          `case when v_kind in \\('about'\\) then [^\n]*${fn}\\.tenant, 'inbox\\.link'[^\n]* else [^\n]*'relations\\.manage'`,
        ),
      );
    }
  });

  it("rejects malformed permissions", () => {
    const kind = (permissions: unknown) => () =>
      sqlOf(withOptions({ kinds: { x: { permissions } } }));

    expect(kind("tasks.read")).toThrow(/object with read and manage/);
    expect(kind({ write: "tasks.write" })).toThrow(
      /permissions\.write is not an option. Options: read, manage/,
    );
    expect(kind({ read: "" })).toThrow(/read must be a permission key/);
  });

  it("reports the keys its kinds name", () => {
    const keys = modulePermissionKeys(
      {
        relations: entryOf({
          kinds: { about: { permissions: { manage: "inbox.link" } } },
        }),
      },
      ["relations"],
    );

    expect(keys).toContainEqual({
      module: "relations",
      action: "kinds.about.manage",
      key: "inbox.link",
      scope: "tenant",
      setting: "blocks.relations.options.kinds.about.permissions.manage",
    });
  });

  it("guards the definer writes and renders nothing in custom mode", () => {
    expect(sqlOf()).toContain("actor_may_write");
    expect(sqlOf({ modules: { relations: { mode: "custom" } } })).toBe("");
  });
});
