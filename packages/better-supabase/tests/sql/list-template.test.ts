import { describe, expect, it } from "vitest";

import type { ListTemplateOptions } from "../../src/sql/list-template.ts";

import {
  filterAny,
  filterFirst,
  filterFlag,
  filterSet,
  keysetPredicate,
  listBody,
  listDeclare,
} from "../../src/sql/list-template.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { liteStack } from "../../src/testing/lite.ts";

const BASE: ListTemplateOptions = {
  name: "list_things",
  from: "things",
  alias: "x",
  where: ["x.tenant = list_things.tenant"],
  keys: [
    { expr: "x.created_at", dir: "desc", type: "timestamptz" },
    { expr: "x.id", dir: "asc", type: "uuid" },
  ],
  rowJson: "to_jsonb(x)",
  invalid: (message) => `raise exception '${message}';`,
};

const EXTENDED: ListTemplateOptions = {
  ...BASE,
  sorts: {
    title: [
      { expr: "x.title", dir: "asc", type: "text" },
      { expr: "x.id", dir: "asc", type: "uuid" },
    ],
  },
  facets: { status: "x.status", kind: "x.kind" },
};

describe("list template", () => {
  it("renders a plain list without sort, facet or count statements", () => {
    const sql = `${listDeclare(BASE)}\n${listBody(BASE)}`;

    expect(sql).not.toContain("v_sort");
    expect(sql).not.toContain("v_facet");
    expect(sql).not.toContain("v_count");
    expect(sql).toContain("limit v_limit + 1 offset v_offset");
  });

  it("reads each sort in both directions and keeps the default order", () => {
    const sql = listBody(EXTENDED);

    expect(sql).toContain(
      "if v_sort is null and coalesce(v_dir, 'desc') = 'desc'",
    );
    expect(sql).toContain("v_sort is null and coalesce(v_dir, 'desc') = 'asc'");
    expect(sql).toContain(
      "v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc'",
    );
    expect(sql).toContain(
      "v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc'",
    );
    expect(sql).toContain("order by x.title desc, x.id asc");
    expect(sql).toContain("sort is one of title");
    expect(sql).toContain("direction is asc or desc");
  });

  it("flips only the first key for the other direction", () => {
    const sql = listBody(EXTENDED);

    expect(sql).toContain("order by x.created_at asc, x.id asc");
    expect(sql).toContain("order by x.created_at desc, x.id asc");
  });

  it("counts a facet under the list's own predicates, capped", () => {
    const sql = listBody(EXTENDED);

    expect(sql).toContain("if v_facet is not null then");
    expect(sql).toContain("facet is one of status, kind");
    expect(sql).toContain("when 'status' then (x.status)::text");
    expect(sql).toContain("when 'kind' then (x.kind)::text");
    expect(sql).toContain("limit v_total_cap + 1");
    expect(sql).toContain("limit 100");
    expect(sql).toContain("where x.tenant = list_things.tenant");
  });

  it("returns the count with its exactness", () => {
    const sql = listBody(EXTENDED);

    expect(sql).toContain("if v_count then");
    expect(sql).toContain(
      "jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap)",
    );
  });

  it("declares the extra variables only for an extended list", () => {
    expect(listDeclare(EXTENDED)).toContain("v_sort text");
    expect(listDeclare(EXTENDED)).toContain("v_facet text");
    expect(listDeclare(BASE)).not.toContain("v_sort");
  });
});

describe("list filters", () => {
  it("matches any value of a list and treats a scalar as a list of one", () => {
    const sql = filterAny("status", "x.status");

    expect(sql).toContain("not (v_filters -> 'status' is not null");
    expect(sql).toContain("jsonb_array_elements_text(v_filters -> 'status')");
    expect(sql).toContain("array[v_filters ->> 'status']");
    expect(sql).toContain("(x.status)::text = any(");
  });

  it("casts the list, not the column, so an index stays usable", () => {
    expect(filterAny("ownerId", "x.owner", "uuid")).toContain("x.owner = any(");
    expect(filterAny("ownerId", "x.owner", "uuid")).toContain(")::uuid[])");
  });

  it("compares a text filter as text, so an enum column matches", () => {
    expect(filterAny("active", "x.active::text")).toContain(
      "or x.active::text = any(",
    );
  });

  it("treats a missing, null or empty filter as not set", () => {
    const sql = filterSet("status");

    expect(sql).toContain("jsonb_typeof(v_filters -> 'status') <> 'null'");
    expect(sql).toContain("jsonb_array_length(v_filters -> 'status') = 0");
  });

  it("reads a flag and a single value from a list or a scalar", () => {
    expect(filterFlag("mine")).toContain("= 'true'");
    expect(filterFirst("due")).toContain("v_filters #>> '{due,0}'");
    expect(filterFirst("due")).toContain("v_filters ->> 'due'");
  });
});

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

