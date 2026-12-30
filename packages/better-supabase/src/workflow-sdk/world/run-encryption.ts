import type { World } from "@workflow/world";
import type { Pool } from "pg";

import type { Logger } from "../../core/logger.ts";
import type { SupabaseWorldOptions } from "./types.ts";

import { memoized } from "../../core/optional-peer.ts";
import { WORKFLOW_VAULT_SECRETS } from "../../sql/modules/workflow-sdk.ts";
import {
  deriveRunKey,
  parseKeyRing,
  parseMasterKey,
  ringKeyFor,
} from "./crypto.ts";
import { env } from "./env.ts";
import { KEY_ID_ATTRIBUTE } from "./types.ts";

export interface RunEncryptionOptions {
  readonly pool: Pool;
  readonly logger: Logger;
  /** The Vault secret with a name, `undefined` when no row has it. */
  readonly vault: (name: string) => Promise<string | undefined>;
  readonly encryptionKey: SupabaseWorldOptions["encryptionKey"];
  readonly encryptionKeys: SupabaseWorldOptions["encryptionKeys"];
}

export interface RunEncryption {
  readonly warnWithoutKey: () => Promise<void>;
  readonly getEncryptionKeyForRun: (
    run: string | { readonly runId: string },
  ) => Promise<Uint8Array | undefined>;
  /**
   * `events.create` that also stamps a new run with the id of the ring key it
   * uses.
   */
  readonly stampOnCreate: (
    events: World["events"],
  ) => World["events"]["create"];
}

/** The World's per-run encryption keys, from its options or Vault. */
export function createRunEncryption(
  options: RunEncryptionOptions,
): RunEncryption {
  const { pool, logger, vault } = options;

  const keyRing = memoized(async () => {
    const ring =
      options.encryptionKeys ??
      (options.encryptionKey === undefined
        ? await vault(WORKFLOW_VAULT_SECRETS.encryptionKeys)
        : undefined);

    if (ring !== undefined) {
      return parseKeyRing(ring);
    }

    const text =
      options.encryptionKey ??
      (await vault(WORKFLOW_VAULT_SECRETS.encryptionKey));

    return text === undefined
      ? undefined
      : [{ id: "default", key: parseMasterKey(text), from: 0 }];
  });

  /**
   * Run data is plain text without a key; say so once at startup unless the
   * process runs in development or test.
   */
  async function warnWithoutKey(): Promise<void> {
    const mode = env("NODE_ENV");

    if (mode === "development" || mode === "test") {
      return;
    }

    try {
      if ((await keyRing()) === undefined) {
        logger.warn(
          "The workflow World has no encryption key, so run inputs, outputs and stream data are stored unencrypted. Set WORKFLOW_ENCRYPTION_KEYS (or the Vault secret workflow_encryption_keys).",
        );
      }
    } catch (cause) {
      logger.error("The workflow encryption key could not be read", {
        error: cause,
      });
    }
  }

  async function getEncryptionKeyForRun(
    run: string | { readonly runId: string },
  ): Promise<Uint8Array | undefined> {
    const ring = await keyRing();

    if (ring === undefined) {
      return undefined;
    }

    const runId = typeof run === "string" ? run : run.runId;
    const stored = ring.length > 1 ? await storedKeyId(runId) : undefined;
    const entry = ring.find((candidate) => candidate.id === stored);

    return deriveRunKey((entry ?? ringKeyFor(ring, runId)).key, runId);
  }

  /**
   * Run ids to the id of the ring key stamped on them; a run keeps its key
   * through a rotation.
   */
  const stampedKeys = new Map<string, string | undefined>();

  async function storedKeyId(runId: string): Promise<string | undefined> {
    if (stampedKeys.has(runId)) {
      return stampedKeys.get(runId);
    }

    const result = await pool.query<{ id: string | null }>(
      `select attributes->>$2 as id from workflow.workflow_runs where id = $1`,
      [runId, KEY_ID_ATTRIBUTE],
    );

    const id = result.rows[0]?.id ?? undefined;

    if (id !== undefined) {
      if (stampedKeys.size >= 1000) {
        stampedKeys.clear();
      }

      stampedKeys.set(runId, id);
    }

    return id;
  }

  /**
   * Writes the id of the ring key a new run uses into its attributes. The key
   * is derived from the run's creation time, so without the stamp, editing the
   * ring's `from` dates would change the key of runs that already exist.
   */
  async function stampKeyId(runId: string): Promise<void> {
    const ring = await keyRing();

    if (ring === undefined) {
      return;
    }

    const id = ringKeyFor(ring, runId).id;
    stampedKeys.set(runId, id);
    await pool.query(
      `update workflow.workflow_runs
       set attributes = coalesce(attributes, '{}'::jsonb) || jsonb_build_object($2::text, $3::text)
       where id = $1 and not coalesce(attributes ? $2::text, false)`,
      [runId, KEY_ID_ATTRIBUTE, id],
    );
  }

  const stampOnCreate = (
    events: World["events"],
  ): World["events"]["create"] => {
    // SAFETY: `create` is overloaded over its event types; this view keeps one
    // loose signature, and the call below forwards every argument unchanged.
    const looseEvents = events as {
      readonly create: (...rest: unknown[]) => Promise<unknown>;
    };

    const forwardCreate = (...args: unknown[]): Promise<unknown> =>
      looseEvents.create(...args);

    const wrapped = async (...args: unknown[]): Promise<unknown> => {
      const result = await forwardCreate(...args);
      const data = args[1];

      const created =
        typeof data === "object" &&
        data !== null &&
        "eventType" in data &&
        data.eventType === "run_created";

      if (
        created &&
        typeof result === "object" &&
        result !== null &&
        "run" in result
      ) {
        const run: unknown = result.run;

        if (
          typeof run === "object" &&
          run !== null &&
          "runId" in run &&
          typeof run.runId === "string"
        ) {
          await stampKeyId(run.runId).catch((cause: unknown) => {
            logger.error("The run's encryption key id could not be stored", {
              error: cause,
            });
          });
        }
      }

      return result;
    };

    // SAFETY: `create` is overloaded over its event types; the wrapper forwards
    // every argument and returns the base World's result unchanged.
    return wrapped as World["events"]["create"];
  };

  return { warnWithoutKey, getEncryptionKeyForRun, stampOnCreate };
}
