import { describe, expect, it } from "vitest";

import type { TextFile } from "../../../src/cli/doctor/rules.ts";

import {
  clientViews,
  projectViews,
  throughViews,
  viewedText,
} from "../../../src/cli/doctor/client-views.ts";
import { sourceModel } from "../../../src/cli/doctor/source-scan.ts";

const lines = (...body: string[]): string => body.join("\n");

const factory =
  'import { withBetterResult } from "better-supabase/better-result";';

describe("projectViews", () => {
  it("finds functions that pass their first parameter to the factory", () => {
    const sources: TextFile[] = [
      {
        path: "src/db-result.ts",
        text: lines(
          factory,
          "export function withDomainResult(db, mapError) {",
          "  const resolve = () => withBetterResult(db, { Result, mapError });",
          "  return resolve();",
          "}",
        ),
      },
      {
        path: "src/tenant.ts",
        text: lines(
          'import { withDomainResult } from "./db-result";',
          "export const withTenantResult = (client) =>",
          "  withDomainResult(client, toTenantError);",
        ),
      },
    ];

    expect([...projectViews(sources).wrappers].toSorted()).toEqual([
      "withDomainResult",
      "withTenantResult",
    ]);
  });

  it("finds module-level views, but not a view inside a function", () => {
    const sources: TextFile[] = [
      {
        path: "src/lib/db.ts",
        text: lines(
          factory,
          "export const rdb = withBetterResult(ctx.db, toResult);",
          "function local() {",
          "  const inner = withBetterResult(db, toResult);",
          "}",
        ),
      },
    ];

    expect([...projectViews(sources).modules]).toEqual([["rdb", "ctx.db"]]);
  });

  it("ignores a factory of the same name from another module", () => {
    const sources: TextFile[] = [
      {
        path: "src/other.ts",
        text: lines(
          'import { withBetterResult } from "./results";',
          "export const wrap = (db) => withBetterResult(db, {});",
        ),
      },
    ];

    expect([...projectViews(sources).wrappers]).toEqual([]);
  });
});

describe("clientViews and throughViews", () => {
  it("maps a call through a view, and a view of a view, to the client", () => {
    const model = sourceModel(
      lines(
        factory,
        "export async function load(ctx) {",
        "  const rdb = withBetterResult(ctx.db, { Result, mapError });",
        "  const again = withBetterResult(rdb, { Result, mapError });",
        "  await again.customers.list();",
        "}",
        "rdb.orders.list();",
      ),
    );

    const views = clientViews(model, projectViews([]));

    expect(views.map(({ name, client }) => ({ name, client }))).toEqual([
      { name: "rdb", client: "ctx.db" },
      { name: "again", client: "ctx.db" },
    ]);

    const paths = throughViews(model.calls, views).map((call) => call.path);

    expect(paths).toContain("ctx.db.customers.list");
    // Outside the function that binds it, `rdb` is not the view.
    expect(paths).toContain("rdb.orders.list");
  });

  it("rewrites the entry of a Promise.all", () => {
    const text = lines(
      factory,
      "const rdb = withBetterResult(db, { Result, mapError });",
      "await rdb.customers.list();",
    );

    const views = clientViews(sourceModel(text), projectViews([]));
    const at = text.indexOf("await rdb");

    expect(viewedText(views, "await rdb.customers.list()", at)).toBe(
      "await db.customers.list()",
    );
    expect(viewedText(views, "other.customers.list()", at)).toBe(
      "other.customers.list()",
    );
  });
});
