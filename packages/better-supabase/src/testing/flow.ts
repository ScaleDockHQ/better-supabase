import type {
  RuleActionOutcome,
  RuleSinkEvent,
} from "../blocks/automations/index.ts";
import type {
  DocumentLinks,
  DocumentRef,
  DocumentTrace,
  TraceDirection,
} from "../blocks/document-links/index.ts";
import type { Outbox, OutboxEvent } from "../blocks/outbox/index.ts";
import type { Action, ActionClients } from "../core/automation.ts";
import type { BlockTransport } from "../core/block-transport.ts";
import type { EventCause } from "../core/event-cause.ts";
import type { SqlClient } from "../postgres/executor.ts";
import type { BetterPostgres, SqlClaims } from "../postgres/pool.ts";

import {
  automationSink,
  createActionRegistry,
  createAutomationsAdmin,
  createRuleDispatcher,
} from "../blocks/automations/index.ts";
import { sqlTransport, withCause } from "../core/block-transport.ts";
import { CAUSE_SETTINGS } from "../core/event-cause-sql.ts";

/** How one actor of a flow reaches the database. */
export interface FlowConnection {
  /** The flow's organization. */
  readonly tenant: string;
  /** Pass it to `createBlocks`; it carries the cause of an action's work. */
  readonly transport: BlockTransport;
  /** The same connection for plain SQL. */
  readonly sql: SqlClient;
}

/** The block clients a flow needs itself; the rest is up to the test. */
export interface FlowBlocks {
  readonly outbox: Pick<Outbox, "history" | "register">;
  /** For `trace` and `expectTrace`. */
  readonly documentLinks?: Pick<DocumentLinks, "trace">;
}

export interface FlowOptions<C extends FlowBlocks, U extends string> {
  /** `createPostgres({ connectionString })` as a role that can assume others. */
  readonly postgres: BetterPostgres;
  /** Default: a new id, for `seed` to create. */
  readonly tenant?: string;
  /** The claims of each named user, such as `{ seller: { sub: aliceId } }`. */
  readonly users: Readonly<Record<U, SqlClaims>>;
  /** The block clients of one actor over its connection. */
  readonly blocks: (connection: FlowConnection) => C;
  /**
   * Creates the organization, its members and what else the flow starts from,
   * as the connection's own role, so row level security doesn't apply.
   */
  readonly seed?: (connection: FlowConnection) => PromiseLike<void>;
  /**
   * The actions the organization's automations can run, such as
   * `blockActions(blocks, { clients })`. Their clients run as the service role
   * and name the event that started them.
   */
  readonly actions?: (clients: ActionClients<C>) => readonly Action[];
  /** The automations block's schema. Default `better_supabase`. */
  readonly schema?: string;
}

/** What one `drain` did. */
export interface FlowDrain {
  /** The events it handed to the automations, in order. */
  readonly events: readonly OutboxEvent[];
  readonly outcomes: readonly RuleActionOutcome[];
}

export interface Flow<C extends FlowBlocks, U extends string> {
  readonly tenant: string;
  /** The block clients of a named user, under their row level security. */
  as(user: U): C;
  /** The block clients of the service role. */
  readonly service: C;
  /** Plain SQL as a named user, or as the connection's own role. */
  sql(user?: U): SqlClient;
  /**
   * Runs the organization's automations on the events written since the last
   * drain, and on the events those write, until none are left. Throws when an
   * action fails, and after 25 rounds, which is an automation that triggers
   * itself.
   */
  drain(): Promise<FlowDrain>;
  /** Every event of the organization since the flow started. */
  events(): Promise<readonly OutboxEvent[]>;
  /** The document's trace as the service role sees it. */
  trace(
    document: DocumentRef,
    direction?: TraceDirection,
  ): Promise<DocumentTrace>;
  /**
   * Fails unless the trace of `document` has exactly these types, nearest
   * first: `["order", "quote", "deal"]` for an invoice.
   */
  expectTrace(
    document: DocumentRef,
    types: readonly string[],
    direction?: TraceDirection,
  ): Promise<void>;
  /**
   * Fails unless events of these types were written in this order. Other events
   * may come in between.
   */
  expectEvents(types: readonly string[]): Promise<void>;
}

