import type { RequiredTenantOption } from "../../core/entity-list.ts";
import type { CredentialRef } from "../../credentials/provider.ts";
import type { AllowUrl } from "../webhooks/url-policy.ts";
import type {
  AiBatch,
  AiProviderKey,
  AiKeys,
  AiKeysOptions,
  ResolvedProviderKey,
} from "./types.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { revokeIfConfigured } from "../../credentials/compose.ts";
import {
  credentialRefInTenant,
  foreignCredentialRef,
} from "../../credentials/provider.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  isRecord,
  recordOf,
  recordsOf,
  pageOf,
} from "../shared.ts";
import { publicUrl } from "../webhooks/url-policy.ts";
import { batchListSurface, keyListSurface } from "./lists.ts";
import { batchOf, itemOf, keyOf, refOf } from "./rows.ts";

export type {
  AiBatch,
  AiBatchCounts,
  AiBatchItem,
  AiBatchItemInput,
  AiBatchItemStatus,
  AiBatchPatch,
  AiBatchStatus,
  AiProviderKey,
  AiProviderKeyInput,
  AiKeys,
  AiKeysOptions,
  NewAiBatch,
  ResolvedProviderKey,
} from "./types.ts";

const sameRef = (a: CredentialRef, b: CredentialRef): boolean =>
  JSON.stringify(a) === JSON.stringify(b);

/**
 * A settings key whose name says it holds a secret. The SQL function refuses
 * the same names at any depth.
 */
const SECRET_SETTING = /key|token|secret|passw|authorization/i;

const BASE_URL = /^base_?url$/i;

/** The first settings key, at any depth, named like a secret. */
function secretSetting(value: unknown): string | undefined {
  if (Array.isArray(value)) {
    for (const item of value) {
      const found = secretSetting(item);

      if (found !== undefined) {
        return found;
      }
    }

    return undefined;
  }

  if (!isRecord(value)) {
    return undefined;
  }

  for (const [name, item] of Object.entries(value)) {
    if (SECRET_SETTING.test(name)) {
      return name;
    }

    const found = secretSetting(item);

    if (found !== undefined) {
      return found;
    }
  }

  return undefined;
}

const invalidSettings = (hint: string, message: string) =>
  err(dbError("invalid_input", message, { hint }));

/**
 * Refuses settings that hold a secret, and a base URL outside `allowUrl` (by
 * default `publicUrl()`: HTTPS, no credentials, public addresses only).
 */
function checkSettings(
  settings: Readonly<Record<string, unknown>> | undefined,
  allowUrl: () => AllowUrl,
): AsyncResult<true> {
  return AsyncResult.from(async () => {
    if (settings === undefined) {
      return ok(true as const);
    }

    const secret = secretSetting(settings);

    if (secret !== undefined) {
      return invalidSettings(
        "AI_PROVIDER_KEY_SETTINGS_SECRET",
        `settings.${secret} looks like a secret: store it in the credential`,
      );
    }

    for (const [name, value] of Object.entries(settings)) {
      if (!BASE_URL.test(name) || value === undefined) {
        continue;
      }

      const url = typeof value === "string" ? URL.parse(value) : null;
      let allowed = false;

      try {
        allowed = url !== null && (await allowUrl()(url));
      } catch {
        allowed = false;
      }

      if (!allowed) {
        return invalidSettings(
          "AI_PROVIDER_KEY_BASE_URL_UNSAFE",
          `settings.${name} must be a public https URL`,
        );
      }
    }

    return ok(true as const);
  });
}