async function onPostgres(
  blocks: readonly string[],
  check: string,
): Promise<void> {
  const files = renderBlocks(blocks, {});

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("an empty list filter on Postgres", BOOT, () => {
  it("reads no first value from an empty list, and the first value from a list or a scalar", async () => {
    const first = (filters: string, expected: string): string => `
  v_filters := '${filters}';
  if ${filterFirst("due")} is distinct from ${expected} then
    raise exception 'first of %: %', v_filters, ${filterFirst("due")};
  end if;`;

    const flag = (filters: string, expected: boolean): string => `
  v_filters := '${filters}';
  if ${filterFlag("mine")} is distinct from ${String(expected)} then
    raise exception 'flag of %: %', v_filters, ${filterFlag("mine")};
  end if;`;

    await expect(
      onPostgres(
        [],
        `do $$
declare
  v_filters jsonb;
begin
${[
  first('{"due": []}', "null"),
  first("{}", "null"),
  first('{"due": null}', "null"),
  first('{"due": ""}', "null"),
  first('{"due": [""]}', "null"),
  first('{"due": "2026-01-01"}', "'2026-01-01'"),
  first('{"due": ["2026-01-01", "2026-02-01"]}', "'2026-01-01'"),
  first('{"due": 7}', "'7'"),
  flag('{"mine": []}', false),
  flag('{"mine": true}', true),
  flag('{"mine": [true]}', true),
].join("")}
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("lists the same rows for a filter of [] as for no filter", async () => {
    const invoice = (title: string): string =>
      `perform better_supabase.create_invoice('${TENANT}', '{"title": "${title}", "currency": "EUR"}'::jsonb,
    '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb);`;

    await expect(
      onPostgres(
        ["invoices"],
        `do $$
declare
  v_all jsonb;
  v_empty jsonb;
begin
  ${SERVICE}
  ${invoice("First")}
  ${invoice("Second")}
  v_all := better_supabase.page_invoices('${TENANT}', '{}');
  if jsonb_array_length(v_all) <> 2 then
    raise exception 'no filter: %', v_all;
  end if;
  v_empty := better_supabase.page_invoices('${TENANT}', '{"subjectId": []}');
  if v_empty is distinct from v_all then
    raise exception 'subjectId []: %', v_empty;
  end if;
  v_empty := better_supabase.page_invoices('${TENANT}', '{"subjectType": [], "subjectId": [], "status": []}');
  if v_empty is distinct from v_all then
    raise exception 'every filter []: %', v_empty;
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});

describe("multi-key keyset (ADR 0896)", () => {
  it("compares a cursor of a multi-column sort key by key, in the order of the keys", () => {
    const predicate = keysetPredicate(
      [
        { expr: "x.status", dir: "asc", type: "text" },
        { expr: "x.due_on", dir: "desc", type: "date" },
        { expr: "x.id", dir: "asc", type: "uuid" },
      ],
      "v_after",
    );

    expect(predicate).toContain("x.status >= (v_after ->> 0)::text");
    expect(predicate).toContain(
      "(x.status > (v_after ->> 0)::text) or (x.status = (v_after ->> 0)::text and x.due_on < (v_after ->> 1)::date)",
    );
    expect(predicate).toContain(
      "x.status = (v_after ->> 0)::text and x.due_on = (v_after ->> 1)::date and x.id > (v_after ->> 2)::uuid",
    );
  });

  it("compares keys that sort one way as a row, which a composite index seeks into", () => {
    expect(
      keysetPredicate(
        [
          { expr: "x.status", dir: "asc", type: "text" },
          { expr: "x.due_on", dir: "asc", type: "date" },
          { expr: "x.id", dir: "asc", type: "uuid" },
        ],
        "v_after",
      ),
    ).toBe(
      "(v_after is null or (x.status, x.due_on, x.id) > ((v_after ->> 0)::text, (v_after ->> 1)::date, (v_after ->> 2)::uuid))",
    );
  });

  it("checks the cursor width per named sort, so a sort list cannot change it", () => {
    const sql = listBody(EXTENDED);

    expect(sql.match(/jsonb_array_length\(v_after\) <> 2/g)).toHaveLength(4);
    expect(sql).not.toContain("v_sorts");
  });
});
