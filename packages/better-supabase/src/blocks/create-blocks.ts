import type {
  BlockEvent,
  BlockEventPattern,
  BlockEventsMatching,
  EventMap,
  EventMapOf,
  Events,
  MergedEventMap,
} from "../core/block-events.ts";
import type { BlockOptions } from "../core/block-helpers.ts";
import type { BlockHooks } from "../core/block-hooks.ts";
import type { BlockNaming } from "../core/block-names.ts";
import type { BlockCallPlan } from "../core/block-plan.ts";
import type {
  BlockTransport,
  DbTransportSource,
  RpcClient,
} from "../core/block-transport.ts";
import type { BlockInstanceSurface } from "../core/db-blocks.ts";
import type { EventCause } from "../core/event-cause.ts";
import type { EventHub } from "../core/events.ts";
import type { CredentialProvider } from "../credentials/provider.ts";
import type { EventSink } from "../events/cloud-event.ts";
import type { StorageApi } from "../storage/storage-api.ts";
import type { GeneratedBlock, GeneratedBlocks } from "./block-config.ts";
import type { AnyBlock, ClientOf } from "./define-block.ts";
import type { EntityFlagCheck } from "./entity-flags.ts";
import type { BlockPorts, PortName } from "./ports.ts";

import { onBlockEvent } from "../core/block-event-listener.ts";
import {
  blockCall,
  isRecord,
  localizedMappers,
} from "../core/block-helpers.ts";
import { withBlockHooks, wrapTransport } from "../core/block-hooks.ts";
import { blockNames } from "../core/block-names.ts";
import { planBlockCall } from "../core/block-plan.ts";
import {
  dbTransport,
  rpcTransport,
  withCause,
} from "../core/block-transport.ts";
import { dbError } from "../core/errors.ts";
import { instanceProperty } from "../core/instance-property.ts";
import { AsyncResult } from "../core/result.ts";
import { forwardBlockEvents } from "../events/cloud-event.ts";
import { generatedOptions } from "./block-config.ts";
import { entityFlagHooks } from "./entity-flags.ts";
import { mergeHooks, meteringHooks } from "./metering.ts";

/** The CloudEvents `source` of block events that `createBlocks` forwards. */
export const BLOCK_EVENT_SOURCE = "/better-supabase/blocks";

/**
 * What every block's creator receives from `createBlocks`, before its ports and
 * `with` settings.
 */
export interface BlockContext extends BlockOptions {
  /** Connectors, ai-keys and the workflow builder store their secrets here. */
  readonly credentials?: CredentialProvider;
  /** `betterSupabase.events`, for the block events of the blocks that emit them. */
  readonly events?: EventHub;
  /**
   * The caller's Storage, so the bucket policies apply: `db.$storage` for a
   * client built from a `Db` that has one. Attachments, ai-files, drive and
   * data-lifecycle read and write files through it.
   */
  readonly storage?: StorageApi;
}

export interface CreateBlocksOptions extends Omit<BlockContext, "schema"> {
  /**
   * `blockConfig` from `blocks.generated.ts`: each block gets its schema (the
   * API schema when the module has one) and the options its SQL half shares,
   * such as `attachments.requireScan`, from the entry under its key, else the
   * entry under its block's name. Blocks without an entry use the module
   * defaults.
   */
  readonly config?: GeneratedBlocks;
  /**
   * The key of the block that provides a port (`notifier`, `files`,
   * `attachments`, `workflows`, `mailer`, `recordAccess`) when more than one
   * block in the set provides it and the consumer's `blocks.<instance>.uses`
   * names none of them.
   */
  readonly ports?: Readonly<Partial<Record<UniquePort, string>>>;
  /**
   * Where block events go, such as `auditLog.sink()`. Needs `events`; the
   * forwarding lasts until `close()`, so build these blocks once rather than
   * per request.
   */
  readonly audit?: EventSink;
  /**
   * Applies the `limits` and `meters` the manifests declare (ADR 0909): a
   * limited method returns `quota_exceeded` when the tenant's quota on its
   * meter is used up, and a metered method records usage after it succeeds.
   * Needs the `usage` block in the set; without it nothing is applied. Default
   * `false`, so installing `usage` never starts counting by itself.
   */
  readonly metering?: boolean;
  /**
   * Whether a feature flag is on. With it, a method of an entity that declares
   * a `flag` and its `methods` returns `not_found` while the flag is off (ADR
   * 0922), so the entity's routes and methods are hidden by declaration.
   * Without it, `flag` gates nothing.
   */
  readonly flags?: EntityFlagCheck;
}

