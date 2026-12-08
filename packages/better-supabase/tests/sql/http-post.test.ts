import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { isPublicAddress } from "../../src/blocks/webhooks/url-policy.ts";
import {
  HTTP_MAX_TIMEOUT_MS,
  httpPostCall,
} from "../../src/sql/http-post-call.ts";
import {
  httpHelperSql,
  PRIVATE_V4_CIDRS,
  PRIVATE_V6_CIDRS,
} from "../../src/sql/http-post.ts";
import { preludeSql } from "../../src/sql/pipeline/prelude.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const call = (timeoutMs: number) =>
  httpPostCall({
    url: "v_url",
    body: "'{}'::jsonb",
    headers: "'{}'::jsonb",
    timeoutMs,
    source: "test",
  });

const v4 = (value: number): string =>
  [24, 16, 8, 0]
    .map((shift) => String(Math.floor(value / 2 ** shift) % 256))
    .join(".");

const inV4Cidrs = (value: number): boolean =>
  PRIVATE_V4_CIDRS.some((cidr) => {
    const [base = "", bits = "0"] = cidr.split("/");

    const start = base
      .split(".")
      .reduce((sum, octet) => sum * 256 + Number(octet), 0);

    const size = 2 ** (32 - Number(bits));

    return value >= start && value < start + size;
  });

describe("httpPostCall", () => {
  it("requires a timeout from 1 ms to a minute", () => {
    expect(call(55_000)).toContain("timeout_ms := 55000,");
    expect(call(1)).toContain("timeout_ms := 1,");

    for (const bad of [0, -1, 1.5, HTTP_MAX_TIMEOUT_MS + 1, Number.NaN]) {
      expect(() => call(bad)).toThrow(RangeError);
    }
  });

  it("passes every argument by name", () => {
    const sql = httpPostCall({
      url: "v_url",
      body: "v_body",
      headers: "v_headers",
      timeoutMs: 1000,
      source: "it's",
      signingSecret: "v_secret",
      signingId: "v_id",
      maxWaitSeconds: 5,
      skipOnReject: true,
    });

    expect(sql).toBe(`better_supabase.http_post(
    url := v_url,
    body := v_body,
    headers := v_headers,
    timeout_ms := 1000,
    source := 'it''s',
    signing_secret := v_secret,
    signing_id := v_id,
    max_wait_seconds := 5,
    skip_on_reject := true
  )`);
  });
});

describe("httpHelperSql", () => {
  const sql = httpHelperSql({ rerunnable: false });

  it("gives the timeout no default", () => {
    expect(sql).toContain(
      "  headers jsonb,\n  timeout_ms integer,\n  source text default",
    );
    expect(sql).not.toMatch(/timeout_ms integer default/u);
  });

  it("checks headers, the timeout, the URL, pg_net and the backlog before it queues", () => {
    const body = sql.slice(sql.indexOf("function better_supabase.http_post("));
    const queued = body.indexOf("select %s(url := $1");

    for (const hint of [
      "HTTP_POST_TIMEOUT",
      "HTTP_POST_HEADERS",
      "HTTP_POST_URL",
      "HTTP_POST_NO_PG_NET",
      "HTTP_POST_BACKLOG",
    ]) {
      expect(body.indexOf(`'${hint}'`)).toBeGreaterThan(-1);
      expect(body.indexOf(`'${hint}'`)).toBeLessThan(queued);
    }

    expect(body).toContain("pg_catalog.jsonb_typeof(v_headers) <> 'object'");
    expect(body).not.toContain("to_regprocedure('net.http_post(");
  });

  it("creates its table once for a schema file and again for a migration", () => {
    expect(sql).toContain("create table better_supabase.http_requests (");
    expect(httpHelperSql({ rerunnable: true })).toContain(
      "create table if not exists better_supabase.http_requests (",
    );
  });

  it("keeps every function from anon and authenticated", () => {
    const functions = [
      ...sql.matchAll(/create or replace function better_supabase\.(\w+)\(/gu),
    ].map(([, name]) => name);

    expect(functions).toHaveLength(6);

    for (const name of functions) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function better_supabase\\.${name ?? ""}\\([^)]*\\) from public, anon, authenticated;`,
          "u",
        ),
      );
    }
  });
});

describe("the SQL URL policy", () => {
  it("refuses the same IPv4 ranges as publicUrl()", () => {
    // Every block boundary, and a fixed spread of addresses across the space.
    const samples = new Set<number>();

    for (const cidr of PRIVATE_V4_CIDRS) {
      const [base = "", bits = "0"] = cidr.split("/");

      const start = base
        .split(".")
        .reduce((sum, octet) => sum * 256 + Number(octet), 0);

      const end = start + 2 ** (32 - Number(bits));

      for (const value of [start - 1, start, end - 1, end]) {
        if (value >= 0 && value < 2 ** 32) {
          samples.add(value);
        }
      }
    }

    for (let value = 7; value < 2 ** 32; value += 65_537 * 13) {
      samples.add(value);
    }

    const mismatches = [...samples]
      .filter((value) => isPublicAddress(v4(value)) === inV4Cidrs(value))
      .map(v4);

    expect(mismatches).toEqual([]);
  });

  it("refuses the IPv6 ranges publicUrl() refuses outright", () => {
    const addresses = PRIVATE_V6_CIDRS.map((cidr) => {
      const [base = ""] = cidr.split("/");

      return base.endsWith("::") ? `${base}1` : base;
    });

    expect(addresses.filter((address) => isPublicAddress(address))).toEqual([]);
  });
});

describe("prelude", () => {
  const file = (contents: string) =>
    ({ module: "x", kind: "schema", path: "x.sql", contents }) as const;

  it("defines the helper only when a module file calls it", () => {
    const queue = renderBlocks(["queue"], {}).find(
      (each) => each.module === "prelude",
    )!.contents;

    expect(queue).toContain("create table better_supabase.http_requests (");
    expect(
      preludeSql(
        {},
        ["x"],
        [file("perform better_supabase.http_post(url := 1);")],
      ),
    ).toContain("create or replace function better_supabase.http_post(");
    expect(preludeSql({}, ["x"], [file("select 1;")])).not.toContain(
      "better_supabase.http_post(",
    );
  });
});

describe("pg_net callers", () => {
  it("leave net.http_post to the helper", () => {
    const dir = join(import.meta.dirname, "../../src/sql");

    const files = readdirSync(dir, { recursive: true, encoding: "utf-8" })
      .filter((name) => name.endsWith(".ts") && name !== "http-post.ts")
      .filter((name) =>
        readFileSync(join(dir, name), "utf-8").includes("net.http_post"),
      );

    expect(files).toEqual([]);
  });
});
