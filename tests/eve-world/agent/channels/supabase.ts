import type { SqlClient } from "better-supabase/postgres";

import { createOutbox, sqlTransport } from "better-supabase/blocks/outbox";
import { supabaseSubscriptions } from "better-supabase/eve";
import { defineChannel } from "eve/channels";
import { Pool } from "pg";

import { dbUrl } from "../../src/server.ts";

const pool = new Pool({ connectionString: dbUrl(), max: 1 });

const sql: SqlClient = {
  async queryRaw<T>(text: string, params?: unknown[]): Promise<T[]> {
    const result = await pool.query(text, params);

    // SAFETY: queryRaw's caller declares the row shape. pg returns plain objects.
    return result.rows as T[];
  },
};

export const dealSubscriptions = supabaseSubscriptions({
  outbox: createOutbox({
    transport: sqlTransport(sql),
    source: "https://eve-world.local",
  }),
  events: [{ type: "deal.updated", description: "A deal changed" }],
});

export default defineChannel({
  experimental: { subscriptions: dealSubscriptions.definition },
  routes: [dealSubscriptions.relayRoute],
});
