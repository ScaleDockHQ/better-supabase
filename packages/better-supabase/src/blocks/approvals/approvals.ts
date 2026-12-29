import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  Approver,
  AuthorizationHooks,
} from "../../core/contracts/authorization-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { FilterQuery } from "../../list/filter-query.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { ApprovalLink, ApprovalLinkPreview } from "./links.ts";
import type {
  ApprovalPolicyFinding,
  ApprovalPolicyProbe,
} from "./policy-test.ts";

import {
  allWithFields,
  blockFields,
  extraFieldsArg,
  withFields,
} from "../../core/block-fields.ts";
import { sha256Hex } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { subjectRefOf } from "../../core/block-subjects.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { sleep } from "../../core/sleep.ts";
import {
  applyTemporal,
  blockCall,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { linkOf, linkPreviewOf } from "./links.ts";
import { approvalListSurface } from "./lists.ts";
import { findingOf } from "./policy-test.ts";

export interface ApprovalsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the request columns the app adds (columns the app's
   * schema files add to the table), keyed by column name. It types and parses
   * them on every read, and validates them on `request`, which returns a
   * `validation` error for a bad value.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Approvals<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
  /**
   * The authorization hooks. `approverOf` sees every approve, reject and
   * delegate with kind `<subject type>.<action>` and the subject id, after the
   * SQL eligibility check, and can only refuse. Needs `approver`.
   */
  readonly authorization?: Pick<AuthorizationHooks, "approverOf">;
  /** The signed-in user the transport runs as, for `approverOf`. */
  readonly approver?: Approver;
}

export type ApprovalStatus =
  | "pending"
  | "approved"
  | "rejected"
  | "cancelled"
  | "expired"
  | "consumed";

/**
 * `confirm`: the requester may approve their own request, as a second look.
 * `authorize`: someone else has to decide each step.
 */
export type ApprovalMode = "confirm" | "authorize";

/** Who may decide a step. Any match is enough. */
export interface ApprovalApprovers {
  readonly permission?: string;
  readonly role?: string;
  readonly team?: string;
  readonly users?: readonly string[];
  /** The requester's manager, through the employees block. */
  readonly manager?: boolean;
}

export interface ApprovalStep {
  readonly approvers: ApprovalApprovers;
  /** Approvals the step needs; `0` with `all` until the request is filed. */
  readonly required: number;
  /**
   * Each approver in `users` decides, or a delegate acting for them. A step
   * over `approvers.permission` resolves its holders to `users` when the
   * request is filed.
   */
  readonly all?: boolean;
  /** A Postgres interval after which `escalateTo` may decide the step too. */
  readonly escalateAfter?: string;
  /** The fallback approvers once the step has waited `escalateAfter`. */
  readonly escalateTo?: ApprovalApprovers;
  /** Whether `escalate_approvals` let `escalateTo` decide this step. */
  readonly escalated?: boolean;
}

/**
 * A step to save. `required: "all"` with only `approvers.permission` asks every
 * holder of the permission when a request is filed.
 */
export interface ApprovalStepInput {
  readonly approvers: ApprovalApprovers;
  readonly required?: number | "all";
  /** A Postgres interval or ISO 8601 duration, such as `PT4H`. */
  readonly escalateAfter?: string;
  readonly escalateTo?: ApprovalApprovers;
}

export interface ApprovalRequest {
  readonly id: string;
  /** `null` for a request filed without an organization (`tenantless`). */
  readonly organizationId: string | null;
  readonly subject: RecordRef;
  readonly action: string;
  readonly status: ApprovalStatus;
  readonly mode: ApprovalMode;
  /** The current step, from 0. */
  readonly step: number;
  /** The policy's steps when the request was made. */
  readonly steps: readonly ApprovalStep[];
  readonly requestedBy?: string;
  readonly reason?: string;
  readonly payload: Readonly<Record<string, unknown>>;
  /** The hex SHA-256 `consume` checks, from `approvalFingerprint`. */
  readonly fingerprint?: string;
  readonly expiresAt?: Temporal.Instant;
  readonly decidedAt?: Temporal.Instant;
  /** When `consume` used the approval. */
  readonly consumedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
}

/** What a request needs right now, from `requirement`. */
export interface ApprovalRequirement {
  readonly mode: ApprovalMode;
  readonly steps: readonly ApprovalStep[];
  readonly selfApproval: boolean;
  /** The request lifetime as a Postgres interval, when one applies. */
  readonly expiresIn?: string;
  /** The tenant policies that matched, in order. */
  readonly policies: readonly string[];
  /** The floor's effects, which tenant and platform policies match on. */
  readonly effects?: readonly string[];
}

/**
 * A tenant's approval policy. It tightens the config policy for the same
 * subject type and action and can never loosen it.
 */
export interface ApprovalTenantPolicy {
  readonly id: string;
  /** `null` for a platform policy (`options.platformPolicies`). */
  readonly organizationId: string | null;
  /** `*` matches every subject type. */
  readonly subjectType: string;
  /** `*` matches every action of the subject type. */
  readonly action: string;
  /** Matches only requests whose floor carries this effect. */
  readonly effect?: string;
  readonly name: string;
  /** Applies only to requests whose payload matches; none applies always. */
  readonly conditions?: FilterQuery;
  readonly mode: ApprovalMode;
  /** Added after the steps of the config policy and earlier tenant policies. */
  readonly steps: readonly ApprovalStep[];
  readonly selfApproval: boolean;
  readonly expiresIn?: string;
  readonly enabled: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt?: Temporal.Instant;
}