/** Per-tenant provider keys and provider batch jobs. */
export function createAiKeys(options: AiKeysOptions): AiKeys {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const credentials = options.credentials;
  let allowUrl: AllowUrl | undefined = options.allowBaseUrl;

  const baseUrlPolicy = (): AllowUrl => {
    allowUrl ??= publicUrl();

    return allowUrl;
  };

  const revoke = (
    ref: CredentialRef,
    organizationId: string,
  ): AsyncResult<boolean> =>
    revokeIfConfigured(credentials, ref, {
      subject: { type: "app" },
      tenant: organizationId,
    });

  const revokeAll = (keys: readonly AiProviderKey[]): AsyncResult<number> =>
    AsyncResult.from(async () => {
      for (const key of keys) {
        const revoked = await revoke(key.credentialRef, key.organizationId);

        if (!revoked.ok) {
          return revoked;
        }
      }

      return ok(keys.length);
    });

  const keyPages = entityList<AiProviderKey, RequiredTenantOption>({
    entity: "ai_provider_key",
    surface: keyListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_ai_provider_keys",
    rowOf: (row) => keyOf(row),
  });

  const batchPages = entityList<AiBatch, RequiredTenantOption>({
    entity: "ai_batch",
    surface: batchListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_ai_batches",
    rowOf: (row) => batchOf(row),
  });

  const client: AiKeys = {
    keys: {
      page: keyPages.page,
      facets: keyPages.facets,
      count: keyPages.count,
      get: (keyId) =>
        call("get_ai_provider_key", { id: keyId }, (value) =>
          value === null || value === undefined ? undefined : keyOf(value),
        ).andThen((row) => foundOrNotFound("ai_provider_key", row, keyId)),
      list: (organizationId, options) =>
        call("list_ai_provider_keys", { tenant: organizationId }, (value) => {
          const rows = recordsOf(value, "list_ai_provider_keys").map(keyOf);

          return options?.limit === undefined
            ? rows
            : rows.slice(0, options.limit);
        }),
      upsert: ({ organizationId, key }) =>
        checkSettings(key.settings, baseUrlPolicy)
          .andThen(() =>
            call(
              "upsert_ai_provider_key",
              {
                tenant: organizationId,
                provider: key.provider,
                credential_ref: key.credentialRef,
                name: key.name,
                settings: key.settings,
                enabled: key.enabled,
              },
              (value) => recordOf(value, "upsert_ai_provider_key"),
            ),
          )
          .andThen((saved) => {
            const stored = keyOf(saved["key"]);
            const replaced = saved["replaced"];

            return isRecord(replaced) &&
              !sameRef(refOf(replaced), stored.credentialRef)
              ? revoke(refOf(replaced), stored.organizationId).map(() => stored)
              : AsyncResult.ok(stored);
          }),
      remove: (keyId) =>
        call("delete_ai_provider_key", { id: keyId }, (value) =>
          value === null || value === undefined ? undefined : keyOf(value),
        ).andThen((key) =>
          key === undefined
            ? AsyncResult.ok(false)
            : revoke(key.credentialRef, key.organizationId).map(() => true),
        ),
      removeAll: (organizationId) =>
        service(
          "delete_ai_provider_keys",
          { tenant: organizationId },
          (value) => recordsOf(value, "delete_ai_provider_keys").map(keyOf),
        ).andThen(revokeAll),
      resolve: ({ organizationId, ...resolveOptions }) =>
        service(
          "ai_provider_keys_for",
          { tenant: organizationId, providers: resolveOptions.providers },
          (value) => recordsOf(value, "ai_provider_keys_for").map(keyOf),
        ).andThen((keys) =>
          AsyncResult.from(async () => {
            if (keys.length === 0) {
              return ok([]);
            }

            if (credentials === undefined) {
              return err(
                dbError(
                  "invalid_input",
                  "createAiKeys needs credentials to resolve provider keys",
                  { hint: "AI_PROVIDER_KEY_UNRESOLVED" },
                ),
              );
            }

            const foreign = keys.find(
              (key) =>
                !credentialRefInTenant(key.credentialRef, organizationId),
            );

            if (foreign !== undefined) {
              return err(foreignCredentialRef(organizationId));
            }

            const tokens = await Promise.all(
              keys.map((key) =>
                credentials.getToken(key.credentialRef, {
                  subject: { type: "app" },
                  ...(resolveOptions.signal === undefined
                    ? {}
                    : { signal: resolveOptions.signal }),
                }),
              ),
            );

            const resolved: ResolvedProviderKey[] = [];

            for (const [index, token] of tokens.entries()) {
              if (!token.ok) {
                return token;
              }

              const key = keys[index];

              if (key === undefined) {
                continue;
              }

              resolved.push({
                provider: key.provider,
                name: key.name,
                token: token.data.token,
                headers: token.data.headers,
                settings: key.settings,
              });
            }

            return ok(resolved);
          }),
        ),
    },
    batches: {
      record: ({ organizationId, batch }) =>
        call(
          "record_ai_batch",
          {
            tenant: organizationId,
            provider: batch.provider,
            reference: batch.reference,
            fields: {
              ...(batch.userId === undefined ? {} : { user_id: batch.userId }),
              ...(batch.itemCount === undefined
                ? {}
                : { item_count: batch.itemCount }),
              ...(batch.metadata === undefined
                ? {}
                : { metadata: batch.metadata }),
              ...(batch.status === undefined ? {} : { status: batch.status }),
              ...(batch.rawStatus === undefined
                ? {}
                : { raw_status: batch.rawStatus }),
              ...(batch.counts === undefined ? {} : { counts: batch.counts }),
              ...(batch.expiresAt === undefined
                ? {}
                : { expires_at: batch.expiresAt.toString() }),
            },
          },
          batchOf,
        ),
      page: batchPages.page,
      facets: batchPages.facets,
      count: batchPages.count,
      getBatch: (batchId) =>
        call("get_ai_batch", { id: batchId }, (value) =>
          value === null || value === undefined ? undefined : batchOf(value),
        ).andThen((row) => foundOrNotFound("ai_batch", row, batchId)),
      list: ({ organizationId, ...listOptions }) =>
        call(
          "list_ai_batches",
          {
            tenant: organizationId,
            status: listOptions.status,
            max_rows: listOptions.limit,
          },
          (value) => recordsOf(value, "list_ai_batches").map(batchOf),
        ),
      items: ({ batchId, ...itemOptions }) =>
        call(
          "list_ai_batch_items",
          {
            id: batchId,
            after: pageOf(itemOptions).cursor,
            max_rows: itemOptions.limit,
          },
          (value) => recordsOf(value, "list_ai_batch_items").map(itemOf),
        ),
      due: (dueOptions = {}) =>
        service(
          "due_ai_batches",
          { batch: dueOptions.batch, lease_seconds: dueOptions.leaseSeconds },
          (value) => recordsOf(value, "due_ai_batches").map(batchOf),
        ),
      update: ({ batchId, patch }) => {
        const fields: Record<string, unknown> = {};

        if (patch.status !== undefined) {
          fields["status"] = patch.status;
        }

        if (patch.rawStatus !== undefined) {
          fields["raw_status"] = patch.rawStatus;
        }

        if (patch.counts !== undefined) {
          fields["counts"] = patch.counts;
        }

        if (patch.error !== undefined) {
          fields["error"] = patch.error;
        }

        if (patch.expiresAt !== undefined) {
          fields["expires_at"] = patch.expiresAt.toString();
        }

        if (patch.resultsSaved !== undefined) {
          fields["results_saved"] = patch.resultsSaved;
        }

        if (patch.nextPollAt !== undefined) {
          fields["next_poll_at"] = instantArg(patch.nextPollAt);
        }

        return service("update_ai_batch", { id: batchId, fields }, batchOf);
      },
      saveItems: ({ batchId, items }) =>
        service(
          "upsert_ai_batch_items",
          {
            id: batchId,
            items: {
              items: items.map((item) => ({
                request_id: item.requestId,
                status: item.status,
                output: item.output ?? null,
                usage: item.usage ?? null,
                error: item.error ?? null,
              })),
            },
          },
          (value) => Number(value ?? 0),
        ),
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "ai-keys",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