const MAX_ROUNDS = 25;
const PAGE = 500;

/** Ends the transaction; `testFlow` keeps it from the caller. */
class Rollback extends Error {}

interface Identity {
  readonly claims: string;
  readonly role: string;
}

const OWNER: Identity = { claims: "", role: "none" };

const SERVICE: Identity = {
  claims: JSON.stringify({ role: "service_role" }),
  role: "service_role",
};

function identityOf(claims: SqlClaims): Identity {
  const role = claims.role ?? "authenticated";

  return { claims: JSON.stringify({ ...claims, role }), role };
}

/**
 * Several actors over one transaction. Each statement first takes its actor's
 * role and claims and runs in a savepoint, so a refused call is an error for
 * the test to check instead of the end of the transaction. Statements queue,
 * because they share the connection.
 */
function actors(client: SqlClient): (identity: Identity) => SqlClient {
  let last: Promise<unknown> = Promise.resolve();

  const run = async <T>(
    identity: Identity,
    text: string,
    params?: unknown[],
  ): Promise<T[]> => {
    await client.queryRaw(
      `select set_config('request.jwt.claims', $1, true), set_config('role', $2, true), set_config('${CAUSE_SETTINGS.causation}', '', true), set_config('${CAUSE_SETTINGS.correlation}', '', true)`,
      [identity.claims, identity.role],
    );
    await client.queryRaw("savepoint bsb_flow");

    try {
      const rows = await client.queryRaw<T>(text, params);
      await client.queryRaw("release savepoint bsb_flow");

      return rows;
    } catch (error) {
      await client.queryRaw("rollback to savepoint bsb_flow");
      throw error;
    }
  };

  return (identity) => ({
    queryRaw: <T>(text: string, params?: unknown[]): Promise<T[]> => {
      const next = last.then(() => run<T>(identity, text, params));
      last = next.catch(() => undefined);

      return next;
    },
  });
}

const listed = (types: readonly string[]): string =>
  types.length === 0 ? "nothing" : types.join(", ");

/**
 * Runs a business flow through the real blocks in one transaction that always
 * rolls back: named users act under their own row level security, `drain` runs
 * the organization's automations on the events they caused, and `expectTrace`
 * and `expectEvents` check the documents and events that came out.
 *
 * Because it is one transaction, `now()` stands still during a flow. Deferred
 * constraints are checked at the end.
 *
 * ```ts
 * await testFlow(
 *   {
 *     postgres,
 *     users: { seller: { sub: aliceId } },
 *     seed: ({ sql, tenant }) => seedOrganization(sql, tenant),
 *     blocks: ({ transport, tenant }) =>
 *       createBlocks({ transport, tenant: () => tenant }, blocks),
 *     actions: (clients) => blockActions(blocks, { clients }),
 *   },
 *   async (t) => {
 *     const quote = await t.as("seller").quotes.create({ ... }).orThrow();
 *     await t.drain();
 *     await t.expectEvents(["quote.created", "order.created"]);
 *   },
 * );
 * ```
 */
export async function testFlow<C extends FlowBlocks, U extends string>(
  options: FlowOptions<C, U>,
  fn: (flow: Flow<C, U>) => Promise<void>,
): Promise<void> {
  try {
    await options.postgres.transaction(async (client) => {
      await fn(await openFlow(client, options));
      // What a commit would check.
      await client.queryRaw("select set_config('role', 'none', true)");
      await client.queryRaw("set constraints all immediate");

      throw new Rollback("rollback");
    });
  } catch (error) {
    if (!(error instanceof Rollback)) {
      throw error;
    }
  }
}