/**
 * The app's own policy for one request, which the service role passes to
 * `request`. It only tightens the configured and stored policies for the
 * subject type and action: their steps come first, the stricter mode wins,
 * self-approval needs both to allow it and the shorter expiry applies. Without
 * a configured or stored policy it is the request's whole policy.
 */
export interface ApprovalRequestPolicy {
  /**
   * In order. `required` is a count (`1` for any approver, `n` for a quorum) or
   * `"all"`: every named user, or every holder of `approvers.permission`.
   */
  readonly steps: readonly ApprovalStepInput[];
  readonly mode?: ApprovalMode;
  readonly selfApproval?: boolean;
  /** An ISO 8601 duration or Postgres interval, such as `P2D`. */
  readonly expiresIn?: string;
  /**
   * The employee whose manager an `approvers.manager` step asks, instead of the
   * requester's. Needs the employees block.
   */
  readonly managerOf?: string;
}

/** A new policy needs `subjectType`, `action` and `name`; `id` changes one. */
export interface ApprovalPolicyInput {
  readonly id?: string;
  /** `*` for every subject type. */
  readonly subjectType?: string;
  /** `*` for every action of the subject type. */
  readonly action?: string;
  /** An effect a floor declares; `null` removes it. */
  readonly effect?: string | null;
  readonly name?: string;
  /** `null` removes the conditions. */
  readonly conditions?: FilterQuery | null;
  readonly mode?: ApprovalMode;
  readonly steps?: readonly ApprovalStepInput[];
  readonly selfApproval?: boolean;
  /** A Postgres interval such as `3 days`; `null` removes it. */
  readonly expiresIn?: string | null;
  readonly enabled?: boolean;
  /**
   * Values for the columns the app's schema files add, keyed by column name; a
   * key left out keeps its value.
   */
  readonly fields?: Readonly<Record<string, unknown>>;
}

export interface ApprovalDecision {
  readonly id: string;
  readonly step: number;
  readonly approver?: string;
  readonly decision: "approved" | "rejected" | "delegated";
  readonly delegateTo?: string;
  readonly comment?: string;
  readonly createdAt: Temporal.Instant;
}

/** An item to file with `request({ items })`. */
export interface ApprovalItemInput {
  /** Unique within the request, 1 to 200 characters. */
  readonly key: string;
  readonly label?: string;
  readonly payload?: Readonly<Record<string, unknown>>;
  /**
   * The permission a decider of this item holds. Without it, the approvers of
   * the policy's current step decide it.
   */
  readonly permission?: string;
  /** Keys of items listed before this one; it can't be approved before them. */
  readonly dependsOn?: readonly string[];
  /**
   * Values for the columns your schema files add to `approval_items`, by column
   * name. A key left out keeps the column's default.
   */
  readonly fields?: Readonly<Record<string, unknown>>;
}

export type ApprovalItemStatus = "pending" | "approved" | "rejected";

/** One thing a request asks to approve. */
export interface ApprovalItem {
  readonly id: string;
  readonly key: string;
  readonly label?: string;
  readonly payload: Readonly<Record<string, unknown>>;
  readonly permission?: string;
  readonly dependsOn: readonly string[];
  readonly status: ApprovalItemStatus;
  /** The record the approved item created, from `recordCreated`. */
  readonly created?: RecordRef;
  /** The user who decided the item; none when `settle` closed it. */
  readonly decidedBy?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  /** The columns your schema files add to `approval_items`, by column name. */
  readonly fields?: Readonly<Record<string, unknown>>;
}

/** One decision of `decideItems`. */
export interface ApprovalItemDecision {
  readonly key: string;
  readonly decision: "approve" | "reject";
}

/** A request with its items, from `decideItems` and `settle`. */
export interface ApprovalRequestWithItems extends ApprovalRequest {
  readonly items: readonly ApprovalItem[];
}

/** A request with its decisions, from `get`. */
export interface ApprovalRequestDetail extends ApprovalRequestWithItems {
  /** Whether the caller can decide the current step. */
  readonly canDecide: boolean;
  readonly decisions: readonly ApprovalDecision[];
}

export interface ApprovalRequestInput {
  /** An action `options.policies` names for the subject type. */
  readonly action: string;
  readonly reason?: string;
  /**
   * Passed to the job the final approval enqueues. Tenant policy conditions
   * match against it.
   */
  readonly payload?: Readonly<Record<string, unknown>>;
  /**
   * Binds the approval to one exact request: `consume` refuses a different
   * fingerprint. Build it with `approvalFingerprint`.
   */
  readonly fingerprint?: string;
  /**
   * Files the request without an organization, for a subject type in
   * `options.tenantless`; the block's `tenant` is not needed.
   */
  readonly tenantless?: boolean;
  /**
   * Files the request under the app's own policy as well, such as a workflow
   * node's approvers. Only the service role may pass it.
   */
  readonly policy?: ApprovalRequestPolicy;
  /**
   * The user the service role files the request for. They are its requester, so
   * they can't approve it unless the policy allows self-approval.
   */
  readonly requestedBy?: string;
  /**
   * Asks for several things at once, each decided on its own with
   * `decideItems`. The request settles when no item is pending. Not available
   * with the request's extra columns or for a subject type another module
   * decides.
   */
  readonly items?: readonly ApprovalItemInput[];
}

