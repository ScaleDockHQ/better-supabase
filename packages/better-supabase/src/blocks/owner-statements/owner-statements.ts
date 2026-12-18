import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { AsyncResult } from "../../core/result.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { blockCall } from "../shared.ts";

export interface OwnerStatementsOptions {
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly hooks?: BlockHooks<OwnerStatements>;
}

export interface OwnerAgreementInput {
  readonly tenant: string;
  readonly assetId: string;
  readonly ownerType: string;
  readonly ownerId: string;
  readonly feeBps: number;
  readonly period?: "monthly" | "quarterly" | "annual";
  readonly currency?: string;
}

export interface OwnerCostInput {
  readonly tenant: string;
  readonly assetId: string;
  readonly ownerType: string;
  readonly ownerId: string;
  readonly amount: number;
  readonly description: string;
  readonly occurredOn?: string;
  readonly currency?: string;
}

export interface OwnerStatements {
  setAgreement(input: OwnerAgreementInput): AsyncResult<unknown>;
  addCost(input: OwnerCostInput): AsyncResult<unknown>;
  run(input: {
    readonly tenant: string;
    readonly periodStart: string;
    readonly periodEnd: string;
  }): AsyncResult<unknown>;
  approve(statementId: string): AsyncResult<unknown>;
  pay(input: {
    readonly statementId: string;
    readonly idempotencyKey?: string;
  }): AsyncResult<unknown>;
}

/** Creates a typed client for the `owner-statements` block (R9). */
export function createOwnerStatements(
  options: OwnerStatementsOptions,
): OwnerStatements {
  const rpc = blockCall(options.transport, options.schema);

  const call = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<unknown> => rpc(fn, args, (v) => v);

  const client: OwnerStatements = {
    setAgreement: (input) =>
      call("set_owner_agreement", {
        tenant: input.tenant,
        asset_id: input.assetId,
        owner_type: input.ownerType,
        owner_id: input.ownerId,
        fee_bps: input.feeBps,
        period: input.period ?? "monthly",
        currency: input.currency ?? "EUR",
      }),
    addCost: (input) =>
      call("add_owner_cost", {
        tenant: input.tenant,
        asset_id: input.assetId,
        owner_type: input.ownerType,
        owner_id: input.ownerId,
        amount: input.amount,
        description: input.description,
        occurred_on: input.occurredOn ?? null,
        currency: input.currency ?? "EUR",
      }),
    run: (input) =>
      call("run_owner_statements", {
        tenant: input.tenant,
        period_start: input.periodStart,
        period_end: input.periodEnd,
      }),
    approve: (statementId) =>
      call("approve_owner_statement", { statement: statementId }),
    pay: (input) =>
      call("pay_owner_statement", {
        statement: input.statementId,
        idempotency_key: input.idempotencyKey ?? null,
      }),
  };

  return options.hooks ? withBlockHooks(client, options.hooks) : client;
}