/** The part of a `Db` that `createBlockClient` reads. */
export interface BlockClientSource extends DbTransportSource {
  readonly $context?: {
    readonly tenant?: string | undefined;
    readonly cause?: EventCause | undefined;
  };
  readonly $storage?: StorageApi;
}

/** Options for `createBlockClient` and `BlockSet.client`. */
export interface BlockClientOptions extends Omit<
  CreateBlocksOptions,
  "transport" | "audit" | "config"
> {
  /** Default `dbTransport(db)`. */
  readonly transport?: BlockContext["transport"];
  /** Default `db.$storage`, when the `Db` has Storage. */
  readonly storage?: StorageApi;
  /** `blockConfig` from `blocks.generated.ts`; `BlockSet.client` passes it. */
  readonly config?: GeneratedBlocks;
  /**
   * The instance in `config` to call when the block is installed under another
   * key (`blocks.labels.block: "tags"`). Defaults to the block's name.
   */
  readonly instance?: string;
}

/** Options for `BlockSet.serviceBlocks`. */
export interface ServiceBlocksOptions<
  B extends BlockMap = BlockMap,
> extends Omit<BlockClientOptions, "transport" | "config" | "instance"> {
  /**
   * Options for single blocks, keyed like the set: a tenant for the comments
   * copy, the Stripe and account resolvers for billing, a TTL for flags, or the
   * recorder of the audit log. Each one is what `block.with(options)` takes and
   * applies over the shared options, for this call only.
   */
  readonly blocks?: {
    readonly [K in CreatedKeys<B> & string]?: Parameters<B[K]["with"]>[0];
  };
}

/** Blocks keyed by the name the app gives each one. */
export type BlockMap = Readonly<Record<string, AnyBlock>>;

type CreatedKeys<B extends BlockMap> = {
  readonly [K in keyof B]: B[K]["create"] extends undefined ? never : K;
}[keyof B];

type BuiltBlocks<B extends BlockMap> = {
  readonly [K in CreatedKeys<B>]: ClientOf<B[K]>;
};

type UnionToIntersection<U> = (
  U extends unknown ? (value: U) => void : never
) extends (value: infer I) => void
  ? I
  : never;

/** The events of every block in `B`. */
export type BlocksEventMap<B extends BlockMap> =
  UnionToIntersection<EventMapOf<B[keyof B]["events"]>> extends infer M extends
    EventMap
    ? M
    : never;

type SinkKeys<B extends BlockMap> = {
  readonly [K in keyof B]: "sink" extends keyof B[K]["provides"] ? K : never;
}[keyof B];

/**
 * Outbox sinks of the blocks that provide one (`search`, `metrics`), keyed like
 * the blocks, for `outbox.relayRoute({ consumers: { ...app.sinks } })`.
 */
export type BlockSinks<B extends BlockMap = BlockMap> = {
  readonly [K in SinkKeys<B>]?: EventSink;
};

/** `withBlockHooks` hooks for each block, keyed like the blocks. */
export type BlocksHooks<B extends BlockMap> = {
  readonly [K in CreatedKeys<B>]?: BlockHooks<ClientOf<B[K]>>;
};

export type Blocks<B extends BlockMap> = BuiltBlocks<B> & {
  /** The outbox sinks of the blocks that provide one. */
  readonly sinks: BlockSinks<B>;
  /** Stops forwarding block events to `audit`. */
  close(): void;
};

/** `lead-scoring` as `leadScoring`, as `instanceProperty` does at runtime. */
export type InstanceProperty<S extends string> =
  S extends `${infer H}-${infer T}`
    ? `${H}${Capitalize<InstanceProperty<T>>}`
    : S extends `${infer H}_${infer T}`
      ? `${H}${Capitalize<InstanceProperty<T>>}`
      : S;