/** Who decides when the service role calls `approve` or `reject`. */
export interface ApprovalDecideOptions {
  /** The user the service role decides for, recorded as the approver. */
  readonly decidedBy?: string;
}

export interface ApprovalListOptions {
  /** `null` lists every status. Default: `pending`. */
  readonly status?: ApprovalStatus | null;
  /** Only requests whose current step the caller can decide. */
  readonly assigned?: boolean;
  /** Only requests on this subject. */
  readonly subject?: RecordRef;
  readonly pageSize?: number;
  /** Requests made before this time, for the next page. */
  readonly before?: Temporal.Instant;
  /**
   * The previous page's last id, with `before`, so rows that share its time are
   * neither skipped nor repeated.
   */
  readonly beforeId?: string;
  /** Requests without an organization instead of the block's tenant. */
  readonly tenantless?: boolean;
}

/**
 * `F` is the extra request fields `options.fields` describes. `request` and
 * `list` act in the block's `tenant`.
 */
/** What `guarded` answers: the value `run` returned, or the filed request. */
export type ApprovalGuarded<T, F extends object = Record<never, never>> =
  | { readonly ran: true; readonly value: T }
  | { readonly ran: false; readonly request: ApprovalRequest & F };

export interface Approvals<F extends object = Record<never, never>> {
  /**
   * Files a request on `subject` under its type's policy for the action. Keys
   * besides the input's own are the request's extra columns.
   */
  request(input: {
    subject: RecordRef;
    input: ApprovalRequestInput & Partial<F>;
  }): AsyncResult<ApprovalRequest & F>;
  /**
   * Approves the current step; the last step runs the policy's action. The
   * service role passes `decidedBy` to decide for a user.
   */
  approve(
    input: { id: string; comment?: string | undefined } & ApprovalDecideOptions,
  ): AsyncResult<ApprovalRequest & F>;
  /** Rejects the request. */
  reject(
    input: { id: string; comment?: string | undefined } & ApprovalDecideOptions,
  ): AsyncResult<ApprovalRequest & F>;
  /**
   * Service role only: makes a single-use link for one approver on one pending
   * request, for the app's email job. The token is bound to the approver, the
   * request and the request as it is now, and expires after `expiresIn` (a
   * Postgres interval such as `"3 days"`; default
   * `options.emailLinks.expiresIn`). The link decides nothing: it opens the
   * request in a signed-in session through `openLink`.
   */
  issueLink(input: {
    id: string;
    approverId: string;
    decision?: "approved" | "rejected" | undefined;
    expiresIn?: string | undefined;
  }): AsyncResult<ApprovalLink>;
  /**
   * Resolves a link for the signed-in caller without using it. Fails with
   * `APPROVAL_LINK_FORBIDDEN` for any user but the approver it was issued to,
   * `APPROVAL_LINK_USED`, `APPROVAL_LINK_EXPIRED` or `APPROVAL_LINK_STALE` (the
   * request changed after it was sent).
   */
  openLink(
    token: string,
  ): AsyncResult<{
    readonly request: ApprovalRequest & F;
    readonly link: ApprovalLinkPreview;
  }>;
  /**
   * Confirms the decision a link proposes, once. Above the step-up amount of
   * the request's kind it fails with `APPROVAL_STEP_UP_REQUIRED` until the
   * caller signs in again (or passes MFA); the app maps that to its auth.
   */
  confirmLink(input: {
    token: string;
    comment?: string | undefined;
  }): AsyncResult<ApprovalRequest & F>;
  /** Hands the caller's place on the current step to another member. */
  delegate(input: {
    id: string;
    userId: string;
    comment?: string | undefined;
  }): AsyncResult<ApprovalRequest & F>;
  /**
   * Files a request, then polls it every `intervalMs` (default 1000) until it
   * leaves `pending` and resolves with its detail: approved, rejected,
   * cancelled or expired. Fails with a `timeout` error (hint
   * `APPROVAL_WAIT_TIMEOUT`) after `timeoutMs` (default 30000), leaving the
   * request pending, and stops early when `signal` aborts.
   */
  requestAndWait(input: {
    subject: RecordRef;
    input: ApprovalRequestInput & Partial<F>;
    timeoutMs?: number | undefined;
    intervalMs?: number | undefined;
    signal?: AbortSignal | undefined;
  }): AsyncResult<ApprovalRequestDetail & F>;
  /**
   * Cancels a pending request (the requester, a manager or the service role).
   * `reason` goes into the audit entry.
   */
  cancel(
    id: string,
    options?: { readonly reason?: string },
  ): AsyncResult<ApprovalRequest & F>;
  get(id: string): AsyncResult<ApprovalRequestDetail & F>;
  /**
   * Many requests with their decisions and items in one read, in the order
   * requested. A request that is missing or that the caller cannot read has no
   * entry.
   */
  getMany(
    ids: readonly string[],
  ): AsyncResult<readonly (ApprovalRequestDetail & F)[]>;
  /** Newest first. */
  list(
    options?: ApprovalListOptions,
  ): AsyncResult<readonly (ApprovalRequest & F)[]>;
  /**
   * One keyset page of the block tenant's requests the caller can see, newest
   * first. Sort by `createdAt` or `action`; filter by `status`, `subjectType`,
   * `subjectId`, `action` and `assigned`. Requests without an organization stay
   * on `list` with `tenantless`.
   */
  page(options?: PageOptions): AsyncResult<ListPage<ApprovalRequest & F>>;
  /**
   * The values of each facet (`status`, `subjectType`) and how many requests
   * hold each.
   */
  facets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many requests match the page's filters. */
  count(options?: CountOptions): AsyncResult<Count>;
  /** Whether the subject's latest request for the action was approved. */
  isApproved(input: {
    subject: RecordRef;
    action: string;
  }): AsyncResult<boolean>;
  /**
   * What a request would need for the subject type and action, with `payload`
   * as the request payload tenant conditions read; `null` when nothing is
   * required, so the action can run without a request.
   */
  requirement(
    input: {
      subjectType: string;
      action: string;
      payload?: Readonly<Record<string, unknown>> | undefined;
    } & { readonly tenantless?: boolean },
  ): AsyncResult<ApprovalRequirement | null>;
  /**
   * Uses an approved request once, before its action runs. A second call fails
   * with `APPROVAL_CONSUMED`, and a fingerprint other than the request's with
   * `APPROVAL_FINGERPRINT_MISMATCH`.
   */
  consume(input: {
    id: string;
    fingerprint?: string | undefined;
  }): AsyncResult<ApprovalRequest & F>;
  /**
   * The tenant's policies (`options.tenantPolicies`), or with `platform` the
   * platform policies.
   */
  listPolicies(options?: {
    readonly subjectType?: string;
    readonly pageSize?: number;
    readonly platform?: boolean;
  }): AsyncResult<readonly ApprovalTenantPolicy[]>;
  /**
   * Creates or changes a tenant policy. Needs `approvals.manage`; a platform
   * policy (`platform: true`) needs it as platform staff.
   */
  savePolicy(
    input: { input: ApprovalPolicyInput } & { readonly platform?: boolean },
  ): AsyncResult<ApprovalTenantPolicy>;
  /** Deletes a tenant policy; `false` when it did not exist. */
  removePolicy(id: string): AsyncResult<boolean>;
  /**
   * Dry-runs the policies of a subject type and action for the organization,
   * writing nothing. Each probe stands for a band, lowest first. Lists steps
   * nobody can decide, approvers who are not members or cannot read approvals,
   * a higher band that needs fewer steps than a lower one, and pending
   * delegations that loop or outlive their request. An empty list means the
   * policies hold. Needs `approvals.manage`.
   */
  policyTest(input: {
    readonly subjectType: string;
    readonly action: string;
    readonly probes?: readonly ApprovalPolicyProbe[];
  }): AsyncResult<readonly ApprovalPolicyFinding[]>;
  /**
   * Decides items of a pending request. Each item checks its own permission,
   * and one can't be approved while an item it depends on is pending or
   * rejected. Rejecting an item rejects the pending items that depend on it.
   * The request settles when no item is pending: approved when any item was
   * approved. The service role passes `decidedBy` to decide for a user.
   */
  decideItems(input: {
    id: string;
    decisions: readonly ApprovalItemDecision[];
    decidedBy?: string | undefined;
  }): AsyncResult<ApprovalRequestWithItems & F>;
  /**
   * Notes the record an approved item created, once per item, so a retried run
   * finds it instead of creating another. The requester, a manager or the
   * service role may call it.
   */
  recordCreated(input: {
    id: string;
    key: string;
    type: string;
    recordId: string;
  }): AsyncResult<ApprovalItem>;
  /**
   * Closes a pending request on the system's behalf, service role only. It
   * writes a decision without an approver (`reason` is its comment), settles
   * the pending items to `outcome` and fires the same events as a person's
   * decision, so waiters wake.
   */
  settle(input: {
    id: string;
    outcome: "approved" | "rejected";
    reason?: string | undefined;
  }): AsyncResult<ApprovalRequestWithItems & F>;
  /**
   * Approves or rejects the pending request for `action` on `subject`, the one
   * `list` finds, so a caller does not need the request id. Fails with
   * `not_found` when nothing is pending.
   */
  decideForSubject(input: {
    subject: RecordRef;
    action: string;
    decision: "approve" | "reject";
    comment?: string | undefined;
    /** The user the service role decides for. */
    decidedBy?: string | undefined;
  }): AsyncResult<ApprovalRequest & F>;
  /**
   * Runs `run` when `action` on `subject` is approved. Otherwise it files a
   * request and returns it, so a route answers once and the retry after the
   * decision runs.
   */
  guarded<T>(input: {
    subject: RecordRef;
    action: string;
    request?: ApprovalRequestInput | undefined;
    run: () => PromiseLike<T> | T;
  }): AsyncResult<ApprovalGuarded<T, F>>;
}

