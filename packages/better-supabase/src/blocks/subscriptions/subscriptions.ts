import type {
  PaymentProviderV2,
  PaymentProviderV3,
  RetrySchedule,
  SavedCharge,
} from "../../commerce/payments.ts";
import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  Subscription,
  SubscriptionChargeDue,
  SubscriptionChargeError,
  SubscriptionCollectOutcome,
  SubscriptionPaymentOutcome,
  SubscriptionPeriod,
  Subscriptions,
  SubscriptionsOptions,
} from "./types.ts";

import {
  paymentProviderOf,
  retryAfter,
  supportsSavedMethods,
} from "../../commerce/payments.ts";
import { blockFields } from "../../core/block-fields.ts";
import { plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import { amountText, moneyOf } from "../money-codec.ts";
import { applyTemporal, blockCall, recordsOf, textOf } from "../shared.ts";
import { subscriptionListSurface } from "./lists.ts";
import {
  changeOf,
  dateText,
  dueOf,
  entryOf,
  lineOf,
  metricsOf,
  optional,
  periodOf,
  planOf,
  runOf,
  subscriptionOf,
} from "./rows.ts";

const DEFAULT_RETRY: RetrySchedule = { afterDays: [3, 5, 7] };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const failure = (hint: string, message: string): DbError =>
  dbError("invalid_input", message, { hint });

const failureOf = (message: string, error: DbError): DbError => ({
  ...error,
  message: `${message}: ${error.message}`,
});

/** The `subscriptions` SQL module as typed calls. */
export function createSubscriptions<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: SubscriptionsOptions<S>): Subscriptions<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);

  const payments = options.payments
    ? paymentProviderOf(options.payments)
    : undefined;

  const retry = options.retry ?? DEFAULT_RETRY;
  const logger = options.logger ?? console;

  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "subscription fields",
  );

  const subscription =
    (fn: string) =>
    (value: unknown): Subscription =>
      subscriptionOf(value, fn);

  const subscriptions = entityList({
    entity: "subscription",
    surface: subscriptionListSurface,
    call,
    tenant,
    fn: "list_subscriptions",
    rowOf: subscriptionOf,
  });

  const saved = (): Result<PaymentProviderV2 | PaymentProviderV3> => {
    if (!payments) {
      return err(
        failure("SUBSCRIPTIONS_NO_PAYMENTS", "this needs a payments provider"),
      );
    }

    if (!supportsSavedMethods(payments)) {
      return err(
        failure(
          "SUBSCRIPTIONS_NO_SAVED_METHODS",
          `${payments.name} does not take saved methods or mandates; use a provider with apiVersion 2`,
        ),
      );
    }

    return ok(payments);
  };

  const recordCharge = (
    periodId: string,
    outcome: Readonly<Record<string, unknown>>,
  ): AsyncResult<SubscriptionPeriod> =>
    service(
      "record_subscription_charge",
      { period_id: periodId, outcome },
      (value) => periodOf(value, "record_subscription_charge"),
    );

  const notify = async (failed: SubscriptionChargeError): Promise<void> => {
    if (!options.onChargeFailed) {
      return;
    }

    try {
      await options.onChargeFailed(failed);
    } catch (error) {
      logger.error("subscriptions onChargeFailed threw", { error });
    }
  };

  const charge = async (
    provider: PaymentProviderV2 | PaymentProviderV3,
    due: SubscriptionChargeDue,
  ): Promise<SubscriptionCollectOutcome> => {
    if (due.customerRef === undefined) {
      return {
        kind: "skipped",
        due,
        reason: "the subscription has no customer at the payments provider",
      };
    }

    const now = temporal().Now.instant();

    const charged = await provider.chargeSavedMethod(
      {
        amount: due.amount,
        reference: due.periodId,
        customer: due.customerRef,
        ...optional("paymentMethod", due.paymentMethodRef),
        description: `${due.title} ${due.periodStart.toString()} to ${due.periodEnd.toString()}`,
        metadata: {
          subscriptionId: due.subscriptionId,
          periodId: due.periodId,
          invoiceId: due.invoiceId,
        },
        attempt: due.attempt,
        retry,
        now,
      },
      { idempotencyKey: `subscription:${due.periodId}:${due.attempt}` },
    );

    if (!charged.ok) {
      return { kind: "error", due, error: charged.error };
    }

    const result: SavedCharge = charged.data;

    if (result.failure !== undefined) {
      const next =
        result.nextAttemptAt ??
        retryAfter(result.failure, due.attempt, retry, now);

      const recorded = await recordCharge(due.periodId, {
        status: "failed",
        failure: {
          reason: result.failure.reason,
          retryable: result.failure.retryable,
          ...optional("message", result.failure.message),
        },
        ...optional("nextAttemptAt", next?.toString()),
      });

      if (!recorded.ok) {
        return { kind: "error", due, error: recorded.error };
      }

      await notify({
        subscriptionId: due.subscriptionId,
        periodId: due.periodId,
        invoiceId: due.invoiceId,
        attempt: due.attempt,
        failure: result.failure,
        nextAttemptAt: next ?? null,
      });

      return {
        kind: "failed",
        due,
        period: recorded.data,
        failure: result.failure,
        ...optional("nextAttemptAt", next),
      };
    }

    if (result.payment.status !== "succeeded") {
      return { kind: "pending", due };
    }

    const recorded = await recordCharge(due.periodId, {
      status: "succeeded",
      paymentId: result.payment.id,
      amount: amountText(result.payment.captured),
    });

    return recorded.ok
      ? { kind: "charged", due, period: recorded.data }
      : { kind: "error", due, error: recorded.error };
  };

  const dueCharges: Subscriptions<F>["dueCharges"] = (due = {}) =>
    tenant().andThen((organizationId) =>
      service(
        "list_subscription_charges_due",
        {
          tenant: organizationId,
          as_of: due.asOf?.toString() ?? null,
          max_rows: due.maxRows ?? null,
        },
        (value) => recordsOf(value, "list_subscription_charges_due").map(dueOf),
      ),
    );

  const handlePaymentEvent: Subscriptions<F>["handlePaymentEvent"] = (event) =>
    AsyncResult.from(async (): Promise<Result<SubscriptionPaymentOutcome>> => {
      const ignored = (reason: string): SubscriptionPaymentOutcome => ({
        event: event.id,
        kind: "ignored",
        reason,
      });

      if (event.reference === undefined || !UUID.test(event.reference)) {
        return ok(ignored("the event carries no subscription period"));
      }

      const outcome =
        event.type === "payment.succeeded"
          ? {
              status: "succeeded",
              paymentId: event.paymentId,
              ...optional(
                "amount",
                event.amount === undefined
                  ? undefined
                  : amountText(event.amount),
              ),
            }
          : event.type === "payment.failed"
            ? {
                status: "failed",
                failure: {
                  reason: event.failure?.reason ?? "other",
                  retryable: event.failure?.retryable ?? false,
                  ...optional("message", event.failure?.message),
                },
              }
            : event.type === "payment.reversed"
              ? {
                  status: "reversed",
                  reason: event.reversal?.reason ?? "other",
                }
              : undefined;

      if (outcome === undefined) {
        return ok(ignored(`${event.type} needs no change`));
      }

      const recorded = await recordCharge(event.reference, outcome);

      if (!recorded.ok) {
        return recorded.error.kind === "not_found"
          ? ok(ignored("the period is unknown"))
          : recorded;
      }

      return ok({ event: event.id, kind: "recorded", period: recorded.data });
    });

  const client: Subscriptions<F> = {
    savePlan: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          item: {
            ...optional("id", input.id),
            ...optional("expectedVersion", input.expectedVersion?.toString()),
            code: input.code,
            name: input.name,
            ...optional("description", input.description),
            price: amountText(input.price),
            currency: input.price.currency,
            ...optional("intervalUnit", input.intervalUnit),
            ...optional("intervalCount", input.intervalCount),
            ...optional("billingMode", input.billingMode),
            ...optional("alignToPeriodStart", input.alignToPeriodStart),
            ...optional("graceDays", input.graceDays),
            ...optional("closeAfterDays", input.closeAfterDays),
            ...optional("termsDays", input.termsDays),
            ...optional("active", input.active),
            ...optional("metadata", input.metadata),
          },
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "save_subscription_plan",
          args: sent,
          run: () => call("save_subscription_plan", sent, (value) => value),
          decode: (value) => planOf(value, "save_subscription_plan"),
        });
      }),
    setPlanPrice: (input) =>
      call(
        "set_subscription_plan_price",
        {
          plan_id: input.planId,
          pricelist: input.pricelist ?? "",
          currency: input.price.currency,
          price: amountText(input.price),
        },
        (value) => planOf(value, "set_subscription_plan_price"),
      ),
    plans: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_subscription_plans",
          {
            tenant: organizationId,
            include_inactive: list.includeInactive ?? false,
          },
          (value) =>
            recordsOf(value, "list_subscription_plans").map((row) =>
              planOf(row, "list_subscription_plans"),
            ),
        ),
      ),
    create: (input) =>
      fields.args(input.fields).andThen((checked) =>
        tenant().andThen((organizationId) => {
          const sent = {
            tenant: organizationId,
            plan_id: input.planId,
            party_type: input.party.type,
            party_id: input.party.id,
            options: {
              ...optional("partyRole", input.partyRole),
              ...optional("title", input.title),
              ...optional("startDate", input.startDate?.toString()),
              ...optional("endDate", input.endDate?.toString()),
              ...optional("currency", input.currency),
              ...optional("pricelist", input.pricelist),
              ...optional("quantity", input.quantity),
              ...optional(
                "addons",
                input.addons?.map((addon) => ({
                  description: addon.description,
                  quantity: addon.quantity ?? 1,
                  unitPrice: amountText(addon.unitPrice),
                })),
              ),
              ...optional("autopay", input.autopay),
              ...optional("customerRef", input.customerRef),
              ...optional("paymentMethodRef", input.paymentMethodRef),
              ...optional("mandateRef", input.mandateRef),
              ...optional("metadata", input.metadata),
            },
            ...(checked === undefined ? {} : { fields: checked }),
          };

          return idempotentCall({
            claims: options.idempotency,
            key: input.idempotencyKey,
            scope: organizationId,
            name: "create_subscription",
            args: sent,
            run: () => call("create_subscription", sent, (value) => value),
            decode: subscription("create_subscription"),
          }).andThen(fields.row);
        }),
      ),
    activate: ({ subscriptionId, on }) =>
      call(
        "activate_subscription",
        { subscription_id: subscriptionId, on_date: dateText(on) },
        subscription("activate_subscription"),
      ).andThen(fields.row),
    pause: ({ subscriptionId, resumeOn, reason }) =>
      call(
        "pause_subscription",
        {
          subscription_id: subscriptionId,
          resume_on: dateText(resumeOn),
          reason: reason ?? null,
        },
        subscription("pause_subscription"),
      ).andThen(fields.row),
    resume: ({ subscriptionId, on }) =>
      call(
        "resume_subscription",
        { subscription_id: subscriptionId, on_date: dateText(on) },
        subscription("resume_subscription"),
      ).andThen(fields.row),
    terminate: ({ subscriptionId, endDate, reason }) =>
      call(
        "terminate_subscription",
        {
          subscription_id: subscriptionId,
          end_date: endDate.toString(),
          reason: reason ?? null,
        },
        subscription("terminate_subscription"),
      ).andThen(fields.row),
    cancelTermination: (subscriptionId) =>
      call(
        "cancel_subscription_termination",
        { subscription_id: subscriptionId },
        subscription("cancel_subscription_termination"),
      ).andThen(fields.row),
    close: ({ subscriptionId, reason, force }) =>
      call(
        "close_subscription",
        {
          subscription_id: subscriptionId,
          reason: reason ?? null,
          force: force ?? false,
        },
        subscription("close_subscription"),
      ).andThen(fields.row),
    renew: ({ subscriptionId, endDate, reprice }) =>
      call(
        "renew_subscription",
        {
          subscription_id: subscriptionId,
          options: {
            ...optional("endDate", endDate?.toString()),
            ...optional("reprice", reprice),
          },
        },
        subscription("renew_subscription"),
      ).andThen(fields.row),
    change: ({ subscriptionId, change }) => {
      const { effectiveOn, ...rest } = change;

      const payload: Record<string, unknown> = { ...rest };

      const price = "unitPrice" in rest ? rest.unitPrice : undefined;

      if (price) {
        payload["unitPrice"] = amountText(price);
      }

      return call(
        "change_subscription",
        {
          subscription_id: subscriptionId,
          change: { ...payload, effectiveOn: effectiveOn.toString() },
        },
        (value) => changeOf(value, "change_subscription"),
      );
    },
    upsell: ({ subscriptionId, line, on }) =>
      call(
        "upsell_subscription",
        {
          subscription_id: subscriptionId,
          line: {
            description: line.description,
            quantity: line.quantity ?? 1,
            unitPrice: amountText(line.unitPrice),
          },
          on_date: dateText(on),
        },
        (value) => changeOf(value, "upsell_subscription"),
      ),
    clearException: (subscriptionId) =>
      call(
        "clear_subscription_exception",
        { subscription_id: subscriptionId },
        subscription("clear_subscription_exception"),
      ).andThen(fields.row),
    setPayment: ({ subscriptionId, payment }) =>
      call(
        "set_subscription_payment",
        {
          subscription_id: subscriptionId,
          payment: {
            ...optional("autopay", payment.autopay),
            ...optional("customerRef", payment.customerRef),
            ...optional("paymentMethodRef", payment.paymentMethodRef),
            ...optional("mandateRef", payment.mandateRef),
          },
        },
        subscription("set_subscription_payment"),
      ).andThen(fields.row),
    createMandate: ({ subscriptionId, mandate, autopay }) =>
      AsyncResult.from(async () => {
        const provider = saved();

        if (!provider.ok) {
          return provider;
        }

        const created = await provider.data.createMandate(mandate, {
          idempotencyKey: `subscription-mandate:${subscriptionId}`,
        });

        if (!created.ok) {
          return created;
        }

        const stored = await client.setPayment({
          subscriptionId,
          payment: {
            autopay: autopay ?? true,
            customerRef: created.data.customer,
            paymentMethodRef: created.data.paymentMethodId,
            mandateRef: created.data.reference,
          },
        });

        return stored.ok
          ? ok({ mandate: created.data, subscription: stored.data })
          : err(
              failureOf("the mandate was created but not saved", stored.error),
            );
      }),
    paymentMethods: (customer) =>
      AsyncResult.from(async () => {
        const provider = saved();

        return provider.ok
          ? provider.data.listPaymentMethods(customer)
          : provider;
      }),
    setDefaultMethod: ({ customer, paymentMethod }) =>
      AsyncResult.from(async () => {
        const provider = saved();

        return provider.ok
          ? provider.data.setDefaultMethod(customer, paymentMethod)
          : provider;
      }),
    bill: (run = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "run_subscription_billing",
          {
            tenant: organizationId,
            as_of: dateText(run.asOf),
            pro_forma: run.proForma ?? false,
            only_subscription: run.subscriptionId ?? null,
            issue: run.issue ?? null,
          },
          runOf,
        ),
      ),
    dueCharges,
    collect: (due = {}) =>
      AsyncResult.from(
        async (): Promise<Result<readonly SubscriptionCollectOutcome[]>> => {
          const provider = saved();

          if (!provider.ok) {
            return provider;
          }

          const waiting = await dueCharges(due);

          if (!waiting.ok) {
            return waiting;
          }

          const outcomes: SubscriptionCollectOutcome[] = [];

          for (const item of waiting.data) {
            outcomes.push(await charge(provider.data, item));
          }

          return ok(outcomes);
        },
      ),
    handlePaymentEvent,
    closeOverdue: ({ asOf } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "close_overdue_subscriptions",
          { tenant: organizationId, as_of: dateText(asOf) },
          (value) => {
            if (!Array.isArray(value)) {
              throw new TypeError(
                "close_overdue_subscriptions returned something other than a list",
              );
            }

            return value.map(textOf);
          },
        ),
      ),
    schedule: ({ subscriptionId, periods }) =>
      call(
        "preview_subscription_schedule",
        { subscription_id: subscriptionId, periods: periods ?? null },
        (value) =>
          recordsOf(value, "preview_subscription_schedule").map((row) => ({
            periodNo: Number(row["periodNo"]),
            periodStart: plainDateOf(row["periodStart"]),
            periodEnd: plainDateOf(row["periodEnd"]),
            invoiceOn: plainDateOf(row["invoiceOn"]),
            amount: moneyOf(row["amount"], row["currency"], "amount"),
          })),
      ),
    metrics: ({ asOf } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "subscription_metrics",
          { tenant: organizationId, as_of: dateText(asOf) },
          metricsOf,
        ),
      ),
    get: (subscriptionId) =>
      call(
        "get_subscription",
        { subscription_id: subscriptionId },
        subscription("get_subscription"),
      ).andThen(fields.row),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_subscriptions",
          {
            tenant: organizationId,
            filters: {
              ...optional("status", list.status),
              ...optional("planId", list.planId),
              ...(list.party === undefined
                ? {}
                : { partyType: list.party.type, partyId: list.party.id }),
              ...optional("inException", list.inException),
              ...optional("search", list.search),
              ...optional("limit", list.pageSize),
            },
          },
          (value) =>
            recordsOf(value, "list_subscriptions").map(
              subscription("list_subscriptions"),
            ),
        ).andThen(fields.rows),
      ),
    subscriptionPage: (page = {}) =>
      subscriptions
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    subscriptionFacets: subscriptions.facets,
    subscriptionCount: subscriptions.count,
    lines: (subscriptionId) =>
      call(
        "list_subscription_lines",
        { subscription_id: subscriptionId },
        (value) =>
          recordsOf(value, "list_subscription_lines").map((row) =>
            lineOf(row, "list_subscription_lines"),
          ),
      ),
    periods: (subscriptionId) =>
      call(
        "list_subscription_periods",
        { subscription_id: subscriptionId },
        (value) =>
          recordsOf(value, "list_subscription_periods").map((row) =>
            periodOf(row, "list_subscription_periods"),
          ),
      ),
    events: (subscriptionId) =>
      call(
        "list_subscription_events",
        { subscription_id: subscriptionId },
        (value) =>
          recordsOf(value, "list_subscription_events").map((row) =>
            entryOf(row, "list_subscription_events"),
          ),
      ),
    changes: (subscriptionId) =>
      call(
        "list_subscription_changes",
        { subscription_id: subscriptionId },
        (value) =>
          recordsOf(value, "list_subscription_changes").map((row) =>
            changeOf(row, "list_subscription_changes"),
          ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "subscriptions",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
