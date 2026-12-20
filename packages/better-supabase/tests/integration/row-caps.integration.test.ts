import { createClient } from "@supabase/supabase-js";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { openPg } from "../fixtures/pg.ts";
import { stackDbUrl, stackUrl } from "./stack-env.ts";

const url = stackUrl();

const secretKey =
  process.env["SUPABASE_SECRET_KEY"] ??
  "sb_secret_N7UND0UgjKTVK-Uodkm0Hg_xSvEMPvz";

const dbUrl = stackDbUrl();

const GLOBEX = "00000000-0000-4000-8000-000000000002";
const PREFIX = `cap-${Date.now()}-`;

const source = await openPg(dbUrl);

describe.skipIf(!source)("row caps against the local stack", () => {
  const db = source!;

  const betterSupabase = createSupabase(schema, {
    maxRows: 1000,
    truncation: "warn",
    logger: { debug() {}, info() {}, warn() {}, error() {} },
  });

  const admin = betterSupabase.connect(
    createClient(url, secretKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    }),
  );

  beforeAll(async () => {
    await admin.tags
      .create(
        Array.from({ length: 1001 }, (_, index) => ({
          organizationId: GLOBEX,
          name: `${PREFIX}${String(index).padStart(4, "0")}`,
        })),
        { returning: false },
      )
      .orThrow();
  });

  afterAll(async () => {
    await admin.tags.delete({ where: { name: { startsWith: PREFIX } } });
    await db.close();
  });

  it("marks a read cut short by db-max-rows as truncated", async () => {
    const seen: boolean[] = [];

    const off = betterSupabase.on("query", (event) =>
      seen.push(event.truncated),
    );

    const capped = await admin.tags
      .list({ select: ["id", "name"], where: { name: { startsWith: PREFIX } } })
      .orThrow();

    const page = await admin.tags
      .list({
        select: ["id"],
        where: { name: { startsWith: PREFIX } },
        limit: 1000,
      })
      .orThrow();

    off();

    expect(capped).toHaveLength(1000);
    expect(page).toHaveLength(1000);
    expect(seen).toEqual([true, false]);
  });

  it("returns a truncated error for a cut read by default", async () => {
    const strict = createSupabase(schema, {
      maxRows: 1000,
      logger: { debug() {}, info() {}, warn() {}, error() {} },
    }).connect(
      createClient(url, secretKey, {
        auth: { persistSession: false, autoRefreshToken: false },
      }),
    );

    const cut = await strict.tags.list({
      select: ["id"],
      where: { name: { startsWith: PREFIX } },
    });

    expect(cut.ok ? "ok" : cut.error.kind).toBe("truncated");
  });

  it("orders by the primary key so repeated reads agree", async () => {
    const read = () =>
      admin.tags
        .list({ select: ["id"], where: { name: { startsWith: PREFIX } } })
        .orThrow();

    const first = await read();
    const ids = first.map((row) => row.id);

    expect(ids).toEqual(ids.toSorted());
    expect((await read()).map((row) => row.id)).toEqual(ids);
  });
});
