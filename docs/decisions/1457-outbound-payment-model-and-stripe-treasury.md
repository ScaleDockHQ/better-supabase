# 1457: Model outbound payments with payable kinds, routes and rails

- Status: proposed
- Date: 2026-12-18
- Summary: Propose an extensible outbound payment model in the banking block and an experimental Stripe Treasury for platforms rail adapter for review before implementation.

## Context

`better-supabase` 0.115.0 restricts payment batches in `packages/better-supabase/src/sql/modules/banking-batches.ts` to supplier purchase invoices paid by a SEPA `pain.001.001.09` file. `payment_batch_items.invoice_id` is a non-null foreign key to `invoices`, `create_payment_batch` reads `open_items_for_party(..., 'supplier')`, and there is no concept of a payment rail or per-purpose paying account.

Multi-tenant apps such as CentraKit pay money out for many purposes: supplier bills, employee expense reimbursements, customer credit-note refunds, POS refunds, salaries, shipping charges, commissions, owner statements and app-defined payables. Each purpose can leave from a different bank account, bank connection or payment provider.

In `packages/better-supabase/src/sql/modules/banking-matching.ts`, `match_bank_transaction` currently supports `invoice`, `accounting_entry`, `payment_batch` and, only when `expenses.reports` is installed, `expense_report`. Standalone expenses (`tables.reports: null`) have no direct match target, and unmatching an `expense_report` does not undo `reimburse_expense_report`. Incoming processor payouts from the `payments` block have no match target either.

This ADR is a design note for review. It defines the tables, SQL functions, TypeScript port, route rules, migration path and the Stripe Treasury for platforms mapping. No outbound code ships until CentraKit reviews this design.

## Decision

### 1. Payable kinds

Replace the invoice-only item reference with a polymorphic payable kind registry. Built-in kinds are `invoice`, `expense`, `customer_refund`, `pos_refund`, `payroll`, `shipping`, `commission` and `owner_statement`. Apps register additional kinds without editing the banking module.

Each kind declares six properties in SQL and TypeScript:

| Property                               | Role                                                                                                                                                                                                                                     |
| -------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `kind`                                 | Stable snake_case identifier (for example `invoice`, `expense`, `payroll`).                                                                                                                                                              |
| `list_open_fn`                         | Returns open, approved payables with `source_id`, `amount`, `currency`, `due_on`, `payee_type`, `payee_id`, `payee_name`, `payee_iban`, `payee_bic`, `remittance`, `legal_entity_id` and optional `original_payment_id`.                 |
| `verify_payee_fn`                      | Verifies that the supplied payee details belong to the payable's beneficiary (for `invoice`, checks `party_bank_accounts`; for `expense` or `payroll`, calls the app's employee IBAN verifier or accepts verified per-item payee input). |
| `settle_fn`                            | Runs when an item transitions to `paid` (allocates an invoice payment, calls `reimburse_expense`, records a credit-note refund or marks a pay run paid).                                                                                 |
| `undo_fn`                              | Runs when a paid item transitions to `returned` or a batch match is undone (unallocates payment, calls `reverse_expense_reimbursement`, reopens the refund or pay run).                                                                  |
| `sepa_category_purpose`                | ISO 20022 `CtgyPurp` code (`SUPP` for supplier bills, `SALA` for salaries, `INTC` or omitted when none applies).                                                                                                                         |
| `create_permission`, `read_permission` | Permission keys checked on batch creation and item reads. `payroll` requires `payroll.read` (not `banking.read`) to read batch items.                                                                                                    |

### 2. Table changes (DDL)

