import type { Pool, PoolClient } from "pg";

/**
 * Orders the steps of two sessions with locks instead of timers, so a race
 * between them replays the same way on every run.
 *
 * Postgres gives a statement in a function its own snapshot before it reads a
 * row, and no lock wait inside a plain read happens after that point.
 * `pauseOwner` adds one: it hands a security definer function to a fresh role
 * without `bypassrls` and puts a row level security policy on one table that
 * waits on an advisory lock. While `hold()` keeps the lock, every read the
 * function makes of that table stops after its snapshot is taken, so the test
 * can commit another session's work in between. The pause can only sit on a
 * read that row level security reaches, so tables whose policies would hide
 * every row from the role (a tenant scope, say) go to it for the test
 * (`owned`), since an owner skips them. `drop()` gives everything back to its
 * owner and removes the role.
 */
export interface Pause {
  /** Takes the lock, so the next read of the paused table waits. */
  readonly hold: () => Promise<void>;
  /** Lets the waiting read go on. */
  readonly release: () => Promise<void>;
  /** Restores the owner, drops the policies, the gate and the role. */
  readonly drop: () => Promise<void>;
}

interface PauseOptions {
  /** Schema that receives the gate function. */
  readonly schema: string;
  /** The security definer function to run as the paused role, as a signature. */
  readonly fn: string;
  /** The table whose reads wait while the pause is held. */
  readonly paused: string;
  /** Tables the function also reads or writes, open to the role. */
  readonly readable?: readonly string[];
  /** Tables the role owns for the test, so their policies don't apply to it. */
  readonly owned?: readonly string[];
  /** Further grants the role needs to run the function, as SQL. */
  readonly grants?: readonly string[];
}

const quoteIdent = (name: string): string => `"${name.replaceAll('"', '""')}"`;

export async function pauseOwner(
  pool: Pool,
  options: PauseOptions,
): Promise<Pause> {
  const suffix = crypto.randomUUID().replaceAll("-", "").slice(0, 12);
  const role = quoteIdent(`bsb_pause_${suffix}`);
  const gate = `${options.schema}.bsb_pause_${suffix}`;
  const policy = quoteIdent(`bsb_pause_${suffix}`);
  const key = Number.parseInt(suffix.slice(0, 7), 16);
  const readable = options.readable ?? [];
  const owned = options.owned ?? [];

  const {
    rows: [owner],
  } = await pool.query<{ name: string }>(
    "select pg_get_userbyid(proowner) as name from pg_proc where oid = $1::regprocedure",
    [options.fn],
  );

  if (owner === undefined) {
    throw new Error(`interleave: no function ${options.fn}`);
  }

  const { rows: owners } = await pool.query<{ table: string; name: string }>(
    "select t as table, pg_get_userbyid(c.relowner) as name from unnest($1::text[]) t join pg_class c on c.oid = t::regclass",
    [owned],
  );

  const schemas = new Set(
    [options.fn, options.paused, ...readable].map((name) => name.split(".")[0]),
  );

  const setup = [
    `create role ${role} nologin`,
    `grant ${role} to current_user`,
    ...[...schemas, options.schema].map(
      (schema) => `grant usage on schema ${schema} to ${role}`,
    ),
    `grant select, update on ${options.paused} to ${role}`,
    ...readable.map(
      (table) => `grant select, insert, update on ${table} to ${role}`,
    ),
    ...(options.grants ?? []).map((grant) => `${grant} to ${role}`),
    // A role that owns a function needs create on its schema.
    `grant create on schema ${options.fn.split(".")[0]} to ${role}`,
    `create function ${gate}() returns boolean language plpgsql volatile set search_path = '' as $$
       begin
         -- Wait for the holder, then let go at once: a lock kept to the end
         -- of the transaction would block the next hold() on this session.
         perform pg_advisory_lock_shared(${String(key)});
         perform pg_advisory_unlock_shared(${String(key)});
         return true;
       end
     $$`,
    `grant execute on function ${gate}() to ${role}`,
    `create policy ${policy} on ${options.paused} for all to ${role} using (${gate}()) with check (true)`,
    ...readable.map(
      (table) =>
        `create policy ${policy} on ${table} for all to ${role} using (true) with check (true)`,
    ),
    ...owned.map((table) => `alter table ${table} owner to ${role}`),
    `alter function ${options.fn} owner to ${role}`,
  ];

  const client = await pool.connect();

  try {
    await client.query("begin");

    for (const statement of setup) {
      await client.query(statement);
    }

    await client.query("commit");
  } catch (error) {
    await client.query("rollback");
    throw error;
  } finally {
    client.release();
  }

  let holder: PoolClient | undefined;

  return {
    hold: async () => {
      holder = await pool.connect();
      await holder.query("select pg_advisory_lock($1)", [key]);
    },
    release: async () => {
      if (holder !== undefined) {
        await holder.query("select pg_advisory_unlock($1)", [key]);
        holder.release();
        holder = undefined;
      }
    },
    drop: async () => {
      const teardown = [
        `alter function ${options.fn} owner to ${quoteIdent(owner.name)}`,
        ...owners.map(
          (table) =>
            `alter table ${table.table} owner to ${quoteIdent(table.name)}`,
        ),
        ...[options.paused, ...readable].map(
          (table) => `drop policy if exists ${policy} on ${table}`,
        ),
        `drop function if exists ${gate}()`,
        `drop owned by ${role}`,
        `drop role ${role}`,
      ];

      for (const statement of teardown) {
        await pool.query(statement);
      }
    },
  };
}

/** The backend pid of a session, read before it starts a step that waits. */
export async function backendPid(client: PoolClient): Promise<number> {
  const { rows } = await client.query<{ pid: number }>(
    "select pg_backend_pid() as pid",
  );

  if (rows[0] === undefined) {
    throw new Error("interleave: no backend pid");
  }

  return rows[0].pid;
}

/**
 * Waits until the session `pid` is waiting on a lock, so the step that frees it
 * runs only once that session has reached that point. `step` is the pending
 * query of that session: when it settles first, the interleaving did not happen
 * and the test fails here instead of passing by accident. A transaction left
 * open anywhere on the cluster holds back the xmin horizon and is the usual
 * cause.
 */
export async function waitUntilBlocked(
  pool: Pool,
  pid: number,
  step: Promise<unknown>,
  timeoutMs = 10_000,
): Promise<void> {
  const progress = { settled: false };

  void step.then(
    () => {
      progress.settled = true;
    },
    () => {
      progress.settled = true;
    },
  );

  const deadline = Date.now() + timeoutMs;

  while (Date.now() < deadline) {
    const { rows } = await pool.query<{ waiting: boolean }>(
      "select coalesce(wait_event_type = 'Lock', false) as waiting from pg_stat_activity where pid = $1",
      [pid],
    );

    if (rows[0]?.waiting === true) {
      return;
    }

    if (progress.settled) {
      throw new Error(
        `interleave: session ${String(pid)} finished its step without waiting on a lock; check pg_stat_activity for a transaction left open`,
      );
    }

    await new Promise((resolve) => {
      setTimeout(resolve, 20);
    });
  }

  throw new Error(
    `interleave: session ${String(pid)} never waited on a lock within ${String(timeoutMs)} ms`,
  );
}
