import type { StandardSchemaV1 } from "@standard-schema/spec";

import type {
  AuthorizationApproval,
  AuthorizationFieldView,
  AuthorizationOperation,
  OperationEffect,
  RowFields,
} from "../config/authorization.ts";
import type {
  AnyAuthorizer,
  AuthorizationEnforcement,
} from "../core/authorizer.ts";
import type { AuthorizationActor } from "../core/decision.ts";
import type { DbErrorKind } from "../core/errors.ts";
import type { IdempotencyClaims } from "../core/idempotent-write.ts";
import type { OperationTable } from "../core/operations.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { Result } from "../core/result.ts";
import type { ActionMethod } from "../spec/resource.ts";

/** Risk and side-effect metadata for an operation. */
export interface OperationMeta {
  readonly risk?: "low" | "medium" | "high";
  readonly effects?: readonly OperationEffect[];
  readonly title?: string;
}

/** Subject reference carried by an operation. */
export interface OperationSubject<I = unknown> {
  readonly type: string;
  readonly id?: (input: I) => string | undefined;
}

/** Typed error shape for AI tools and workflow steps. */
export interface OperationError {
  readonly code: string;
  readonly status: number;
  readonly detail: string;
  readonly kind: DbErrorKind;
}

/** Runtime context passed to `runOperation` and an operation's handler. */
export interface OperationContext<DbT = unknown> {
  readonly db?: DbT;
  readonly actor?: AuthorizationActor;
  readonly callerId?: string;
  readonly organizationId?: string;
  readonly idempotencyKey?: string;
  readonly expectedVersion?: string;
  readonly claims?: IdempotencyClaims;
  readonly scope?: string;
  readonly authorizer?: AnyAuthorizer;
  readonly operations?: OperationTable;
  readonly fieldViews?: Readonly<Record<string, AuthorizationFieldView>>;
  readonly rowFields?: RowFields;
  readonly request?: RequestContext;
}

/** What `defineOperation` takes. */
export interface OperationSpec<I = unknown, O = unknown, DbT = unknown> {
  /** Unique dotted name, such as `inventory.receive` or `purchase_order.place`. */
  readonly name: string;
  readonly title: string;
  readonly description: string;
  readonly input?: StandardSchemaV1<unknown, I>;
  readonly output?: StandardSchemaV1<unknown, O>;
  /**
   * Default permission key checked when the authorization provider does not
   * override `operation.<name>`.
   */
  readonly permission?: string;
  readonly meta?: OperationMeta;
  readonly approval?: AuthorizationApproval;
  readonly subject?: OperationSubject<I>;
  /** Whether the operation supports idempotency keys via `begin_idempotent`. */
  readonly idempotent?: boolean;
  /** Whether the operation accepts an optimistic concurrency version check. */
  readonly expectedVersion?: boolean;
  /** Event types emitted by the operation. */
  readonly emits?: readonly string[];
  /** Declared domain error codes this operation may raise. */
  readonly errors?: readonly string[];
  /** HTTP method used when projected to REST. Defaults to `POST`. */
  readonly method?: ActionMethod;
  /** Relative path used when projected to a resource action. */
  readonly path?: string;
  /** HTTP success status code. Defaults to 200. */
  readonly status?: number;
  readonly enforcement?: AuthorizationEnforcement;
  handler(
    input: I,
    ctx: OperationContext<DbT>,
  ): Result<O> | PromiseLike<Result<O>>;
}

/** A frozen operation definition (`apiVersion: 1`). */
export interface OperationDefinition<
  I = unknown,
  O = unknown,
  DbT = unknown,
> extends OperationSpec<I, O, DbT> {
  readonly apiVersion: 1;
  /** The authorization operation key: `operation.<name>`. */
  readonly operationKey: string;
}

/** Result of `runOperation` on success. */
export interface OperationResult<O = unknown> {
  readonly data: O;
  /** Fields masked by the authorization provider's `fieldViews`, if any. */
  readonly hidden?: readonly string[];
  readonly replayed?: boolean;
}

/** Serializable description of an operation for CLI listings and registries. */
export interface OperationListing {
  readonly name: string;
  readonly operationKey: string;
  readonly title: string;
  readonly description: string;
  readonly permission: string | undefined;
  readonly risk: "low" | "medium" | "high" | undefined;
  readonly effects: readonly OperationEffect[] | undefined;
  readonly idempotent: boolean;
  readonly expectedVersion: boolean;
  readonly emits: readonly string[];
  readonly errors: readonly string[];
  readonly authorization: AuthorizationOperation | undefined;
}