```sql
-- Tenant routes: maps a payable kind (and optional entity, currency, amount band)
-- to a rail and paying account.
create table if not exists better_supabase.payment_routes (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null,
  source_kind text not null, -- '*' for the tenant default route
  legal_entity_id uuid,
  currency char(3) check (currency is null or currency ~ '^[A-Z]{3}$'),
  min_amount bigint check (min_amount is null or min_amount >= 0),
  max_amount bigint check (max_amount is null or max_amount >= 0),
  rail text not null check (rail in ('sepa_file', 'psd2', 'stripe', 'provider_refund', 'manual')),
  bank_account_id uuid references better_supabase.bank_accounts (id) on delete restrict,
  bank_connection_id uuid references better_supabase.bank_connections (id) on delete restrict,
  payment_account_id uuid,
  priority integer not null default 100,
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists payment_routes_default_key
  on better_supabase.payment_routes (tenant_id)
  where is_default;

-- payment_batches gains rail, route snapshot, funding refs, category purpose,
-- batch booking flag, approval link and partial-settlement totals.
alter table better_supabase.payment_batches
  alter column bank_account_id drop not null,
  add column if not exists rail text not null default 'sepa_file',
  add column if not exists route_id uuid references better_supabase.payment_routes (id) on delete set null,
  add column if not exists route_snapshot jsonb not null default '{}'::jsonb,
  add column if not exists bank_connection_id uuid references better_supabase.bank_connections (id) on delete restrict,
  add column if not exists payment_account_id uuid,
  add column if not exists category_purpose text,
  add column if not exists batch_booking boolean not null default false,
  add column if not exists source_kinds text[] not null default array['invoice']::text[],
  add column if not exists approval_id uuid,
  add column if not exists provider_reference text,
  add column if not exists settled_total bigint not null default 0,
  add column if not exists failed_total bigint not null default 0,
  add column if not exists returned_total bigint not null default 0;

-- payment_batch_items replaces invoice_id with (source_type, source_id),
-- generalizes payee columns and tracks provider references and failure details.
alter table better_supabase.payment_batch_items
  add column if not exists source_type text not null default 'invoice',
  add column if not exists source_id uuid,
  add column if not exists payee_type text not null default 'party',
  add column if not exists payee_id uuid,
  add column if not exists provider_reference text,
  add column if not exists failure_code text,
  add column if not exists failure_reason text,
  add column if not exists settled_at timestamptz,
  add column if not exists returned_at timestamptz;

-- Backfill before dropping invoice_id:
-- update payment_batch_items set source_type = 'invoice', source_id = invoice_id, payee_id = party_id where source_id is null;
-- alter table payment_batch_items alter column source_id set not null, drop column invoice_id;

create unique index if not exists payment_batch_items_source_live_key
  on better_supabase.payment_batch_items (tenant_id, source_type, source_id)
  where status in ('open', 'posted');
```

Batch item statuses expand from `open`, `posted`, `paid`, `cancelled` to `open`, `posted`, `paid`, `failed`, `returned`, `cancelled`. Batch statuses expand to `draft`, `awaiting_approval`, `posted`, `partially_paid`, `reconciled`, `failed`, `cancelled`.

### 3. SQL function signatures

- `upsert_payment_route(tenant, input jsonb) returns jsonb`: creates or updates a route; enforces one `is_default` route per tenant and validates that `sepa_file` and `psd2` name a `bank_account_id` (and `bank_connection_id` for `psd2`), `stripe` names a `payment_account_id`, and `provider_refund` and `manual` require no bank account.
- `list_payment_routes(tenant) returns jsonb` and `resolve_payment_route(tenant, source_kind text, legal_entity_id uuid, currency text, amount bigint) returns jsonb`: deterministic match order is exact `source_kind` over `*`, matching `legal_entity_id` over null, matching `currency` over null, narrowest amount band, then lowest `priority`, then `is_default`.
- `create_payment_batch(tenant, input jsonb) returns jsonb`: accepts `items` (explicit `{ sourceType, sourceId, payee? }[]`) or `sourceKinds` with `dueBy`, optional `routeId` or `rail` override, `executionOn` and `reference`. Checks each kind's `create_permission`, enforces the refund-origin rule, verifies payees, resolves one route per batch, snapshots the route on the batch, sets `category_purpose = 'SALA'` and `batch_booking = true` for `payroll`, and opens a `draft` batch.
- `submit_payment_batch(batch_id uuid) returns jsonb`: when batch approval is configured or a tenant approval policy matches `subject_type = 'payment_batch'`, `action = 'release'`, with payload `{ total, currency, itemCount, sourceKinds, rail, legalEntityId }`, moves the batch to `awaiting_approval` and opens an approval request. Otherwise moves directly to `posted` (human-only).
- `payment_batch_approval_decided(batch_id uuid, approved boolean, note text, decided_by uuid) returns void`: service-only hook called by `approval_finalize`. Approved posts the batch; rejected returns it to `draft` with the note.
- `record_payment_batch_submission(batch_id uuid, submission jsonb) returns jsonb` and `apply_payment_rail_event(rail text, event jsonb) returns jsonb`: service-only functions that store per-item `provider_reference`, move items to `paid`, `failed`, `returned` or `cancelled`, call `settle_fn` or `undo_fn`, and update batch totals and status.
- `mark_payment_batch_item_paid(item_id uuid, reference text default null) returns jsonb`: human-only function for the `manual` rail.
- `list_payment_batch_items(batch_id uuid) returns jsonb`: checks each item's kind `read_permission` (so `payroll` items are visible only to holders of `payroll.read`, never via `banking.read`).

