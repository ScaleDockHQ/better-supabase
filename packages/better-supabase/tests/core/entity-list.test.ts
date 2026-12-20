import { describe, expect, it } from "vitest";

import type { BlockCall } from "../../src/core/block-helpers.ts";

import { encodePageCursor } from "../../src/core/cursor.ts";
import {
  entityList,
  foundOrNotFound,
  listFilters,
  tenantOrOption,
} from "../../src/core/entity-list.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";

const SURFACE = {
  sorts: ["createdAt", "title"],
  facets: ["status", "kind"],
  filters: ["status", "kind"],
  search: true,
};

const SPEC = { entity: "thing", surface: SURFACE };

function facetOf(args: Record<string, unknown>): unknown {
  const filters = args["filters"];

  return typeof filters === "object" && filters !== null && "facet" in filters
    ? filters.facet
    : undefined;
}

function listOf(reply: (args: Record<string, unknown>) => unknown) {
  const calls: Record<string, unknown>[] = [];

  const call: BlockCall = (_fn, args, then) => {
    calls.push(args);

    return AsyncResult.from(async () => ok(await then(reply(args))));
  };

  const list = entityList({
    ...SPEC,
    call,
    tenant: () => AsyncResult.ok("org-1"),
    fn: "list_things",
    rowOf: (row) => ({ id: String(row["id"]) }),
  });

  return { list, calls };
}

describe("listFilters with custom fields", () => {
  const FIELD_SPEC = {
    entity: "thing",
    surface: { ...SURFACE, customFields: true },
  };

  it("reads field.<key> filters into fields and a field sort into sortField", () => {
    const result = listFilters(FIELD_SPEC, {
      filters: { status: ["open"], "field.region": ["EMEA", "APAC"] },
      sort: { by: "fieldNumber.seats", direction: "desc" },
    });

    expect(result.ok && result.data).toEqual({
      status: ["open"],
      fields: { region: ["EMEA", "APAC"] },
      sort: "fieldNumber",
      sortField: "seats",
      direction: "desc",
    });
  });

  it("sorts a text field with field.<key>", () => {
    const result = listFilters(FIELD_SPEC, { sort: { by: "field.region" } });

    expect(result.ok && result.data).toEqual({
      sort: "field",
      sortField: "region",
    });
  });

  it("refuses field names when the surface does not read custom fields", () => {
    const filter = listFilters(SPEC, { filters: { "field.region": ["x"] } });
    const sort = listFilters(SPEC, { sort: { by: "field.region" } });

    expect(filter.ok).toBe(false);
    expect(sort.ok).toBe(false);
  });

  it("refuses an empty field key", () => {
    expect(listFilters(FIELD_SPEC, { sort: { by: "field." } }).ok).toBe(false);
  });
});

describe("listFilters", () => {
  it("passes sort, list filters, text, cursor and limit to the SQL filters", () => {
    const result = listFilters(SPEC, {
      sort: { by: "title", direction: "desc" },
      filters: { status: ["open", "done"] },
      q: "pump",
      after: encodePageCursor(["a", "b"]),
      limit: 5,
    });

    expect(result).toEqual({
      ok: true,
      data: {
        sort: "title",
        direction: "desc",
        status: ["open", "done"],
        search: "pump",
        after: ["a", "b"],
        limit: 5,
      },
      error: null,
    });
  });

  it("adds the always-on filters of the block first", () => {
    const result = listFilters({ ...SPEC, base: { mine: true } });

    expect(result.ok && result.data).toEqual({ mine: true });
  });

  it("rejects an undeclared sort, filter or text search", () => {
    const sort = listFilters(SPEC, { sort: { by: "colour" } });
    const filter = listFilters(SPEC, { filters: { colour: ["red"] } });
    const text = listFilters({ entity: "thing", surface: {} }, { q: "x" });

    for (const result of [sort, filter, text]) {
      expect(result.ok).toBe(false);
      expect(result.error?.kind).toBe("invalid_input");
    }
  });

  it("rejects a cursor no page returned", () => {
    const result = listFilters(SPEC, { after: '["a","b"]' });

    expect(result.ok).toBe(false);
    expect(result.error).toMatchObject({
      kind: "invalid_input",
      hint: "CURSOR_INVALID",
    });
  });

  it("sends the first term of a list of sorts and keeps the single form unchanged", () => {
    const single = listFilters(SPEC, {
      sort: { by: "title", direction: "desc" },
    });

    const several = listFilters(SPEC, {
      sort: [{ by: "title", direction: "desc" }, { by: "createdAt" }],
    });

    expect(several).toEqual(single);
    expect(several.ok && several.data).toEqual({
      sort: "title",
      direction: "desc",
    });
  });

  it("rejects an undeclared, repeated or fourth sort term in a list", () => {
    const sorts = (...by: string[]) =>
      listFilters(SPEC, { sort: by.map((name) => ({ by: name })) });

    expect(sorts("title", "colour").error?.message).toContain('"colour"');
    expect(sorts("title", "title").error?.message).toContain("twice");
    expect(
      sorts("title", "createdAt", "title", "createdAt").error?.message,
    ).toContain("at most 3");
    expect(sorts().ok).toBe(true);
  });

  it("ignores an empty text", () => {
    const result = listFilters({ entity: "thing", surface: {} }, { q: "" });

    expect(result.ok).toBe(true);
  });
});

