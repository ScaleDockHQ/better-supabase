import type { PoolClient } from "pg";

import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

/**
 * The last seat across real connections. The fixture stack has the bookings
 * module in `better_supabase`; this file commits a resource and a service of
 * its own tenant, books from two transactions at once as the service role, and
 * deletes everything it made. The exclusion constraints on `bookings` and
 * `booking_seats` are what settle the race: the second transaction waits for
 * the first and then finds no free seat.
 */
describe.skipIf(!live)("concurrent bookings for the last seat", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 6 });
  const tenant = crypto.randomUUID();
  const resource = crypto.randomUUID();
  const service = crypto.randomUUID();
  // Two days ahead at 10:00 UTC, always inside the hours set below.
  const day = new Date(Date.now() + 2 * 86_400_000).toISOString().slice(0, 10);

  const at = (hour: number): string =>
    `${day}T${String(hour).padStart(2, "0")}:00:00Z`;

  beforeAll(async () => {
    await pool.query(
      "insert into better_supabase.booking_resources (id, tenant_id, name, capacity) values ($1, $2, 'Race room', 2)",
      [resource, tenant],
    );
    await pool.query(
      `insert into better_supabase.booking_availability (tenant_id, resource_id, weekday, starts_at, ends_at)
       select $1, $2, d, time '00:00', time '23:59' from generate_series(1, 7) d`,
      [tenant, resource],
    );
    await pool.query(
      "insert into better_supabase.booking_services (id, tenant_id, name, duration, max_party) values ($1, $2, 'Race', interval '1 hour', 2)",
      [service, tenant],
    );
  });

  afterAll(async () => {
    try {
      await pool.query(
        "delete from better_supabase.bookings where tenant_id = $1",
        [tenant],
      );
      await pool.query(
        "delete from better_supabase.booking_services where tenant_id = $1",
        [tenant],
      );
      await pool.query(
        "delete from better_supabase.booking_resources where tenant_id = $1",
        [tenant],
      );
    } finally {
      await pool.end();
    }
  });

  const asService = (client: PoolClient): Promise<unknown> =>
    client.query("select set_config('request.jwt.claims', $1, true)", [
      JSON.stringify({ role: "service_role" }),
    ]);

  const place = (
    client: PoolClient,
    startsAt: string,
    party = 1,
  ): Promise<unknown> =>
    client.query(
      "select better_supabase.place_booking($1, $2, $3, $4, true, null, $5)",
      [service, resource, startsAt, { name: "Racer" }, party],
    );

  /** A connection in an open transaction as the service role. */
  const open = async (): Promise<PoolClient> => {
    const client = await pool.connect();

    await client.query("begin");
    await asService(client);

    return client;
  };

  const hintOf = (error: unknown): string | undefined =>
    (error as { hint?: string }).hint;

  it("lets only one of two transactions take the last seat", async () => {
    const first = await open();
    const second = await open();

    try {
      // One seat of two is already taken.
      await place(first, at(10));
      await first.query("commit");
      await first.query("begin");
      await asService(first);

      await place(first, at(10));

      const {
        rows: [backend],
      } = await second.query<{ pid: number }>("select pg_backend_pid() as pid");

      const blocked = place(second, at(10)).then(
        () => undefined,
        (error: unknown) => error,
      );

      // The second transaction waits on the first one's uncommitted seat.
      await expect
        .poll(
          async () => {
            const { rows } = await pool.query<{ waiting: boolean }>(
              "select wait_event_type = 'Lock' as waiting from pg_stat_activity where pid = $1",
              [backend?.pid],
            );

            return rows[0]?.waiting === true;
          },
          { timeout: 5000 },
        )
        .toBe(true);

      await first.query("commit");
      const error = await blocked;

      expect(hintOf(error)).toBe("BOOKING_SLOT_UNAVAILABLE");

      await second.query("rollback");

      const { rows } = await pool.query<{ seats: string }>(
        `select count(*) as seats from better_supabase.booking_seats s
         join better_supabase.bookings b on b.id = s.booking_id
         where b.tenant_id = $1 and lower(b.during) = $2 and s.live`,
        [tenant, at(10)],
      );

      expect(Number(rows[0]?.seats)).toBe(2);
    } finally {
      first.release();
      second.release();
    }
  });

  it("never books both of two racing parties that need the same seats", async () => {
    const results = await Promise.all(
      [1, 2].map(async () => {
        const client = await open();

        try {
          await place(client, at(14), 2);
          await client.query("commit");

          return "booked";
        } catch (error) {
          await client.query("rollback");

          return hintOf(error);
        } finally {
          client.release();
        }
      }),
    );

    expect(
      results.toSorted((a, b) => String(a).localeCompare(String(b))),
    ).toEqual(["booked", "BOOKING_SLOT_UNAVAILABLE"]);
  });
});