### 4. TypeScript `PaymentRail` port (`apiVersion: 1`)

```ts
export interface PaymentRailCapabilities {
  readonly currencies: readonly string[];
  readonly countries: readonly string[];
  readonly batch: boolean;
  readonly single: boolean;
  readonly instant: boolean;
  readonly payeeVerification: boolean;
}

export interface PaymentRailItemInput {
  readonly itemId: string;
  readonly sourceType: string;
  readonly sourceId: string;
  readonly amount: Money;
  readonly endToEndId: string;
  readonly remittance?: string;
  readonly categoryPurpose?: string;
  readonly payee: {
    readonly name: string;
    readonly iban?: string;
    readonly bic?: string;
    readonly recipientId?: string;
    readonly payoutMethodId?: string;
  };
  readonly originalPaymentReference?: string;
}

export interface PaymentRailSubmitResult {
  readonly batchReference?: string;
  readonly authorizationUrl?: string;
  readonly items: readonly {
    readonly itemId: string;
    readonly providerReference: string;
    readonly status: "posted" | "paid" | "failed";
    readonly failureCode?: string;
    readonly failureReason?: string;
  }[];
}

export interface PaymentRailEvent {
  readonly eventId: string;
  readonly itemId?: string;
  readonly providerReference: string;
  readonly status: "posted" | "paid" | "failed" | "returned" | "cancelled";
  readonly failureCode?: string;
  readonly failureReason?: string;
  readonly fee?: Money;
  readonly occurredAt: Temporal.Instant;
}

export interface PaymentRail {
  readonly apiVersion: 1;
  readonly name:
    | "sepa_file"
    | "psd2"
    | "stripe"
    | "provider_refund"
    | "manual"
    | (string & {});
  readonly capabilities: PaymentRailCapabilities;
  submit(
    input: {
      readonly organizationId: string;
      readonly batchId: string;
      readonly executionOn: string;
      readonly batchBooking: boolean;
      readonly funding: {
        readonly bankAccountId?: string;
        readonly connection?: BankProviderConnection;
        readonly paymentAccountReference?: string;
        readonly financialAccountId?: string;
      };
      readonly items: readonly PaymentRailItemInput[];
    },
    options?: { readonly idempotencyKey: string },
  ): AsyncResult<PaymentRailSubmitResult>;
  status?(input: {
    readonly organizationId: string;
    readonly batchReference?: string;
    readonly providerReferences: readonly string[];
  }): AsyncResult<readonly PaymentRailEvent[]>;
  cancel?(
    input: {
      readonly organizationId: string;
      readonly providerReference: string;
    },
    options?: { readonly idempotencyKey: string },
  ): AsyncResult<{ readonly cancelled: boolean }>;
}
```

### 5. Refund-origin rule

Before route resolution runs for `customer_refund` or `pos_refund`, `create_payment_batch` inspects the payable's `original_payment_id` (from the `payments` block). If the original payment was collected through a payment provider, the item is forced onto the `provider_refund` rail targeting that original payment, and any caller override to a bank rail or arbitrary IBAN is rejected with `PAYMENT_REFUND_ORIGIN_MISMATCH`. Only refunds of money received by bank transfer or cash may route to a bank rail or `manual`.

### 6. Reconciliation and direct matching

- Matching a bank transaction to a `payment_batch` settles every `posted` item (or, on partial settlement, the subset whose total equals the bank line) through each item's `settle_fn`. Unmatching calls `undo_fn` for every settled item in that match.
- Direct matching in `match_bank_transaction` keeps `expense_report` conditional on `expenses.reports` being installed, fixes unmatch to reverse reimbursement when an undo function exists, adds direct matching for standalone `expense` (calling `reimburse_expense` on match and `reverse_expense_reimbursement` on unmatch), and adds `payment_payout` as a match target so incoming Stripe payouts stored in `payments` reconcile to their bank statement line.

### 7. Migration of existing batches