/** The clients a `BlockSet` puts on every `Db`, by property. */
export type BlockSetClientMap<B extends BlockMap> = {
  readonly [K in CreatedKeys<B> & string as InstanceProperty<K>]: ClientOf<
    B[K]
  >;
};

/** A set of blocks and the app's own events, from `defineBlocks`. */
export interface BlockSet<B extends BlockMap, M extends EventMap> {
  readonly blocks: B;
  /** The keys of the blocks that have a client. */
  readonly instances: readonly (CreatedKeys<B> & string)[];
  /**
   * Types only, never set: the clients `betterSupabase.blocks(set)` puts on
   * every `Db`.
   */
  readonly $clients?: BlockSetClientMap<B>;
  /** The generated config the blocks are built with. */
  readonly config: GeneratedBlocks;
  /** The API schema the blocks are wrapped in (`sql.api`), if any has one. */
  readonly api: string | undefined;
  /** Every block's events and the app's, typed. */
  readonly events: Events<M>;
  /**
   * Builds the blocks with the generated config: `createBlocks({ ...options,
   * config }, blocks)`.
   */
  create(
    options: Omit<CreateBlocksOptions, "config"> & {
      readonly hooks?: BlocksHooks<B>;
    },
  ): Blocks<B>;
  /**
   * One block's client over a `Db`, built with the generated config: its calls
   * run through `dbTransport(db)` and act in the `Db`'s tenant
   * (`db.$context.tenant`) unless `options.tenant` names one, and it reads
   * files through `db.$storage` when the `Db` has Storage unless
   * `options.storage` names another. The blocks it consumes ports from are
   * built on demand.
   *
   * ```ts
   * const comments = blockSet.client(ctx.db, "comments");
   * await comments.list({ type: "customer", id });
   * ```
   */
  client<const K extends CreatedKeys<B>>(
    db: BlockClientSource,
    key: K,
    options?: BlockClientOptions & {
      readonly hooks?: BlockHooks<ClientOf<B[K]>>;
    },
  ): ClientOf<B[K]>;
  /**
   * The SQL call one block method would make over `db`, without making it:
   * `run` gets the block's client, built like `client(db, key, options)` but
   * over `planBlockCall`'s transport. The arguments come from the block's own
   * code, so an app function that writes more rows can call the block function
   * with them in one transaction.
   *
   * ```ts
   * const plan = await blockSet.plan(ctx.db, "quotes", (quotes) =>
   *   quotes.update({ quoteId, input }),
   * );
   * if (plan.ok) {
   *   await ctx.db.$rpc("update_quote_with_discounts", {
   *     p_quote_id: quoteId,
   *     p_attrs: plan.data.args["attrs"],
   *     p_discounts: discounts,
   *   });
   * }
   * ```
   */
  plan<const K extends CreatedKeys<B>>(
    db: BlockClientSource,
    key: K,
    run: (client: ClientOf<B[K]>) => PromiseLike<unknown>,
    options?: Omit<BlockClientOptions, "transport"> & {
      readonly hooks?: BlockHooks<ClientOf<B[K]>>;
    },
  ): AsyncResult<BlockCallPlan>;
  /**
   * The clients of the blocks for the service role, by property, over one
   * `rpcTransport(admin)`: each client calls the API schema its generated entry
   * names (`entry.api`), so no call site restates it. A client is built when
   * first read. Use it in jobs and webhooks, where no user's `Db` exists; the
   * calls run as the admin client's role, so only functions granted to
   * `service_role` work.
   *
   * ```ts
   * const { sessions } = blockSet.serviceBlocks(server.admin().$client);
   * ```
   */
  serviceBlocks(
    admin: RpcClient,
    options?: ServiceBlocksOptions<B>,
  ): BlockSetClientMap<B>;
  /**
   * Calls `fn` in the API schema the blocks are wrapped in (`sql.api`), as
   * `db`'s caller. The error is a `DbError` in the result.
   */
  call(
    db: BlockClientSource,
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<unknown>;
  /**
   * One instance's methods and input schemas, for `defineApi`; `undefined` when
   * its client can't be built without a database.
   */
  describe(key: string): BlockInstanceSurface | undefined;
  /** `onBlockEvent` typed by these blocks' events and the app's. */
  on<const P extends BlockEventPattern<M>>(
    betterSupabase: { readonly events: EventHub },
    pattern: P,
    handler: (event: BlockEvent<M, BlockEventsMatching<M, P>>) => void,
  ): () => void;
}

/**
 * The blocks an app uses, built with `blockConfig` from `blocks.generated.ts`
 * (`better-supabase gen`), so each block's schema and the options its SQL half
 * shares come from the `blocks` config, and the app's own events
 * (`defineEvents`). The event types are the union of every block's events, so
 * `on` and `events` type each one's data without `declare module` (invariant
 * 2).
 */
/*#__NO_SIDE_EFFECTS__*/
export function defineBlocks<
  const B extends BlockMap,
  const E extends readonly Events[] = [],
>(
  config: GeneratedBlocks,
  blocks: B,
  ...appEvents: E
): BlockSet<B, BlocksEventMap<B> & MergedEventMap<E>> {
  const types = [
    ...new Set([
      ...Object.values(blocks).flatMap((block) => block.events.types),
      ...appEvents.flatMap((each) => each.types),
    ]),
  ];

  // SAFETY: `types` lists every block's events and the app's, which are the
  // keys of the map this set declares.
  const events = { types } as Events<BlocksEventMap<B> & MergedEventMap<E>>;

  const created = (key: string): key is CreatedKeys<B> & string =>
    blocks[key]?.create !== undefined;

  const api = Object.values(config).find(
    (entry) => entry.api !== undefined,
  )?.api;

  const surfaces = new Map<string, BlockInstanceSurface | undefined>();
  const sharedBuilders = new WeakMap<BlockClientSource, BlockBuilder>();

  return {
    blocks,
    instances: Object.keys(blocks).filter(created),
    config,
    events,
    create: (options) => buildBlocks({ ...options, config }, blocks),
    api,
    call: (db, fn, args) =>
      api === undefined
        ? AsyncResult.err(
            dbError(
              "unsupported",
              "No block has an API schema (`sql.api`) to call",
            ),
          )
        : blockCall(causedTransport(db), api)(fn, args, (value) => value),
    serviceBlocks: (admin, options = {}) => {
      const { blocks: overrides = {}, ...shared } = options;

      const builder = blockBuilder(
        {
          tenant: () => undefined,
          ...shared,
          config,
          transport: rpcTransport(admin),
        },
        withOverrides(blocks, overrides),
      );

      const clients: Record<string, unknown> = {};

      for (const key of Object.keys(blocks).filter(created)) {
        let built: { readonly value: unknown } | undefined;

        Object.defineProperty(clients, instanceProperty(key), {
          enumerable: true,
          get: () => {
            built ??= { value: builder.build(key) };

            return built.value;
          },
        });
      }

      // SAFETY: one getter per created block, named as `BlockSetClientMap` is.
      return clients as BlockSetClientMap<B>;
    },
    client: (db, key, options = {}) => {
      // Without options the builder depends on `db` alone, so every call for
      // one `db` shares it and the port graph is wired once.
      const shareable = Object.keys(options).length === 0;
      let builder = shareable ? sharedBuilders.get(db) : undefined;

      if (builder === undefined) {
        builder = blockBuilder(
          clientContext(db, { config, ...options }),
          blocks,
        );

        if (shareable) {
          sharedBuilders.set(db, builder);
        }
      }

      // SAFETY: `build(key)` returns the client of the block under `key`.
      return builder.build(String(key)) as never;
    },
    plan: (db, key, run, options = {}) =>
      planBlockCall(
        (transport) =>
          // SAFETY: `build(key)` returns the client of the block under `key`.
          blockBuilder(
            clientContext(db, { config, ...options, transport }),
            blocks,
          ).build(String(key)) as never,
        run,
      ),
    describe: (key) => {
      if (!surfaces.has(key)) {
        surfaces.set(key, describeInstance(config, blocks, key));
      }

      return surfaces.get(key);
    },
    on: (betterSupabase, pattern, handler) =>
      onBlockEvent(betterSupabase, events, pattern, handler),
  };
}

/**
 * Client functions that are wiring, not calls: route and webhook handlers,
 * outbox sinks, job definitions, signers and sync checks.
 */
const NOT_VERBS =
  /^(?:sink|handler|job|webhook|signer|transmitter|receiver|partnerApi|isApiKey)$|[a-z](?:Route|Response|Sink|Job)$/u;

const NO_TRANSPORT: BlockTransport = {
  call: () =>
    Promise.reject(new TypeError("better-supabase: describe() has no db")),
};

function methodsOf(client: object): string[] {
  return Object.entries(client).flatMap(([name, value]) =>
    typeof value === "function" && !NOT_VERBS.test(name) ? [name] : [],
  );
}

/** Builds a client that can't call anything and reads its methods. */
function describeInstance(
  config: GeneratedBlocks,
  blocks: BlockMap,
  key: string,
): BlockInstanceSurface | undefined {
  const block = blocks[key];

  if (block?.create === undefined) {
    return undefined;
  }

  let client: unknown;

  try {
    client = blockBuilder(
      { config, transport: NO_TRANSPORT, tenant: () => undefined },
      blocks,
    ).build(key);
  } catch {
    return undefined;
  }

  if (!isRecord(client)) {
    return undefined;
  }

  const members: Record<string, readonly string[]> = {};

  for (const [name, value] of Object.entries(client)) {
    if (isRecord(value) && !NOT_VERBS.test(name)) {
      const methods = methodsOf(value);

      if (methods.length > 0) {
        members[name] = methods;
      }
    }
  }

  return {
    block: block.name,
    methods: methodsOf(client),
    members,
    schemas: block.schemas ?? {},
  };
}

/**
 * Builds `blocks` with one set of options and wires them on their ports. Each
 * block gets its schema and shared options from its entry in `config`
 * (`blocks.generated.ts`), keyed by the block's name. Each block that consumes
 * a port (`notifier`, `files`, `attachments`, `workflows`) gets it from the one
 * block in the set that provides it, and `sinks` holds the outbox sinks the
 * blocks provide. `credentials` reaches every block, and block events go to
 * `audit`. Only the blocks you pass are imported, so the rest stay out of the
 * bundle. `hooks` wraps each block's methods with `withBlockHooks`, and the
 * ports are built from the wrapped clients, so a sibling's calls (ai-schedules
 * sending notifications) go through the hooks too.
 */
export function createBlocks<const B extends BlockMap>(
  options: CreateBlocksOptions & { readonly hooks?: NoInfer<BlocksHooks<B>> },
  blocks: B,
): Blocks<B> {
  return buildBlocks(options, blocks);
}

/**
 * One block's client over a `Db`: its calls run through `dbTransport(db)` and
 * act in the `Db`'s tenant (`db.$context.tenant`) unless `options.tenant` names
 * one, and it uses `db.$storage` when the `Db` has Storage unless
 * `options.storage` names another. Pass `config: blockConfig` so it calls the
 * schema and function names `gen` wrote; `BlockSet.client(db, key)` does that
 * for you.
 *
 * ```ts
 * const comments = createBlockClient(ctx.db, commentsBlock, {
 *   config: blockConfig,
 * });
 * ```
 */
export function createBlockClient<const B extends AnyBlock>(
  db: BlockClientSource,
  block: B,
  options: BlockClientOptions & {
    readonly hooks?: NoInfer<BlockHooks<ClientOf<B>>>;
  } = {},
): ClientOf<B> {
  const { hooks, instance, ...rest } = options;
  const key = instance ?? block.name;

  // SAFETY: `build` returns the client of the one block passed under `key`.
  return blockBuilder(
    {
      ...clientContext(db, rest),
      ...(hooks === undefined ? {} : { hooks: { [key]: hooks } }),
    },
    { [key]: block },
  ).build(key) as ClientOf<B>;
}

function clientContext(
  db: BlockClientSource,
  options: BlockClientOptions & { readonly hooks?: object },
): CreateBlocksOptions & { readonly hooks?: object } {
  const { hooks, instance: _instance, ...rest } = options;
  const storage = rest.storage ?? storageOf(db);

  return {
    tenant: () => db.$context?.tenant,
    ...rest,
    transport: rest.transport ?? causedTransport(db),
    ...(storage === undefined ? {} : { storage }),
    ...(hooks === undefined ? {} : { hooks }),
  };
}

/** `dbTransport(db)`, naming the event the `Db`'s work was caused by. */
function causedTransport(db: BlockClientSource): BlockTransport {
  return withCause(dbTransport(db), db.$context?.cause);
}

/** `db.$storage`, or `undefined` when the `Db` was connected without Storage. */
function storageOf(db: BlockClientSource): StorageApi | undefined {
  try {
    return db.$storage;
  } catch {
    return undefined;
  }
}

/** A port a consumer takes from one provider. */
export type UniquePort = Exclude<PortName, "sink" | "meter">;

const UNIQUE_PORTS: readonly UniquePort[] = [
  "notifier",
  "files",
  "attachments",
  "workflows",
  "mailer",
  "recordAccess",
];

/** `blocks` with each block that `overrides` names built with those options. */
function withOverrides(
  blocks: BlockMap,
  overrides: Readonly<Record<string, object | undefined>>,
): BlockMap {
  // The same map keeps its wiring check.
  if (!Object.values(overrides).some(Boolean)) {
    return blocks;
  }

  return Object.fromEntries(
    Object.entries(blocks).map(([key, block]) => {
      const own = overrides[key];

      // SAFETY: `ServiceBlocksOptions.blocks` types each entry as the
      // options of the block under that key, which `with` takes.
      return [key, own === undefined ? block : block.with(own as never)];
    }),
  );
}

/** `key`'s entry in `hooks`, which `BlocksHooks` keys like the blocks. */
function hooksOf(
  hooks: object | undefined,
  key: string,
): BlockHooks<object> | undefined {
  if (hooks === undefined) {
    return undefined;
  }

  const entry: unknown = Object.entries(hooks).find(
    ([name]) => name === key,
  )?.[1];

  return isRecord(entry) ? entry : undefined;
}

interface BlockBuilder {
  readonly build: (key: string) => unknown;
  readonly portOf: <P extends PortName>(
    key: string,
    port: P,
  ) => BlockPorts[P] | undefined;
}

/** The config (or the set itself without one) each block set was wired with. */
const checked = new WeakMap<BlockMap, object>();

/** Builds the blocks of `blocks` on demand, each one once, wired on ports. */
function blockBuilder(
  options: CreateBlocksOptions & { readonly hooks?: object },
  blocks: BlockMap,
): BlockBuilder {
  const {
    audit: _audit,
    flags,
    metering,
    hooks,
    config,
    ports: bound,
    ...shared
  } = options;

  const mappers = localizedMappers(shared);

  const blockOf = (key: string): AnyBlock => {
    const block = blocks[key];

    if (block === undefined) {
      throw new TypeError(`No block named "${key}"`);
    }

    return block;
  };

  /** `key`'s generated entry: under its key, else under its block's name. */
  const entryOf = (key: string): GeneratedBlock | undefined => {
    const block = blockOf(key);
    const own = config?.[key];

    if (own === undefined) {
      return config?.[block.name];
    }

    if ((own.block ?? key) !== block.name) {
      throw new TypeError(
        `createBlocks: blocks.${key} installs the "${own.block ?? key}" block, not "${block.name}"`,
      );
    }

    return own;
  };

  for (const port of UNIQUE_PORTS) {
    const key = bound?.[port];

    if (key !== undefined && blocks[key]?.provides[port] === undefined) {
      throw new TypeError(
        `createBlocks: ports.${port} names "${key}", which provides no ${port} port`,
      );
    }
  }

  /**
   * The key of the block `key` takes `port` from: the only other block that
   * provides it, else the one its `uses` names, else `ports[port]`.
   */
  const providerOf = (key: string, port: UniquePort): string | undefined => {
    const keys = Object.keys(blocks).filter(
      (each) => each !== key && blocks[each]?.provides[port] !== undefined,
    );

    if (keys.length <= 1) {
      return keys[0];
    }

    const uses = Object.values(entryOf(key)?.uses ?? {});
    const used = keys.filter((each) => uses.includes(each));

    if (used.length === 1) {
      return used[0];
    }

    const named = bound?.[port];

    if (named !== undefined && keys.includes(named)) {
      return named;
    }

    throw new TypeError(
      `createBlocks: ${keys.map((each) => `"${each}"`).join(" and ")} all provide the ${port} port "${key}" consumes; set blocks.${key}.uses or pass ports.${port}`,
    );
  };

  // The wiring of a block set is checked once; later builders skip the loops.
  if (bound || checked.get(blocks) !== (config ?? blocks)) {
    for (const [key, block] of Object.entries(blocks)) {
      for (const port of UNIQUE_PORTS) {
        const need = block.consumes[port];

        if (need === undefined) {
          continue;
        }

        if (providerOf(key, port) === undefined && need === "required") {
          throw new TypeError(
            `createBlocks: "${key}" needs a block that provides the ${port} port`,
          );
        }
      }
    }

    if (!bound) {
      checked.set(blocks, config ?? blocks);
    }
  }

  const built = new Map<string, unknown>();
  const building = new Set<string>();

  /**
   * The key each part of the composite `key` is installed under: the block of
   * that name, unless an instance of it has another key and is the only one.
   */
  const partsOf = (key: string): Record<string, unknown> => {
    const parts: Record<string, unknown> = {};

    for (const part of Object.keys(blockOf(key).composes ?? {})) {
      const keys = Object.keys(blocks).filter(
        (each) => blocks[each]?.name === part,
      );

      const partKey = keys.includes(part) ? part : keys[0];

      if (partKey === undefined || (keys.length > 1 && !keys.includes(part))) {
        throw new TypeError(
          `createBlocks: "${key}" is built from "${part}", which ${keys.length === 0 ? "is not in the block set" : "is installed under several keys and none is named after it"}`,
        );
      }

      parts[part] = build(partKey);
    }

    return parts;
  };

  /**
   * The options `key`'s creator gets: shared, then its generated config, then
   * ports, then `with` settings.
   */
  const optionsOf = (key: string): Record<string, unknown> => {
    const ports: Record<string, unknown> = {};

    for (const port of UNIQUE_PORTS) {
      if (blockOf(key).consumes[port] === undefined) {
        continue;
      }

      const provider = providerOf(key, port);

      if (provider === undefined) {
        continue;
      }

      const value = portOf(provider, port);

      if (value !== undefined) {
        ports[port] = value;
      }
    }

    const block = blockOf(key);
    const entry = entryOf(key);

    return {
      ...shared,
      ...(mappers === undefined ? {} : { mappers }),
      ...(entry === undefined ? {} : generatedOptions(entry)),
      ...(entry?.names === undefined ? {} : renamedTransports(entry.names)),
      ...ports,
      ...block.settings,
      ...(Object.keys(block.composes ?? {}).length === 0
        ? {}
        : { parts: partsOf(key) }),
    };
  };

  /**
   * `shared`'s transports, calling the block functions by the names the SQL
   * gave them.
   */
  function renamedTransports(naming: BlockNaming): Partial<BlockContext> {
    const middleware = blockNames(naming);

    return {
      transport: wrapTransport(shared.transport, middleware),
      ...(shared.service === undefined
        ? {}
        : { service: wrapTransport(shared.service, middleware) }),
    };
  }

  function portOf<P extends PortName>(
    key: string,
    port: P,
  ): BlockPorts[P] | undefined {
    const provide = blockOf(key).provides[port];

    if (provide === undefined) {
      return undefined;
    }

    // SAFETY: `provide` takes the client and options of the block it belongs
    // to, which are the ones `build` made and passed for `key`.
    const call = provide as (
      client: unknown,
      options: unknown,
    ) => BlockPorts[P] | undefined;

    return call(build(key), optionsOf(key));
  }

  /**
   * `userHooks` after the manifest's declared flags, limits and meters, which
   * run first so a user's `before` never skips a plan limit or a flag.
   */
  function declaredHooksOf(
    key: string,
    userHooks: object | undefined,
  ): object | undefined {
    const block = blockOf(key);
    const declared: Record<string, Parameters<typeof mergeHooks>[0]> = {};

    const flagged =
      flags === undefined ? {} : entityFlagHooks(block.entities ?? {}, flags);

    for (const [method, hook] of Object.entries(flagged)) {
      declared[method] = hook;
    }

    const usage = meterOf(key, block);

    if (usage !== undefined) {
      const metered = meteringHooks(
        key,
        { limits: block.limits ?? {}, meters: block.meters ?? {} },
        usage,
      );

      for (const [method, hook] of Object.entries(metered)) {
        declared[method] = mergeHooks(declared[method], hook);
      }
    }

    if (Object.keys(declared).length === 0) {
      return userHooks;
    }

    const user: Readonly<Record<string, unknown>> = isRecord(userHooks)
      ? userHooks
      : {};

    const merged: Record<string, unknown> = { ...user };

    for (const [method, hook] of Object.entries(declared)) {
      // SAFETY: a user's entry for a method is that method's hooks.
      merged[method] = mergeHooks(
        hook,
        user[method] as Parameters<typeof mergeHooks>[1],
      );
    }

    return merged;
  }

  /** The `meter` port a block's declared limits and meters apply through. */
  function meterOf(key: string, block: AnyBlock) {
    if (
      metering !== true ||
      (Object.keys(block.limits ?? {}).length === 0 &&
        Object.keys(block.meters ?? {}).length === 0)
    ) {
      return;
    }

    const provider = Object.keys(blocks).find(
      (each) => each !== key && blocks[each]?.provides.meter !== undefined,
    );

    return provider === undefined ? undefined : portOf(provider, "meter");
  }

  function build(key: string): unknown {
    if (built.has(key)) {
      return built.get(key);
    }

    const block = blockOf(key);

    if (block.create === undefined) {
      throw new TypeError(
        `The "${block.name}" block has only SQL; it has no client to build`,
      );
    }

    if (building.has(key)) {
      throw new TypeError(`The "${key}" block depends on itself`);
    }

    building.add(key);

    try {
      // SAFETY: the creator takes the block's options, which are the shared
      // block options, the ports it consumes and its own `with` settings.
      const create = block.create as (options: unknown) => unknown;
      const created = create(optionsOf(key));
      const blockHooks = declaredHooksOf(key, hooksOf(hooks, key));

      const client =
        blockHooks !== undefined && isRecord(created)
          ? withBlockHooks(created, blockHooks, {
              block: key,
              ...(shared.events === undefined
                ? {}
                : { logger: shared.events.logger }),
            })
          : created;

      built.set(key, client);

      return client;
    } finally {
      building.delete(key);
    }
  }

  return { build, portOf };
}

function buildBlocks<B extends BlockMap>(
  options: CreateBlocksOptions & { readonly hooks?: BlocksHooks<B> },
  blocks: B,
): Blocks<B> {
  const { audit, events } = options;

  if (audit !== undefined && events === undefined) {
    throw new TypeError("createBlocks: `audit` needs `events` to forward");
  }

  const { build, portOf } = blockBuilder(options, blocks);
  const result: Record<string, unknown> = {};
  const sinks: Record<string, EventSink> = {};

  for (const [key, block] of Object.entries(blocks)) {
    if (block.create === undefined) {
      continue;
    }

    result[key] = build(key);
    const sink = portOf(key, "sink");

    if (sink !== undefined) {
      sinks[key] = sink;
    }
  }

  result["sinks"] = sinks;

  const stop =
    audit === undefined || events === undefined
      ? undefined
      : forwardBlockEvents({ events }, audit, { source: BLOCK_EVENT_SOURCE });

  result["close"] = () => stop?.();

  // SAFETY: `result` holds each created block's client under its key, plus
  // `sinks` and `close`, which is what `Blocks<B>` describes.
  return result as Blocks<B>;
}