describe("entityList sorted report", () => {
  const empty = () => ({ items: [], hasMore: false, nextCursor: null });

  it("lists the first term as applied and the rest as ignored", async () => {
    const { list, calls } = listOf(empty);

    const page = await list
      .page({
        sort: [
          { by: "title", direction: "asc" },
          { by: "createdAt", direction: "desc" },
        ],
      })
      .orThrow();

    expect(page.sorted).toEqual({
      applied: [{ by: "title", direction: "asc" }],
      ignored: [{ by: "createdAt", direction: "desc" }],
    });
    expect(calls[0]).toEqual({
      tenant: "org-1",
      filters: { sort: "title", direction: "asc", paged: true },
    });
  });

  it("reports a single sort as applied with nothing ignored, and nothing without a sort", async () => {
    const { list } = listOf(empty);

    const one = await list.page({ sort: { by: "title" } }).orThrow();
    const none = await list.page().orThrow();

    expect(one.sorted).toEqual({ applied: [{ by: "title" }], ignored: [] });
    expect(none).not.toHaveProperty("sorted");
  });

  it("keeps the keyset cursor of the first term when the list is longer", async () => {
    const cursor = ["2026-01-01", "id-1"];
    const reply = () => ({ items: [], hasMore: true, nextCursor: cursor });
    const { list, calls } = listOf(reply);

    const first = await list.page({ sort: { by: "title" } }).orThrow();

    const second = await list
      .page({
        sort: [{ by: "title" }, { by: "createdAt" }],
        ...(first.nextCursor === null ? {} : { after: first.nextCursor }),
      })
      .orThrow();

    expect(second.nextCursor).toEqual(first.nextCursor);
    expect(calls[1]?.["filters"]).toEqual({
      sort: "title",
      after: cursor,
      paged: true,
    });
  });
});

describe("entityList", () => {
  it("reads a page and maps its rows", async () => {
    const { list, calls } = listOf(() => ({
      items: [{ id: "1" }],
      hasMore: false,
      nextCursor: null,
    }));

    const page = await list.page({ filters: { status: ["open"] } }).orThrow();

    expect(page.items).toEqual([{ id: "1" }]);
    expect(calls).toEqual([
      { tenant: "org-1", filters: { status: ["open"], paged: true } },
    ]);
  });

  it("counts every declared facet by default, in one call each", async () => {
    const { list, calls } = listOf((args) => ({
      facet: facetOf(args),
      values: [{ value: "a", count: { value: 4, exact: true } }],
    }));

    const facets = await list.facets({ q: "pump" }).orThrow();

    expect(facets.map((facet) => facet.facet)).toEqual(["status", "kind"]);
    expect(facets[0]?.values).toEqual([
      { value: "a", count: { value: 4, exact: true } },
    ]);
    expect(calls).toHaveLength(2);
    expect(calls[0]).toEqual({
      tenant: "org-1",
      filters: { search: "pump", facet: "status" },
    });
  });

  it("rejects a facet the entity does not declare without calling", async () => {
    const { list, calls } = listOf(() => ({}));

    const result = await list.facets({ facets: ["colour"] });

    expect(result.ok).toBe(false);
    expect(calls).toEqual([]);
  });

  it("returns the count with its exactness", async () => {
    const { list } = listOf(() => ({ value: 10_000, exact: false }));

    await expect(list.count().orThrow()).resolves.toEqual({
      value: 10_000,
      exact: false,
    });
  });

  it("fails a count the SQL answered with something else", async () => {
    const { list } = listOf(() => ({ value: "ten" }));

    const result = await list.count();

    expect(result.ok).toBe(false);
  });
});