1. Add the new columns to `payment_batches` and `payment_batch_items` with defaults (`rail = 'sepa_file'`, `source_type = 'invoice'`, `payee_type = 'party'`, `source_kinds = array['invoice']`).
2. Backfill `payment_batch_items.source_id = invoice_id` and `payee_id = party_id`.
3. Backfill `settled_total = total` on `reconciled` batches.
4. Create `payment_batch_items_source_live_key` and drop the old `invoice_id` unique index and column.
5. Existing `draft`, `posted`, `reconciled` and `cancelled` batches keep their `id`, `reference`, `message_id`, `end_to_end_id`, status history and `bank_matches` rows without re-exporting or resubmitting.

### 8. Answers to the design questions

1. **PSD2 payment initiation providers and consent**: Ponto Connect (Ibanity, BE/NL/EU, single and bulk SEPA EUR up to 1,000 items) and Tink (EU, single and bulk up to 100 items) both fit the `bank_connections` model by storing provider tokens in a `CredentialProvider` referenced by `credential_ref`. An AIS (Account Information Services) consent for statement feeds cannot initiate payments under PSD2. Payment Initiation Services (PIS) requires a separate PIS scope or onboarding (Ponto requires Isabel verification and payment activation) and Strong Customer Authentication (SCA) per payment or per bulk instruction. The `PaymentRailSubmitResult.authorizationUrl` field carries the provider's signing redirect URL, and the batch stays in `posted` (awaiting bank signature) until signing completes.
2. **Mixed kinds in one batch**: Allowed when every item resolves to the same route, paying account, rail, currency and privacy boundary. A `payroll` item never mixes with non-payroll items: payroll forces `SALA`, `batch_booking = true` and `payroll.read` access isolation, so `create_payment_batch` rejects mixing `payroll` with any other kind (`PAYMENT_BATCH_KIND_MIX_FORBIDDEN`).
3. **Partial payment when some items fail or return**: Each item has its own lifecycle (`open`, `posted`, `paid`, `failed`, `returned`, `cancelled`). When a rail fails or returns some items while others settle, the batch moves to `partially_paid` with `settled_total`, `failed_total` and `returned_total` updated. Failed or returned items are no longer in `('open', 'posted')`, so the unique live-item index frees their `(source_type, source_id)` for inclusion in a new retry batch while keeping full failure history on the original batch. A bank line matching `settled_total` reconciles the settled items without blocking on the failed ones.
4. **Route changes and open batches**: Each batch snapshots its resolved route (`route_snapshot`, `rail`, paying account) at creation. Editing or deleting a `payment_routes` row affects only new batches. Moving items in an open `draft` batch to a new route requires explicitly cancelling or rebuilding the batch, which re-runs payee verification and resets any approval.
5. **Licences and agreements per rail**:

| Rail              | What the provider carries                                                                 | What the app / tenant holds                                                                                                                                                            |
| ----------------- | ----------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `sepa_file`       | Tenant's bank executes the uploaded `pain.001` file under its banking licence.            | Tenant holds a corporate bank account and SEPA Credit Transfer agreement; app needs no financial licence.                                                                              |
| `psd2`            | Aggregator (Ponto / Tink) holds the EU PISP licence and bank connectivity.                | App holds a partner agreement with the aggregator (for example Ponto Connect partner + Isabel verification); tenant authorizes each bank connection and signs each batch via SCA.      |
| `stripe`          | Stripe and its partner banks hold the e-money / banking licences and Treasury compliance. | App holds a Stripe Connect platform agreement with Treasury for platforms preview access; tenant completes `money_manager` KYC/KYB onboarding; payees complete `recipient` onboarding. |
| `provider_refund` | PSP (Stripe, etc.) executes the refund under its acquiring / payment licence.             | Standard PSP merchant / Connect agreement.                                                                                                                                             |
| `manual`          | None.                                                                                     | None; app records the external payment reference only.                                                                                                                                 |

### 9. Stripe Treasury for platforms adapter (experimental opt-in)

The Stripe outbound rail implements `PaymentRail` as an opt-in, experimental subpath (`better-supabase/blocks/banking/stripe` or `stripeOutboundRail`). Neither the `PaymentRail` port nor the `sepa_file` rail imports or depends on it.

