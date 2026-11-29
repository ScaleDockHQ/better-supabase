import type pg from "pg";

import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { Client } from "../src/client.ts";
import { connect, eventually, unique } from "../src/db.ts";
import { startServer } from "../src/server.ts";

let pool: pg.Pool;

beforeAll(() => {
  pool = connect();
});

afterAll(async () => {
  await pool.end();
});

describe("a subscribed session hears an outbox row", () => {
  it("delivers deal.updated after the relay", async () => {
    const server = await startServer({
      command: "dev",
      delivery: "poll",
      env: { EVE_WORLD_TENANT: "00000000-0000-4000-8000-000000000001" },
    });

    try {
      const client = new Client(server.url);
      const id = await client.create(unique("subscribe tool:eve__subscribe"));
      await client.waitFor(id, "turn.settled");

      // outbox_events.tenant_id is uuid, so the tenant cannot be a slug.
      await pool.query(
        `select better_supabase.emit_event($1, $2::jsonb, $3, $4, null, null)`,
        [
          "deal.updated",
          JSON.stringify({ id: "row-1" }),
          "deal/row-1",
          "00000000-0000-4000-8000-000000000001",
        ],
      );

      const relay = await fetch(`${server.url}/subscriptions`, {
        method: "POST",
      });

      expect(relay.status).toBe(204);

      const delivered = await eventually(async () => {
        const read = await client.history(id);

        return read.events.some((event) =>
          JSON.stringify(event).includes("deal.updated"),
        )
          ? read
          : undefined;
      });

      expect(JSON.stringify(delivered.events)).toContain("deal/row-1");
    } finally {
      await server.stop();
    }
  });
});
