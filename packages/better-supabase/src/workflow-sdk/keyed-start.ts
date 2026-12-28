import type { World } from "@workflow/world";
import type { Run } from "workflow/api";

import { getRun } from "workflow/api";
import { getWorld } from "workflow/runtime";

import type { Workflows } from "../blocks/workflows/workflows.ts";
import type { RequestContext } from "../core/plugin.ts";

import { sleep } from "../blocks/shared.ts";
import { PENDING_RUN_PREFIX } from "../blocks/workflows/pending.ts";
import { WORKFLOW_ATTRIBUTES } from "./attributes.ts";
import { WORKFLOW_SDK_ENGINE } from "./engine.ts";
import { runKeysOf } from "./run-keys.ts";

/**
 * The run registry methods `startOnce` uses; `createWorkflows(...).runs` has
 * them.
 */
export type StartOnceRegistry = Pick<
  Workflows["runs"],
  "claimForDispatch" | "get" | "record" | "setEngine"
> &
  Partial<Pick<Workflows["runs"], "renewDispatch">>;

/**
 * The run a start with idempotency `key` created for `tenant`, while it is in
 * the World. Only a run of that tenant counts, so two tenants can use one key;
 * `undefined` looks at the runs of every tenant, which only a start without a
 * tenant may do.
 */
export async function runForKey(
  key: string,
  world: World | undefined,
  tenant: string | undefined,
): Promise<string | undefined> {
  const target = world ?? (await getWorld());

  if (target.analytics === undefined) {
    return undefined;
  }

  const page = await target.analytics.runs.list({
    attributes: {
      [WORKFLOW_ATTRIBUTES.key]: key,
      ...(tenant === undefined ? {} : { [WORKFLOW_ATTRIBUTES.tenant]: tenant }),
    },
    pagination: { limit: 1 },
  });

  return page.data[0]?.runId;
}

export interface RegisteredStart<TResult> {
  readonly registry: StartOnceRegistry;
  readonly lease: number;
  readonly world: World | undefined;
  readonly key: string;
  readonly definition: string;
  readonly context: RequestContext;
  readonly attributes: Readonly<Record<string, string>>;
  readonly launch: () => Promise<Run<TResult>>;
}

/**
 * Starts the run for `key` once through the run registry: a queued row holds
 * the key, the caller that leases it starts the run and records its id, and a
 * concurrent caller waits for that id. The leaseholder renews the lease while
 * the engine start runs, so a slow start keeps the key. A lease that ran out
 * because its starter died can be claimed again; the new holder first looks the
 * key up in the World, so a run the dead starter created is not started a
 * second time.
 */
export async function startRegistered<TResult>(
  input: RegisteredStart<TResult>,
): Promise<Run<TResult>> {
  const { registry, key, lease } = input;
  let pending = "";

  const reserve = (): Promise<string> => {
    pending = `${PENDING_RUN_PREFIX}${crypto.randomUUID()}`;

    return registry
      .record({
        engine: WORKFLOW_SDK_ENGINE,
        externalId: pending,
        definition: input.definition,
        status: "queued",
        ...(input.context.tenant === undefined
          ? {}
          : { tenant: input.context.tenant }),
        ...(input.context.actor?.kind === "user"
          ? { actor: input.context.actor.id }
          : {}),
        attributes: input.attributes,
        idempotencyKey: key,
      })
      .orThrow();
  };

  let id = await reserve();

  for (let attempt = 0; attempt < KEY_WAIT_ATTEMPTS; attempt += 1) {
    const claimed = await registry
      .claimForDispatch({ run: id, lease })
      .orThrow();

    if (claimed !== undefined) {
      // A row another start reserved may already have its engine run, created
      // by a starter that died before it recorded the run id.
      const earlier =
        claimed.externalId === pending
          ? undefined
          : await runForKey(key, input.world, input.context.tenant);

      let run: Run<TResult>;
      const stop = renewWhileStarting(registry, id, lease);

      try {
        run =
          earlier === undefined
            ? await input.launch()
            : getRun<TResult>(earlier);
      } catch (cause) {
        stop();
        // Recording the row's own pending id ends the lease and keeps the row
        // queued, so the next caller starts the run without waiting it out.
        await registry
          .setEngine({
            run: id,
            engine: claimed.engine,
            externalId: claimed.externalId,
          })
          .orThrow()
          .catch(() => undefined);
        throw cause;
      }

      stop();
      await registry
        .setEngine({
          run: id,
          engine: WORKFLOW_SDK_ENGINE,
          externalId: run.runId,
        })
        .orThrow();

      return run;
    }

    const current = await registry.get(id).orThrow();

    if (current === undefined) {
      // The engine's own report took the row over; recording again resolves
      // the row that now holds the key.
      id = await reserve();
      continue;
    }

    if (!current.externalId.startsWith(PENDING_RUN_PREFIX)) {
      return getRun<TResult>(current.externalId);
    }

    await sleep(KEY_WAIT_MS);
  }

  throw new Error(
    `better-supabase: another start with idempotency key ${JSON.stringify(key)} has not finished`,
  );
}

/**
 * Renews the dispatch lease of `run` every third of `lease` seconds until the
 * returned function is called. A registry without `renewDispatch` keeps the
 * lease it claimed.
 */
function renewWhileStarting(
  registry: StartOnceRegistry,
  run: string,
  lease: number,
): () => void {
  if (registry.renewDispatch === undefined) {
    return () => undefined;
  }

  const timer = setInterval(
    () => {
      registry
        .renewDispatch?.({ run, lease })
        .orThrow()
        .catch(() => undefined);
    },
    Math.max(Math.floor((lease * 1000) / 3), 100),
  );

  return () => {
    clearInterval(timer);
  };
}

const KEY_WAIT_ATTEMPTS = 20;
const KEY_WAIT_MS = 250;

/**
 * Starts the run for `key` once. A World with run keys claims the key for
 * `tenant` first, so a concurrent start of that tenant with the same key waits
 * for the first one's run instead of starting another; other Worlds look the
 * key up in `analytics`. Another tenant's run with the key never counts.
 */
export async function startKeyed<TResult>(
  key: string,
  world: World | undefined,
  tenant: string | undefined,
  launch: () => Promise<Run<TResult>>,
): Promise<Run<TResult>> {
  const target = world ?? (await getWorld());
  const keys = runKeysOf(target);

  if (keys === undefined) {
    const existing = await runForKey(key, target, tenant);

    return existing === undefined ? launch() : getRun<TResult>(existing);
  }

  for (let attempt = 0; attempt < KEY_WAIT_ATTEMPTS; attempt += 1) {
    const claim = await keys.claim(key, tenant);

    if (claim.runId !== undefined) {
      return getRun<TResult>(claim.runId);
    }

    if (claim.claimed) {
      // A run started before the key table existed carries the key only as
      // its `bsb.key` attribute.
      const existing = await runForKey(key, target, tenant);
      let run: Run<TResult>;

      try {
        run =
          existing === undefined ? await launch() : getRun<TResult>(existing);
      } catch (cause) {
        await keys.release(key, tenant).catch(() => undefined);
        throw cause;
      }

      await keys.set(key, run.runId, tenant);

      return run;
    }

    await sleep(KEY_WAIT_MS);
  }

  const existing = await runForKey(key, target, tenant);

  if (existing === undefined) {
    throw new Error(
      `better-supabase: another start with idempotency key ${JSON.stringify(key)} has not finished`,
    );
  }

  return getRun<TResult>(existing);
}