- **Availability and version pin**: Verified against `docs.stripe.com` on 2026-12-18. Treasury for platforms is in public preview in GB and private preview in NL, DE, BE, FR, most other EU countries, US, CA and AU (access through Stripe sales). The adapter pins its preview header in one exported constant (`STRIPE_TREASURY_PREVIEW_VERSION = "2026-12-16.preview"`), isolated from the app's GA `apiVersion` (`2026-11-18.endive` or `2026-12-16.endive`).
- **Account and context model**:
  - The paying organization has the `money_manager` configuration on its Accounts v2 account (`acct_...`), with `outbound_payments.bank_accounts` and `business_storage.outbound.<currency>` capabilities active.
  - Each payee is an Accounts v2 Account with the `recipient` configuration, created and onboarded with `Stripe-Context: {{CONNECTED_ACCOUNT_ID}}`.
  - Each payee bank account is a `PayoutMethod` created through `POST /v2/money_management/outbound_setup_intents` with `Stripe-Context: {{CONNECTED_ACCOUNT_ID}}/{{RECIPIENT_ACCOUNT_ID}}`.
- **Submission**: One `POST /v2/money_management/outbound_payments` call per batch item with `Stripe-Context: {{CONNECTED_ACCOUNT_ID}}`, `Stripe-Version: 2026-12-16.preview`, `from: { financial_account, currency }`, `to: { recipient, payout_method, currency }`, `amount: { value, currency }`, and idempotency key `outbound-item:<item_id>:<attempt>`.
- **Events and status mapping**: Thin events (`v2.core.event`) are verified with the thin destination secret, then the `OutboundPayment` is retrieved and mapped:
  - `v2.money_management.outbound_payment.created`, `.under_review` and `.updated` map to `posted`.
  - `v2.money_management.outbound_payment.posted` maps to `paid` (runs kind `settle_fn`).
  - `v2.money_management.outbound_payment.failed` maps to `failed` (funds voided back to financial account; no `undo_fn` needed because the item was never settled).
  - `v2.money_management.outbound_payment.canceled` maps to `cancelled`.
  - `v2.money_management.outbound_payment.returned` maps to `returned` (funds return via a second posted transaction; runs kind `undo_fn`).
- **Funding and fees**: The tenant's `FinancialAccount` is funded either from its Stripe payments balance (via `OutboundTransfer` / internal balance transfer) or from an external bank transfer to a provisioned `FinancialAddress` (EU IBAN, GB sort code or US routing number). Fees reported on the `OutboundPayment` are recorded on the item event for ledger posting.
- **Explicit non-fits**: Connect payouts (pay only the organization's own bank account), v1 transfers (connected accounts only), Financial Connections (read-only), Payout Intents (US/UK private preview; could be added later when EU GA ships), prebuilt embedded finance components (`bills`, `recipients_list`, US-only private preview), and refunds of Stripe-collected payments (must remain refunds on the original `PaymentIntent` in the `payments` block).
- **What the app must provide**:
  1. `money_manager` capability request and KYC/KYB onboarding step for the tenant's v2 Account.
  2. `recipient` v2 Account creation, onboarding and `OutboundSetupIntent` flow for each payee.
  3. Thin webhook destination subscribed to `v2.money_management.outbound_payment.*` (and `v2.core.account[configuration.money_manager].capability_status_updated`).
  4. Restricted key permissions: `v2_account_read`, `v2_account_merchant_write` (or recipient write), plus Money Management / Treasury financial account, outbound setup intent and outbound payment write permissions.

### 10. Phased rollout

1. **Review gate**: CentraKit reviews this ADR before any banking outbound code is written.
2. **Phase 1**: Implement the generalized payable model, routes, batch approval, `sepa_file`, `provider_refund` and `manual` rails, and the `invoice`, `expense` and `customer_refund` kinds, plus pgTAP tests covering a mixed batch of a bill, an expense and a customer refund on `sepa_file`.
3. **Phase 2**: Implement `pos_refund`, `payroll`, `shipping`, `commission`, `owner_statement`, the `psd2` rail adapters (Ponto Connect / Tink) and the experimental `stripe` Treasury rail adapter independently.

## Alternatives considered

- **Keep separate batch tables per block**: Rejected because multi-purpose organizations need one approval queue, one bank reconciliation flow and one route table across bills, expenses and refunds.
- **Use Stripe v1 Treasury or Connect payouts for supplier bills**: Rejected because Stripe deprecates v1 Treasury for new work and Connect payouts only pay the connected account's own bank account.
- **Implement outbound payments in the same release as purchase invoice approvals**: Rejected because CentraKit asked to review the outbound model before implementation.

## Consequences

- CentraKit can review exact DDL, function signatures, port types and Stripe Treasury constraints before Phase 1 begins.
- Existing `payment_batches` and `payment_batch_items` stay untouched in this release, avoiding premature schema churn.
- When Phase 1 lands, `payment_batch_items.invoice_id` will be replaced by `(source_type, source_id)` with a clean backfill migration.