describe("entityList with a per-call organization (ADR 0939)", () => {
  function callListOf(optionTenant?: string) {
    const calls: { fn: string; args: Record<string, unknown> }[] = [];

    const call: BlockCall = (fn, args, then) => {
      calls.push({ fn, args });

      return AsyncResult.from(async () =>
        ok(await then({ value: 3, exact: true })),
      );
    };

    const list = entityList<{ id: string }, { organizationId?: string }>({
      ...SPEC,
      call,
      tenant: tenantOrOption(optionTenant),
      fn: "list_things",
      rowOf: (row) => ({ id: String(row["id"]) }),
    });

    return { list, calls };
  }

  it("reads the organization of the call and leaves it out of the filters", async () => {
    const { list, calls } = callListOf("block-org");

    expect(await list.count({ organizationId: "call-org" }).orThrow()).toEqual({
      value: 3,
      exact: true,
    });
    expect(calls[0]?.args).toEqual({
      tenant: "call-org",
      filters: { count: true },
    });
  });

  it("falls back to the block's tenant option", async () => {
    const { list, calls } = callListOf("block-org");

    await list.count().orThrow();

    expect(calls[0]?.args["tenant"]).toBe("block-org");
  });

  it("fails with TENANT_REQUIRED when neither names an organization", async () => {
    const { list, calls } = callListOf();
    const result = await list.count();

    expect(result.ok).toBe(false);
    expect(!result.ok && result.error.hint).toBe("TENANT_REQUIRED");
    expect(calls).toHaveLength(0);
  });
});

describe("entityList export", () => {
  it("streams the rows of page under the same filters", async () => {
    const { list, calls } = listOf((args) => {
      const filters = args["filters"] as Record<string, unknown>;
      const after = filters["after"] as string[] | undefined;

      return after === undefined
        ? {
            items: [{ id: "1" }, { id: "2" }],
            hasMore: true,
            nextCursor: ["2"],
          }
        : { items: [{ id: "3" }], hasMore: false, nextCursor: null };
    });

    let text = "";

    for await (const chunk of list.export({
      filters: { status: ["open"] },
      pageSize: 2,
    })) {
      text += chunk;
    }

    expect(text).toBe("id\r\n1\r\n2\r\n3\r\n");
    expect(calls).toHaveLength(2);
    expect(calls[0]).toMatchObject({
      tenant: "org-1",
      filters: { status: ["open"], paged: true, limit: 2 },
    });
  });

  it("sends the per-call organization id on every page", async () => {
    const tenants: unknown[] = [];

    const call: BlockCall = (_fn, args, then) => {
      tenants.push(args["tenant"]);

      return AsyncResult.from(async () =>
        ok(
          await then({
            items: [{ id: "1" }],
            hasMore: false,
            nextCursor: null,
          }),
        ),
      );
    };

    const list = entityList<{ id: string }, { organizationId?: string }>({
      ...SPEC,
      call,
      tenant: tenantOrOption("block-org"),
      fn: "list_things",
      rowOf: (row) => ({ id: String(row["id"]) }),
    });

    let text = "";

    for await (const chunk of list.export({ organizationId: "call-org" })) {
      text += chunk;
    }

    expect(text).toBe("id\r\n1\r\n");
    expect(tenants).toEqual(["call-org"]);
  });
});

describe("foundOrNotFound", () => {
  it("returns the value, or a not_found error for a missing one", async () => {
    await expect(
      foundOrNotFound("thing", { id: "1" }, "1").orThrow(),
    ).resolves.toEqual({ id: "1" });

    for (const missing of [null, undefined]) {
      const result = await foundOrNotFound("thing", missing, "9");

      expect(result.ok).toBe(false);
      expect(result.error?.kind).toBe("not_found");
      expect(result.error?.message).toBe("no thing has the id 9");
    }
  });
});