/**
 * Serializes `value` with object keys sorted and no whitespace. It is stable
 * for JSON values; `undefined` members are dropped as `JSON.stringify` does.
 */
function canonicalJson(value: unknown): string {
  if (Array.isArray(value)) {
    return `[${value.map((item) => (item === undefined ? "null" : canonicalJson(item))).join(",")}]`;
  }

  if (typeof value === "object" && value !== null) {
    const entries = Object.entries(value)
      .filter(([, item]) => item !== undefined)
      .toSorted(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
      .map(([key, item]) => `${JSON.stringify(key)}:${canonicalJson(item)}`);

    return `{${entries.join(",")}}`;
  }

  return value === undefined ? "null" : JSON.stringify(value);
}

/**
 * The hex SHA-256 of `value` as sorted-key JSON, for `request` and `consume`.
 * Pass the exact operation the approval covers (for example the subject, the
 * action and its arguments) so an approval for one change can't run another.
 */
export function approvalFingerprint(value: unknown): Promise<string> {
  return sha256Hex(canonicalJson(value));
}

const STATUSES: readonly ApprovalStatus[] = [
  "pending",
  "approved",
  "rejected",
  "cancelled",
  "expired",
  "consumed",
];

const DECISIONS: readonly ApprovalDecision["decision"][] = [
  "approved",
  "rejected",
  "delegated",
];

function statusOf(value: unknown): ApprovalStatus {
  const status = STATUSES.find((item) => item === value);

  if (status === undefined) {
    throw new TypeError(`unknown approval status ${String(value)}`);
  }

  return status;
}

function decisionKind(value: unknown): ApprovalDecision["decision"] {
  const decision = DECISIONS.find((item) => item === value);

  if (decision === undefined) {
    throw new TypeError(`unknown approval decision ${String(value)}`);
  }

  return decision;
}

const instant = (
  value: unknown,
  name: string,
): { readonly [key: string]: Temporal.Instant } =>
  value === null || value === undefined
    ? {}
    : { [name]: requiredInstant(value, name) };

function approversOf(value: unknown): ApprovalApprovers {
  const row = recordOf(value, "approvers");
  const permission = optionalText(row["permission"]);
  const role = optionalText(row["role"]);
  const team = optionalText(row["team"]);

  return {
    ...(permission === undefined ? {} : { permission }),
    ...(role === undefined ? {} : { role }),
    ...(team === undefined ? {} : { team }),
    ...(Array.isArray(row["users"])
      ? { users: row["users"].map((user) => textOf(user)) }
      : {}),
    ...(row["manager"] === true ? { manager: true } : {}),
  };
}

function stepOf(step: Readonly<Record<string, unknown>>): ApprovalStep {
  const pending = step["required"] === "all";
  const all = pending || step["all"] === true;
  const escalateAfter = optionalText(step["escalateAfter"]);

  return {
    approvers: approversOf(step["approvers"]),
    required: pending ? 0 : Number(step["required"] ?? 1),
    ...(all ? { all } : {}),
    ...(escalateAfter === undefined
      ? {}
      : {
          escalateAfter,
          escalateTo: approversOf(step["escalateTo"]),
          escalated: step["escalated"] === true,
        }),
  };
}

const stepsOf = (value: unknown, fn: string): readonly ApprovalStep[] =>
  recordsOf(value ?? [], fn).map(stepOf);

const effectsOf = (value: unknown): readonly string[] | undefined =>
  Array.isArray(value) && value.length > 0
    ? value.map((effect) => textOf(effect))
    : undefined;

const modeOf = (value: unknown): ApprovalMode =>
  value === "confirm" ? "confirm" : "authorize";

function requestOf(value: unknown, fn: string): ApprovalRequest {
  const row = recordOf(value, fn);
  const requestedBy = optionalText(row["requestedBy"]);
  const reason = optionalText(row["reason"]);
  const fingerprint = optionalText(row["fingerprint"]);
  const payload = row["payload"];

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["organizationId"]) ?? null,
    subject: subjectRefOf(row["subjectType"], row["subjectId"]),
    action: textOf(row["action"]),
    status: statusOf(row["status"]),
    mode: modeOf(row["mode"]),
    step: Number(row["step"]),
    steps: stepsOf(row["steps"], fn),
    payload:
      typeof payload === "object" && payload !== null && !Array.isArray(payload)
        ? recordOf(payload, fn)
        : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(requestedBy === undefined ? {} : { requestedBy }),
    ...(reason === undefined ? {} : { reason }),
    ...(fingerprint === undefined ? {} : { fingerprint }),
    ...instant(row["expiresAt"], "expiresAt"),
    ...instant(row["decidedAt"], "decidedAt"),
    ...instant(row["consumedAt"], "consumedAt"),
  };
}

