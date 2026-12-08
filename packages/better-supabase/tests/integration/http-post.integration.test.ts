import type { IncomingHttpHeaders, Server } from "node:http";
import type { AddressInfo } from "node:net";

import { createHmac } from "node:crypto";
import { createServer } from "node:http";
import { env } from "node:process";
import { setTimeout as sleep } from "node:timers/promises";
import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { publicUrl } from "../../src/blocks/webhooks/url-policy.ts";
import { HTTP_ALLOW_HOSTS_SECRET } from "../../src/sql/http-post-call.ts";
import { dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

// How the database reaches the test process: a native Postgres shares the
// host's network, a container goes through host.docker.internal.
const HOST =
  env["WORKFLOW_TEST_HOST"] ??
  (env["SUPABASE_RUNTIME"] === "native" ? "127.0.0.1" : "host.docker.internal");

const pool = new Pool({ connectionString: dbUrl });
let createdPgNet = false;
let server: Server;
let base = "";

interface Received {
  readonly path: string;
  readonly headers: IncomingHttpHeaders;
  readonly body: string;
}

const received: Received[] = [];

async function until<T>(
  read: () => Promise<T | undefined>,
  ms = 20_000,
): Promise<T> {
  const deadline = Date.now() + ms;

  while (Date.now() < deadline) {
    const value = await read();

    if (value !== undefined) {
      return value;
    }

    await sleep(100);
  }

  throw new Error("timed out");
}

const post = async (
  path: string,
  extra = "",
  values: readonly unknown[] = [],
): Promise<string> => {
  const { rows } = await pool.query<{ id: string }>(
    `select better_supabase.http_post($1, $2::jsonb, '{"content-type": "application/json"}', 2000, 'integration'${extra}) as id`,
    [`${base}${path}`, JSON.stringify({ path }), ...values],
  );

  return rows[0]!.id;
};

// Hosts publicUrl() refuses, with addresses and spellings curl also reads.
const REFUSED = [
  "http://example.com/",
  "https://user:pw@example.com/",
  "https://localhost/",
  "https://db.internal/",
  "https://printer.local/",
  "https://router.home.arpa/",
  "https://intranet/",
  "https://10.1.2.3/",
  "https://100.64.0.1/",
  "https://127.0.0.1:8080/",
  "https://169.254.169.254/latest/meta-data",
  "https://172.20.0.1/",
  "https://192.168.1.1/",
  "https://198.18.0.1/",
  "https://224.0.0.1/",
  "https://127.1/",
  "https://0x7f000001/",
  "https://2130706433/",
  "https://[::1]/",
  "https://[::]/",
  "https://[::ffff:127.0.0.1]/",
  "https://[::ffff:a9fe:a9fe]/",
  "https://[64:ff9b::a00:1]/",
  "https://[2002:c0a8:101::1]/",
  "https://[2001::1]/",
  "https://[fc00::1]/",
  "https://[fe80::1]/",
  "https://[ff02::1]/",
  "https://[2001:db8::1]/",
  "ftp://example.com/",
  "file:///etc/passwd",
];

const ACCEPTED = [
  "https://example.com/hook",
  "https://api.example.com:8443/v1/hook?x=1#y",
  "https://8.8.8.8/",
  "https://[2606:4700:4700::1111]/",
  "https://[::ffff:8.8.8.8]/",
  "https://[2002:808:808::1]/",
];

beforeAll(async () => {
  if (!live) {
    return;
  }

  const installed = await pool.query(
    "select 1 from pg_extension where extname = 'pg_net'",
  );

  if (installed.rowCount === 0) {
    await pool.query("create extension pg_net");
    createdPgNet = true;
  }

  server = createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => chunks.push(chunk));
    req.on("end", () => {
      received.push({
        path: req.url ?? "/",
        headers: req.headers,
        body: Buffer.concat(chunks).toString("utf-8"),
      });
      res.writeHead(req.url === "/fail" ? 500 : 200);
      res.end("done");
    });
  });
  await new Promise<void>((resolve) => {
    server.listen(0, "0.0.0.0", resolve);
  });
  const { port } = server.address() as AddressInfo;
  base = `http://${HOST}:${String(port)}`;
});

afterAll(async () => {
  if (live) {
    await pool.query("delete from vault.secrets where name = $1", [
      HTTP_ALLOW_HOSTS_SECRET,
    ]);
    await new Promise((resolve) => {
      server.close(resolve);
    });

    if (createdPgNet) {
      await pool.query("drop extension pg_net");
    }
  }

  await pool.end();
});

describe.skipIf(!live)("better_supabase.http_post", () => {
  it("refuses every URL publicUrl({ resolve: false }) refuses", async () => {
    const allow = publicUrl({ resolve: false });

    const typescript = await Promise.all(
      [...REFUSED, ...ACCEPTED].map(async (url) => ({
        url,
        allowed: await allow(new URL(url)),
      })),
    );

    expect(
      typescript.filter((row) => REFUSED.includes(row.url) === row.allowed),
    ).toEqual([]);

    const problems = await pool.query<{ url: string; problem: string | null }>(
      "select u as url, better_supabase.http_url_problem(u) as problem from unnest($1::text[]) u",
      [[...REFUSED, ...ACCEPTED]],
    );

    expect(
      problems.rows.filter(
        (row) => REFUSED.includes(row.url) === (row.problem === null),
      ),
    ).toEqual([]);
  });

  it("sends a signed request to a listener named in the allow list", async () => {
    await expect(post("/refused")).rejects.toMatchObject({
      hint: "HTTP_POST_URL",
    });

    await pool.query("select vault.create_secret($1, $2)", [
      HOST,
      HTTP_ALLOW_HOSTS_SECRET,
    ]);

    const id = await post(
      "/signed",
      ", signing_secret := $3, signing_id := $4",
      ["integration-secret", "job:1:1"],
    );

    const request = await until(async () =>
      received.find((entry) => entry.path === "/signed"),
    );

    const [, t = "", v1 = ""] =
      /^t=(\d+),v1=([0-9a-f]{64})$/u.exec(
        String(request.headers["x-bsb-signature"]),
      ) ?? [];

    expect(v1).toBe(
      createHmac("sha256", "integration-secret")
        .update(`${t}.job:1:1.${request.body}`)
        .digest("hex"),
    );
    expect(JSON.parse(request.body)).toEqual({ path: "/signed" });
    expect(request.headers["content-type"]).toBe("application/json");

    // The response arrives, then the next cleanup deletes it with its id.
    await until(async () => {
      const row = await pool.query(
        "select 1 from net._http_response where id = $1",
        [id],
      );

      return row.rowCount === 1 ? true : undefined;
    });

    await pool.query("select better_supabase.http_cleanup()");

    const left = await pool.query<{ responses: number; requests: number }>(
      `select
        (select count(*)::int from net._http_response where id = $1) as responses,
        (select count(*)::int from better_supabase.http_requests where id = $1) as requests`,
      [id],
    );

    expect(left.rows[0]).toEqual({ responses: 0, requests: 0 });
  });

  it("keeps a failed response for http_response, which deletes it as it reads it", async () => {
    const id = await post("/fail");

    const response = await until(async () => {
      await pool.query("select better_supabase.http_cleanup()");

      const row = await pool.query<{ response: { status: number } | null }>(
        "select better_supabase.http_response($1) as response",
        [id],
      );

      return row.rows[0]?.response ?? undefined;
    });

    expect(response.status).toBe(500);

    const left = await pool.query(
      "select 1 from net._http_response where id = $1",
      [id],
    );

    expect(left.rowCount).toBe(0);
  });
});
