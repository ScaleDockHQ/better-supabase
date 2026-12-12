import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { isList } from "../../core/guards.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import {
  applyTemporal,
  blockCall,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** One assignment: a user limited to a value, or to their own records. */
export interface RowScope {
  readonly id: string;
  readonly organizationId: string;
  readonly userId: string;
  /** A scope kind declared in `blocks["row-scopes"].on`, such as `branch`. */
  readonly kind: string;
  /** The value the user is limited to; `undefined` for an owner scope. */
  readonly valueId: string | undefined;
  /** The record types it limits; `undefined` for every type of the kind. */
  readonly appliesTo: readonly string[] | undefined;
  /** The value new records of the kind take when they name none. */
  readonly isDefault: boolean;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
}

/** A scope the app declared on a record type. */
export interface RowScopeKind {
  readonly subjectType: string;
  readonly kind: string;
  readonly relation: "link" | "owner" | "via";
  readonly column: string;
  readonly nullVisible: boolean;
  readonly via: string | undefined;
}

export interface RowScopes {
  /**
   * Gives a user a scope in an organization. Assigning the same value again
   * changes `appliesTo` and `isDefault`. Needs `row_scopes.manage`.
   */
  assign(input: {
    readonly organizationId: string;
    readonly userId: string;
    readonly kind: string;
    /** The id the user is limited to. Leave it out for an owner scope. */
    readonly valueId?: string;
    /** Limit only these record types of the kind. */
    readonly appliesTo?: readonly string[];
    readonly isDefault?: boolean;
    /** Makes a retry return the first result (`idempotency` option). */
    readonly idempotencyKey?: string | undefined;
  }): AsyncResult<RowScope>;
  /** Takes an assignment away; `false` when it does not exist. */
  revoke(input: { readonly id: string }): AsyncResult<boolean>;
  /**
   * A user's assignments in an organization: the caller's own without `userId`,
   * anyone's with `row_scopes.manage`.
   */
  list(input: {
    readonly organizationId: string;
    readonly userId?: string;
  }): AsyncResult<RowScope[]>;
  /** The scopes the app declared, by record type. */
  kinds(): AsyncResult<RowScopeKind[]>;
}

export interface RowScopesOptions extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** Claims `assign({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly hooks?: NoInfer<BlockHooks<RowScopes>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

function scopeOf(row: Readonly<Record<string, unknown>>): RowScope {
  const appliesTo = row["appliesTo"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    userId: textOf(row["userId"]),
    kind: textOf(row["kind"]),
    valueId: optionalText(row["valueId"]),
    appliesTo: isList(appliesTo) ? appliesTo.map(textOf) : undefined,
    isDefault: row["isDefault"] === true,
    createdBy: optionalText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

function relationOf(value: unknown): RowScopeKind["relation"] {
  return value === "owner" || value === "via" ? value : "link";
}

function kindOf(row: Readonly<Record<string, unknown>>): RowScopeKind {
  return {
    subjectType: textOf(row["subjectType"]),
    kind: textOf(row["kind"]),
    relation: relationOf(row["relation"]),
    column: textOf(row["column"]),
    nullVisible: row["nullVisible"] !== false,
    via: optionalText(row["via"]),
  };
}

/**
 * The row-scopes block: limits what a user sees inside a tenant by a link
 * value, by ownership or through a linked record.
 */
export function createRowScopes(options: RowScopesOptions): RowScopes {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const client: RowScopes = {
    assign: (input) => {
      const sent = {
        tenant: input.organizationId,
        target_user: input.userId,
        kind: input.kind,
        value_id: input.valueId ?? null,
        applies_to: input.appliesTo ?? null,
        is_default: input.isDefault ?? false,
      };

      return idempotentCall({
        claims: options.idempotency,
        key: input.idempotencyKey,
        scope: input.organizationId,
        name: "assign_row_scope",
        args: sent,
        run: () => call("assign_row_scope", sent, (value) => value),
        decode: (value) => scopeOf(recordOf(value, "assign_row_scope")),
      });
    },
    revoke: ({ id }) =>
      call("revoke_row_scope", { scope: id }, (value) => value === true),
    list: ({ organizationId, userId }) =>
      call(
        "list_row_scopes",
        { tenant: organizationId, target_user: userId ?? null },
        (value) => recordsOf(value, "list_row_scopes").map(scopeOf),
      ),
    kinds: () =>
      call("row_scope_kinds", {}, (value) =>
        recordsOf(value, "row_scope_kinds").map(kindOf),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "row-scopes",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
