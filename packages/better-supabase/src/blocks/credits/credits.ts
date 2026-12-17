import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  CreditAction,
  CreditAdjustResult,
  CreditEstimate,
  CreditGrant,
  CreditGrantResult,
  Credits,
  CreditsOptions,
} from "./types.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { dbError } from "../../core/errors.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  recordOf,
  recordsOf,
} from "../shared.ts";
import {
  allowanceOf,
  balanceOf,
  estimateOf,
  grantOf,
  optional,
  rateOf,
  spendOf,
  thresholdOf,
  transactionOf,
} from "./rows.ts";

/** The actions as the SQL functions read them. */
const actionsArg = (
  actions: readonly CreditAction[],
): readonly Readonly<Record<string, unknown>>[] =>
  actions.map((action) => ({
    meter: action.meter,
    quantity: action.quantity ?? 1,
  }));

/** The `credits` SQL module as typed calls. */
export function createCredits<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: CreditsOptions<S>): Credits<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);

  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const fields: BlockFields<F> = blockFields(options.fields, "grant fields");

  /** A `{ grant, balance }` result with the grant's extra fields parsed. */
  const grantResult = (
    value: unknown,
    fn: string,
  ): AsyncResult<CreditGrantResult<F>> => {
    const row = recordOf(value, fn);
    const balance = Number(row["balance"]);

    return fields
      .row(grantOf(row["grant"], fn))
      .map((grant): CreditGrantResult<F> => ({ grant, balance }));
  };

  const estimate = (
    actions: readonly CreditAction[],
  ): AsyncResult<CreditEstimate> =>
    tenant().andThen((organizationId) =>
      call(
        "estimate_credits",
        { tenant: organizationId, actions: actionsArg(actions) },
        (value) => estimateOf(value, "estimate_credits"),
      ),
    );

  const client: Credits<F> = {
    balance: () =>
      tenant().andThen((organizationId) =>
        call("credit_balance", { tenant: organizationId }, (value) =>
          balanceOf(value, "credit_balance"),
        ),
      ),
    estimate,
    check: (actions) =>
      estimate(actions).andThen((estimated) =>
        estimated.status === "insufficient"
          ? AsyncResult.err(
              dbError(
                "quota_exceeded",
                `Not enough credits: ${String(estimated.total)} needed, ${String(estimated.balance)} left`,
                {
                  hint: "CREDITS_INSUFFICIENT",
                  meter: "credits",
                  limit: estimated.balance,
                },
              ),
            )
          : AsyncResult.ok(estimated),
      ),
    spend: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "spend_credits",
          {
            tenant: organizationId,
            actions: actionsArg(input.actions),
            idempotency_key: input.idempotencyKey ?? null,
            source: input.source ?? null,
            metadata: input.metadata ?? null,
            actor: input.actor ?? null,
          },
          (value) => spendOf(value, "spend_credits"),
        ),
      ),
    grant: (input) =>
      fields.args(input.fields).andThen((checked) =>
        tenant().andThen((organizationId) => {
          const sent = {
            tenant: organizationId,
            item: {
              kind: input.kind ?? "top_up",
              amount: input.amount,
              ...optional("expiresAt", input.expiresAt?.toString()),
              ...optional("reason", input.reason),
              ...optional("referenceType", input.reference?.type),
              ...optional("referenceId", input.reference?.id),
              ...optional("requestKey", input.requestKey),
            },
            ...(checked === undefined ? {} : { fields: checked }),
          };

          return idempotentCall({
            claims: options.idempotency,
            key: input.idempotencyKey,
            scope: organizationId,
            name: "grant_credits",
            args: sent,
            run: () => service("grant_credits", sent, (value) => value),
            decode: (value) => value,
          }).andThen((value) => grantResult(value, "grant_credits"));
        }),
      ),
    adjust: ({ amount, reason, requestKey }) =>
      tenant().andThen((organizationId) =>
        service(
          "adjust_credits",
          {
            tenant: organizationId,
            amount,
            reason,
            request_key: requestKey ?? null,
          },
          (value) => value,
        ).andThen((value): AsyncResult<CreditAdjustResult<F>> => {
          const row = recordOf(value, "adjust_credits");

          return row["grant"] === undefined
            ? AsyncResult.ok({
                transaction: transactionOf(
                  row["transaction"],
                  "adjust_credits",
                ),
                balance: Number(row["balance"]),
              })
            : grantResult(value, "adjust_credits").map(
                (result): CreditAdjustResult<F> => result,
              );
        }),
      ),
    revoke: ({ grantId, reason }) =>
      service(
        "revoke_credit_grant",
        { grant_id: grantId, reason: reason ?? null },
        (value) => value,
      ).andThen((value) => grantResult(value, "revoke_credit_grant")),
    expireDue: ({ limit } = {}) =>
      service("expire_credits", { max_rows: limit ?? null }, Number),
    grants: ({ includeClosed } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_credit_grants",
          { tenant: organizationId, include_closed: includeClosed ?? false },
          (value) =>
            recordsOf(value, "list_credit_grants").map((row) =>
              grantOf(row, "list_credit_grants"),
            ),
        ).andThen((rows): AsyncResult<readonly CreditGrant<F>[]> =>
          fields.rows(rows),
        ),
      ),
    history: ({ limit, before } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_credit_transactions",
          {
            tenant: organizationId,
            max_rows: limit ?? null,
            before: before?.toString() ?? null,
          },
          (value) =>
            recordsOf(value, "list_credit_transactions").map((row) =>
              transactionOf(row, "list_credit_transactions"),
            ),
        ),
      ),
    setThreshold: (threshold, { expectedVersion } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "set_credit_threshold",
          {
            tenant: organizationId,
            threshold,
            expected_version: instantArg(expectedVersion) ?? null,
          },
          (value) => thresholdOf(value, "set_credit_threshold"),
        ),
      ),
    rates: () =>
      call("list_credit_rates", {}, (value) =>
        recordsOf(value, "list_credit_rates").map((row) =>
          rateOf(row, "list_credit_rates"),
        ),
      ),
    setRate: (input) => {
      const sent = {
        meter: input.meter,
        credits: input.credits,
        per: input.per ?? 1,
        unit: input.unit ?? null,
        label: input.label ?? null,
        expected_version: instantArg(input.expectedVersion) ?? null,
      };

      return idempotentCall({
        claims: options.idempotency,
        key: input.idempotencyKey,
        name: "set_credit_rate",
        args: sent,
        run: () => service("set_credit_rate", sent, (value) => value),
        decode: (value) => rateOf(value, "set_credit_rate"),
      });
    },
    deleteRate: (meter) =>
      service("delete_credit_rate", { meter }, (value) => value === true),
    allowances: ({ organizationId } = {}) =>
      service(
        "list_credit_allowances",
        { tenant: organizationId ?? null },
        (value) =>
          recordsOf(value, "list_credit_allowances").map((row) =>
            allowanceOf(row, "list_credit_allowances"),
          ),
      ),
    setAllowance: (input) => {
      const sent = {
        tenant: input.organizationId ?? null,
        plan: input.plan,
        amount: input.amount,
        period: input.period ?? "billing",
        expected_version: instantArg(input.expectedVersion) ?? null,
      };

      return idempotentCall({
        claims: options.idempotency,
        key: input.idempotencyKey,
        scope: input.organizationId,
        name: "set_credit_allowance",
        args: sent,
        run: () => service("set_credit_allowance", sent, (value) => value),
        decode: (value) => allowanceOf(value, "set_credit_allowance"),
      });
    },
    deleteAllowance: ({ organizationId, plan }) =>
      service(
        "delete_credit_allowance",
        { tenant: organizationId ?? null, plan },
        (value) => value === true,
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "credits",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