async function openFlow<C extends FlowBlocks, U extends string>(
  client: SqlClient,
  options: FlowOptions<C, U>,
): Promise<Flow<C, U>> {
  const tenant = options.tenant ?? crypto.randomUUID();
  const act = actors(client);
  const clients = new Map<string, C>();

  const connect = (identity: Identity, cause?: EventCause): FlowConnection => {
    const sql = act(identity);

    return { tenant, sql, transport: withCause(sqlTransport(sql), cause) };
  };

  const identity = (user: U): Identity => identityOf(options.users[user]);
  const service = options.blocks(connect(SERVICE));

  const admin = createAutomationsAdmin({
    transport: connect(SERVICE).transport,
    ...(options.schema === undefined ? {} : { schema: options.schema }),
  });

  await options.seed?.(connect(OWNER));

  // The consumer rolls back with the rest; it gives the position to start at.
  const start = await service.outbox
    .register({ consumer: `bsb_flow_${crypto.randomUUID()}` })
    .orThrow();

  const since = async (position: number): Promise<readonly OutboxEvent[]> => {
    const found: OutboxEvent[] = [];
    let cursor = position;

    for (;;) {
      const page = await service.outbox
        .history({ cursor, limit: PAGE })
        .orThrow();

      found.push(...page.filter((event) => event.tenant === tenant));

      if (page.length < PAGE) {
        return found;
      }

      cursor = page.at(-1)?.position ?? cursor;
    }
  };

  let drained = start;

  const actions = options.actions?.((organization, cause) =>
    options.blocks({ ...connect(SERVICE, cause), tenant: organization }),
  );

  const trace = async (
    document: DocumentRef,
    direction: TraceDirection = "sources",
  ): Promise<DocumentTrace> => {
    if (service.documentLinks === undefined) {
      throw new TypeError(
        "testFlow: pass a documentLinks client in `blocks` to trace a document",
      );
    }

    return service.documentLinks.trace({ document, direction }).orThrow();
  };

  return {
    tenant,
    as: (user) => {
      const known = clients.get(user);

      if (known !== undefined) {
        return known;
      }

      const made = options.blocks(connect(identity(user)));
      clients.set(user, made);

      return made;
    },
    service,
    sql: (user) => act(user === undefined ? OWNER : identity(user)),
    drain: async () => {
      const events: OutboxEvent[] = [];
      const outcomes: RuleActionOutcome[] = [];

      const sink = automationSink({
        rules: admin,
        dispatcher: createRuleDispatcher({
          actions: createActionRegistry(actions ?? []),
        }),
        onOutcomes: (_: RuleSinkEvent, made) => {
          outcomes.push(...made);
        },
      });

      for (let round = 0; round < MAX_ROUNDS; round += 1) {
        const next = await since(drained);
        const last = next.at(-1);

        if (last === undefined) {
          return { events, outcomes };
        }

        await sink(next);
        events.push(...next);
        drained = last.position;

        const failed = outcomes.find((outcome) => !outcome.ok);

        if (failed?.ok === false) {
          throw new Error(
            `testFlow: the ${failed.kind} action failed: ${failed.error.message}`,
            { cause: failed.error },
          );
        }
      }

      throw new Error(
        `testFlow: still writing events after ${String(MAX_ROUNDS)} rounds; the last were ${listed(events.slice(-5).map((event) => event.type))}`,
      );
    },
    events: () => since(start),
    trace,
    expectTrace: async (document, types, direction) => {
      const { documents } = await trace(document, direction);
      const found = documents.map((each) => each.type);

      if (
        found.length !== types.length ||
        found.some((type, index) => type !== types[index])
      ) {
        throw new Error(
          `testFlow: the trace of ${document.type} ${document.id} is ${listed(found)}; expected ${listed(types)}`,
        );
      }
    },
    expectEvents: async (types) => {
      const found = (await since(start)).map((event) => event.type);
      let at = 0;

      for (const type of types) {
        const next = found.indexOf(type, at);

        if (next === -1) {
          throw new Error(
            `testFlow: no ${type}${at === 0 ? "" : ` after ${found[at - 1] ?? ""}`}; the events were ${listed(found)}`,
          );
        }

        at = next + 1;
      }
    },
  };
}