const itemStatusOf = (value: unknown): ApprovalItemStatus => {
  if (value === "pending" || value === "approved" || value === "rejected") {
    return value;
  }

  throw new TypeError(`unknown approval item status ${String(value)}`);
};

function itemOf(value: unknown, fn: string): ApprovalItem {
  const row = recordOf(value, fn);
  const label = optionalText(row["label"]);
  const permission = optionalText(row["permission"]);
  const createdType = optionalText(row["createdType"]);
  const createdId = optionalText(row["createdId"]);
  const decidedBy = optionalText(row["decidedBy"]);
  const payload = row["payload"];
  const fields = row["fields"];

  return {
    id: textOf(row["id"]),
    key: textOf(row["key"]),
    payload: isRecord(payload) ? payload : {},
    ...(isRecord(fields) ? { fields } : {}),
    dependsOn: Array.isArray(row["dependsOn"])
      ? row["dependsOn"].map((key) => textOf(key))
      : [],
    status: itemStatusOf(row["status"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(label === undefined ? {} : { label }),
    ...(permission === undefined ? {} : { permission }),
    ...(createdType === undefined || createdId === undefined
      ? {}
      : { created: subjectRefOf(createdType, createdId) }),
    ...(decidedBy === undefined ? {} : { decidedBy }),
    ...instant(row["decidedAt"], "decidedAt"),
  };
}

const itemsFrom = (value: unknown, fn: string): readonly ApprovalItem[] =>
  recordsOf(value ?? [], fn).map((row) => itemOf(row, fn));

function requirementOf(value: unknown): ApprovalRequirement | null {
  if (value === null || value === undefined) {
    return null;
  }

  const row = recordOf(value, "approval_requirement");
  const expiresIn = optionalText(row["expiresIn"]);
  const effects = effectsOf(row["effects"]);

  return {
    mode: modeOf(row["mode"]),
    steps: stepsOf(row["steps"], "approval_requirement"),
    selfApproval: row["selfApproval"] === true,
    policies: Array.isArray(row["policies"])
      ? row["policies"].map((id) => textOf(id))
      : [],
    ...(expiresIn === undefined ? {} : { expiresIn }),
    ...(effects === undefined ? {} : { effects }),
  };
}

/** Save_approval_policy stores only trees `rule_check` accepts. */
const isFilterGroup = (value: unknown): value is FilterQuery =>
  isRecord(value) && value["type"] === "group" && Array.isArray(value["rules"]);

function conditionsOf(value: unknown): FilterQuery {
  if (!isFilterGroup(value)) {
    throw new TypeError(`approval conditions are ${JSON.stringify(value)}`);
  }

  return value;
}

function tenantPolicyOf(value: unknown, fn: string): ApprovalTenantPolicy {
  const row = recordOf(value, fn);
  const expiresIn = optionalText(row["expiresIn"]);
  const effect = optionalText(row["effect"]);
  const conditions = row["conditions"];
  const fields = row["fields"];

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["organizationId"]) ?? null,
    subjectType: textOf(row["subjectType"]),
    action: textOf(row["action"]),
    ...(effect === undefined ? {} : { effect }),
    name: textOf(row["name"]),
    mode: modeOf(row["mode"]),
    steps: stepsOf(row["steps"], fn),
    selfApproval: row["selfApproval"] === true,
    enabled: row["enabled"] !== false,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(conditions === null || conditions === undefined
      ? {}
      : { conditions: conditionsOf(conditions) }),
    ...(expiresIn === undefined ? {} : { expiresIn }),
    ...instant(row["updatedAt"], "updatedAt"),
    ...(isRecord(fields) ? { fields } : {}),
  };
}

