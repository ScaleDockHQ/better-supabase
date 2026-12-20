import type { PoolClient } from "pg";

import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { Pause } from "./interleave.ts";

import { renderBlocks } from "../../src/sql/render.ts";
import { dbUrl, reachable } from "./block-session.ts";
import { backendPid, pauseOwner, waitUntilBlocked } from "./interleave.ts";

const live = await reachable();
const SCHEMA = `bsb_outbox_race_${crypto.randomUUID().slice(0, 8)}`;

/**
 * `outbox_claim` across real sessions, each step ordered by a lock instead of a
 * timer. The block renders into a schema of its own, so the pause below touches
 * no other file's objects.
 */
describe.skipIf(!live)("outbox claims across sessions", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 6 });
  let registered = true;
  let pause: Pause | undefined;

  beforeAll(async () => {
    const { rows } = await pool.query(
      "select to_regclass('better_supabase.blocks') is not null and exists (select 1 from better_supabase.blocks where name = 'outbox') as present",
    );

    registered = Boolean(rows[0]?.present);
    const client = await pool.connect();

    try {
      await client.query("begin");

      for (const file of renderBlocks(["outbox"], {
        modules: { outbox: { schema: SCHEMA, idType: "text" } },
        rerunnable: true,
      })) {
        await client.query(file.contents);
      }

      await client.query("commit");
    } catch (error) {
      await client.query("rollback");
      throw error;
    } finally {
      client.release();
    }

    pause = await pauseOwner(pool, {
      schema: SCHEMA,
      fn: `${SCHEMA}.outbox_claim(text, text, integer, interval)`,
      paused: `${SCHEMA}.outbox_events`,
      readable: [`${SCHEMA}.outbox_consumers`],
    });
  });

  afterAll(async () => {
    try {
      await pause?.drop();
      await pool.query(`drop schema if exists ${SCHEMA} cascade`);

      if (!registered) {
        await pool.query(
          "delete from better_supabase.blocks where name = 'outbox'",
        );
      }
    } finally {
      await pool.end();
    }
  });

  const claim = async (
    client: PoolClient | Pool,
    consumer: string,
    owner: string,
  ): Promise<readonly { type: string }[]> => {
    const { rows } = await client.query<{
      events: readonly { type: string }[];
    }>(`select ${SCHEMA}.outbox_claim($1, $2, 100) as events`, [
      consumer,
      owner,
    ]);

    return rows[0]?.events ?? [];
  };

  const emit = (client: PoolClient | Pool, type: string): Promise<unknown> =>
    client.query(`select ${SCHEMA}.emit_event($1, '{}'::jsonb)`, [type]);

  it("never moves the cursor past an event that commits during a claim", async () => {
    // A claim that matches nothing moves the cursor past the settled events
    // it scanned. Before 2c6b631fa8 it read the settled horizon again in that
    // second statement, so an event committing between the two statements
    // counted as settled there and the cursor jumped over it.
    await pool.query(`select ${SCHEMA}.outbox_register('race', '{race.*}')`);
    await emit(pool, "other.before");

    const writer = await pool.connect();
    const claimer = await pool.connect();

    try {
      await writer.query("begin");
      await emit(writer, "race.late");

      // The claim reads the events, then stops on the pause while that read
      // still holds the snapshot from before the writer commits.
      const pid = await backendPid(claimer);

      await pause!.hold();
      const first = claim(claimer, "race", "w1");

      await waitUntilBlocked(pool, pid, first);
      await writer.query("commit");
      await pause!.release();

      expect(await first).toEqual([]);
    } finally {
      await pause!.release();
      await writer.query("rollback");
      writer.release();
      claimer.release();
    }

    const second = await claim(pool, "race", "w1");

    expect(second.map((event) => event.type)).toEqual(["race.late"]);
  });

  it("leases a consumer to one of two sessions that claim it at once", async () => {
    await pool.query(`select ${SCHEMA}.outbox_register('lease', '{lease.*}')`);
    await emit(pool, "lease.one");

    const first = await pool.connect();
    const second = await pool.connect();

    try {
      await first.query("begin");

      expect(
        (await claim(first, "lease", "a")).map((event) => event.type),
      ).toEqual(["lease.one"]);

      // The second claim waits on the consumer row the first one updated,
      // then sees the lease the first one committed and gets nothing.
      const pid = await backendPid(second);
      const late = claim(second, "lease", "b");

      await waitUntilBlocked(pool, pid, late);
      await first.query("commit");

      expect(await late).toEqual([]);
    } finally {
      await first.query("rollback");
      first.release();
      second.release();
    }

    const { rows } = await pool.query<{ owner: string }>(
      `select lease_owner as owner from ${SCHEMA}.outbox_consumers where name = 'lease'`,
    );

    expect(rows).toEqual([{ owner: "a" }]);
  });
});