function decisionOf(
  value: Readonly<Record<string, unknown>>,
): ApprovalDecision {
  const approver = optionalText(value["approver"]);
  const delegateTo = optionalText(value["delegateTo"]);
  const comment = optionalText(value["comment"]);

  return {
    id: textOf(value["id"]),
    step: Number(value["step"]),
    decision: decisionKind(value["decision"]),
    createdAt: requiredInstant(value["createdAt"], "createdAt"),
    ...(approver === undefined ? {} : { approver }),
    ...(delegateTo === undefined ? {} : { delegateTo }),
    ...(comment === undefined ? {} : { comment }),
  };
}

/** The `approvals` SQL module as typed calls. */
export function createApprovals<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: ApprovalsOptions<S>): Approvals<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "approval request fields",
  );

  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const one = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<ApprovalRequest & F> =>
    call(fn, args, (value) => value).andThen((value) =>
      withFields(fields, value, requestOf(value, fn)),
    );

  const withItems = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<ApprovalRequestWithItems & F> =>
    call(fn, args, (value) => value).andThen((value) =>
      withFields(fields, value, {
        ...requestOf(value, fn),
        items: itemsFrom(recordOf(value, fn)["items"], fn),
      }),
    );

  const approverOf = options.authorization?.approverOf;

  if (approverOf !== undefined && options.approver === undefined) {
    throw new TypeError(
      "createApprovals: authorization.approverOf needs the approver the transport runs as",
    );
  }

  const refused = dbError("forbidden", "not an approver for this step", {
    hint: "APPROVAL_FORBIDDEN",
  });

  /**
   * Runs `then` once `approverOf` allows the caller on request `id`; the SQL
   * check runs as well.
   */
  const asApprover = <T>(
    id: string,
    then: () => AsyncResult<T>,
  ): AsyncResult<T> => {
    const approver = options.approver;

    if (approverOf === undefined || approver === undefined) {
      return then();
    }

    return getRequest(id).andThen(async (request) => {
      if (!request.canDecide) {
        return err(refused);
      }

      let allowed = false;

      try {
        allowed = await approverOf(approver, {
          kind: `${request.subject.type}.${request.action}`,
          subject: request.subject.id,
          ...(request.organizationId === null
            ? {}
            : { tenant: request.organizationId }),
          ...(request.requestedBy === undefined
            ? {}
            : { requester: request.requestedBy }),
        });
      } catch {
        allowed = false;
      }

      return allowed ? then() : err(refused);
    });
  };

  const detailOf = (
    row: Readonly<Record<string, unknown>>,
    fn: string,
  ): ApprovalRequestDetail => ({
    ...requestOf(row, fn),
    canDecide: row["canDecide"] === true,
    items: itemsFrom(row["items"], fn),
    decisions: recordsOf(row["decisions"] ?? [], fn).map(decisionOf),
  });

  const getRequest = (id: string): AsyncResult<ApprovalRequestDetail & F> =>
    call("get_approval", { request_id: id }, (value) => value).andThen(
      (value) => {
        const row = recordOf(value, "get_approval");

        return withFields(fields, row, detailOf(row, "get_approval"));
      },
    );

  const decide = (
    id: string,
    decision: string,
    comment?: string,
    decideOptions?: ApprovalDecideOptions,
  ) =>
    asApprover(id, () =>
      one("decide_approval", {
        request_id: id,
        decision,
        comment: comment ?? null,
        ...(decideOptions?.decidedBy === undefined
          ? {}
          : { decided_by: decideOptions.decidedBy }),
      }),
    );

  const tenantOr = (
    tenantless: boolean | undefined,
  ): AsyncResult<string | null> =>
    tenantless === true ? AsyncResult.ok(null) : tenant();

  const requests = entityList({
    entity: "approval",
    surface: approvalListSurface,
    call,
    tenant,
    fn: "page_approvals",
    rowOf: (row, fn) => [row, requestOf(row, fn)] as const,
  });

  const client: Approvals<F> = {
    request: ({
      subject,
      input: {
        action,
        reason,
        payload,
        fingerprint,
        tenantless,
        policy,
        requestedBy,
        items,
        ...extra
      },
    }) =>
      tenantOr(tenantless).andThen((organizationId) =>
        AsyncResult.from(() => extraFieldsArg(fields, extra)).andThen((more) =>
          items === undefined
            ? one("request_approval", {
                tenant: organizationId,
                subject_type: subject.type,
                subject_id: subject.id,
                action,
                reason: reason ?? null,
                payload: payload ?? {},
                ...more,
                ...(fingerprint === undefined ? {} : { fingerprint }),
                ...(policy === undefined ? {} : { policy }),
                ...(requestedBy === undefined
                  ? {}
                  : { requested_by: requestedBy }),
              })
            : more.fields === undefined
              ? one("request_approval_items", {
                  tenant: organizationId,
                  subject_type: subject.type,
                  subject_id: subject.id,
                  action,
                  items: items.map((item) => ({
                    key: item.key,
                    label: item.label ?? null,
                    payload: item.payload ?? {},
                    permission: item.permission ?? null,
                    dependsOn: item.dependsOn ?? [],
                    ...(item.fields === undefined
                      ? {}
                      : { fields: item.fields }),
                  })),
                  reason: reason ?? null,
                  payload: payload ?? {},
                  ...(fingerprint === undefined ? {} : { fingerprint }),
                  ...(policy === undefined ? {} : { policy }),
                  ...(requestedBy === undefined
                    ? {}
                    : { requested_by: requestedBy }),
                })
              : AsyncResult.err(
                  dbError(
                    "validation",
                    "A request with items takes no extra columns",
                    {
                      hint: "APPROVAL_ITEMS_INVALID",
                      issues: [
                        {
                          message:
                            "A request with items takes no extra columns",
                          path: ["items"],
                        },
                      ],
                    },
                  ),
                ),
        ),
      ),
    approve: ({ id, comment, ...decideOptions }) =>
      decide(id, "approved", comment, decideOptions),
    reject: ({ id, comment, ...decideOptions }) =>
      decide(id, "rejected", comment, decideOptions),
    decideItems: ({ id, decisions, decidedBy }) =>
      withItems("decide_approval_items", {
        request_id: id,
        decisions: decisions.map((each) => ({
          key: each.key,
          decision: each.decision === "approve" ? "approved" : "rejected",
        })),
        ...(decidedBy === undefined ? {} : { decided_by: decidedBy }),
      }),
    recordCreated: ({ id, key, type, recordId }) =>
      call(
        "record_approval_created",
        {
          request_id: id,
          item_key: key,
          created_type: type,
          created_id: recordId,
        },
        (value) => itemOf(value, "record_approval_created"),
      ),
    settle: ({ id, outcome, reason }) =>
      withItems("settle_approval", {
        request_id: id,
        outcome,
        reason: reason ?? null,
      }),
    issueLink: ({ id, approverId, decision, expiresIn }) =>
      call(
        "issue_approval_link",
        {
          request_id: id,
          approver: approverId,
          decision: decision ?? "approved",
          expires_in: expiresIn ?? null,
        },
        (value) => linkOf(value, "issue_approval_link"),
      ),
    openLink: (token) =>
      call("open_approval_link", { token }, (value) => value).andThen(
        (value) => {
          const row = recordOf(value, "open_approval_link");

          return withFields(
            fields,
            row["request"],
            requestOf(row["request"], "open_approval_link"),
          ).then((parsed) =>
            parsed.ok
              ? ok({
                  request: parsed.data,
                  link: linkPreviewOf(row, "open_approval_link"),
                })
              : parsed,
          );
        },
      ),
    confirmLink: ({ token, comment }) =>
      one("confirm_approval_link", { token, comment: comment ?? null }),
    delegate: ({ id, userId, comment }) =>
      asApprover(id, () =>
        one("delegate_approval", {
          request_id: id,
          to_user: userId,
          comment: comment ?? null,
        }),
      ),
    cancel: (id, options) =>
      one("cancel_approval", {
        request_id: id,
        reason: options?.reason ?? null,
      }),
    get: getRequest,
    getMany: (ids) =>
      call("get_approvals", { request_ids: ids }, (value) =>
        recordsOf(value, "get_approvals").map(
          (row) => [row, detailOf(row, "get_approvals")] as const,
        ),
      ).andThen((rows) => allWithFields(fields, rows)),
    list: (list = {}) =>
      tenantOr(list.tenantless).andThen((organizationId) =>
        call(
          "list_approvals",
          {
            tenant: organizationId,
            status: list.status === undefined ? "pending" : list.status,
            assigned: list.assigned ?? false,
            subject_type: list.subject?.type ?? null,
            subject_id: list.subject?.id ?? null,
            page_size: list.pageSize ?? null,
            before: list.before?.toString() ?? null,
            before_id: list.beforeId ?? null,
          },
          (value) =>
            recordsOf(value, "list_approvals").map(
              (row) => [row, requestOf(row, "list_approvals")] as const,
            ),
        ).andThen((rows) => allWithFields(fields, rows)),
      ),
    page: (pageOptions) =>
      requests.page(pageOptions).andThen(async (page) => {
        const items = await allWithFields(fields, page.items);

        return items.ok ? ok({ ...page, items: items.data }) : items;
      }),
    facets: requests.facets,
    count: requests.count,
    isApproved: ({ subject, action }) =>
      call(
        "is_approved",
        { subject_type: subject.type, subject_id: subject.id, action },
        (value) => value === true,
      ),
    requirement: ({ subjectType, action, payload, ...requirementOptions }) =>
      tenantOr(requirementOptions.tenantless).andThen((organizationId) =>
        call(
          "approval_requirement",
          {
            tenant: organizationId,
            subject_type: subjectType,
            action,
            subject: payload ?? {},
          },
          requirementOf,
        ),
      ),
    consume: ({ id, fingerprint }) =>
      one("consume_approval", {
        request_id: id,
        fingerprint: fingerprint ?? null,
      }),
    listPolicies: (list = {}) =>
      tenantOr(list.platform).andThen((organizationId) =>
        call(
          "list_approval_policies",
          {
            tenant: organizationId,
            subject_type: list.subjectType ?? null,
            page_size: list.pageSize ?? null,
          },
          (value) =>
            recordsOf(value, "list_approval_policies").map((row) =>
              tenantPolicyOf(row, "list_approval_policies"),
            ),
        ),
      ),
    savePolicy: ({ input, ...saveOptions }) =>
      tenantOr(saveOptions.platform).andThen((organizationId) =>
        call(
          "upsert_approval_policy",
          { tenant: organizationId, policy: input },
          (value) => tenantPolicyOf(value, "upsert_approval_policy"),
        ),
      ),
    removePolicy: (id) =>
      call(
        "delete_approval_policy",
        { policy_id: id },
        (value) => value === true,
      ),
    policyTest: ({ subjectType, action, probes }) =>
      tenantOr(false).andThen((organizationId) =>
        call(
          "approvals_policy_test",
          {
            tenant: organizationId,
            subject_type: subjectType,
            action,
            probes: probes ?? null,
          },
          (value) =>
            recordsOf(value, "approvals_policy_test").flatMap(findingOf),
        ),
      ),
    requestAndWait: ({
      subject,
      input,
      timeoutMs = 30_000,
      intervalMs = 1000,
      signal,
    }) =>
      hooked.request({ subject, input }).andThen(async (filed) => {
        const deadline = Date.now() + timeoutMs;

        for (;;) {
          const current = await hooked.get(filed.id);

          if (!current.ok || current.data.status !== "pending") {
            return current;
          }

          if (signal?.aborted || Date.now() + intervalMs > deadline) {
            return err(
              dbError("timeout", `Request ${filed.id} is still pending`, {
                hint: "APPROVAL_WAIT_TIMEOUT",
              }),
            );
          }

          await sleep(intervalMs, signal);
        }
      }),
    decideForSubject: ({ subject, action, decision, comment, decidedBy }) =>
      hooked.list({ subject, status: "pending" }).andThen(async (requests) => {
        const found = requests.find((each) => each.action === action);

        if (found === undefined) {
          return err(
            dbError("not_found", `No pending ${action} request for the record`),
          );
        }

        return decision === "approve"
          ? hooked.approve({
              id: found.id,
              comment,
              ...(decidedBy === undefined ? {} : { decidedBy }),
            })
          : hooked.reject({
              id: found.id,
              comment,
              ...(decidedBy === undefined ? {} : { decidedBy }),
            });
      }),
    guarded: <T>({
      subject,
      action,
      request,
      run,
    }: {
      subject: RecordRef;
      action: string;
      request?: ApprovalRequestInput | undefined;
      run: () => PromiseLike<T> | T;
    }) =>
      hooked
        .isApproved({ subject, action })
        .andThen<ApprovalGuarded<T, F>>(async (approved) => {
          if (approved) {
            return ok({ ran: true as const, value: await run() });
          }

          // SAFETY: the request carries no extra columns, so Partial<F> is empty.
          const input = { ...request, action } as ApprovalRequestInput &
            Partial<F>;

          return hooked
            .request({ subject, input })
            .map((filed) => ({ ran: false as const, request: filed }));
        }),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Approvals<F> = withBlockHooks(client, options.hooks, {
    block: "approvals",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
