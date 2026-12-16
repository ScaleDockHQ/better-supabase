import type { BankingEvents } from "../../blocks/banking/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import {
  accountingContributions,
  accountingSourcesSql,
} from "../accounting-sources-sql.ts";
import { statusEvent } from "../machines.ts";
import { schemaPreamble } from "../shared.ts";
import { bankingAccountingSources } from "./banking-accounting.ts";
import {
  BATCH_ITEMS_TABLE,
  BATCHES_TABLE,
  batchContract,
  batchFunctions,
  batchTablesSql,
} from "./banking-batches.ts";
import {
  bankingConnectionFunctions,
  bankingConnectionTables,
} from "./banking-connections.ts";
import { bankingFunctions } from "./banking-functions.ts";
import { BANKING_MACHINES } from "./banking-machines.ts";
import { bankingMatching } from "./banking-matching.ts";
import { bankingPay } from "./banking-pay.ts";
import { BANK_READS, bankingReads } from "./banking-reads.ts";
import { bankingReconcile } from "./banking-reconcile.ts";
import { linked } from "./banking-sql.ts";
import { bankingTables } from "./banking-tables.ts";

const BATCH = [
  "organizationId",
  "id",
  "accountId",
  "total",
  "currency",
  "itemCount",
  "status",
] as const;

const TRANSACTION = [
  "organizationId",
  "id",
  "accountId",
  "amount",
  "currency",
  "status",
] as const;

const EVENTS: BlockSqlEvents<BankingEvents> = {
  "bank_statement.imported": {
    subject: "bank-statements",
    payload: ["organizationId", "id", "accountId", "reference", "imported"],
  },
  "bank_transaction.matched": {
    subject: "bank-transactions",
    payload: [...TRANSACTION, "matches", "ruleId"],
  },
  "bank_transaction.unmatched": {
    subject: "bank-transactions",
    payload: TRANSACTION,
  },
  "bank_connection.renewal_requested": {
    subject: "bank-connections",
    payload: [
      "organizationId",
      "id",
      "accountId",
      "provider",
      "consentExpiresAt",
      "expired",
    ],
  },
  "payment_batch.created": { subject: "payment-batches", payload: BATCH },
  "payment_batch.posted": { subject: "payment-batches", payload: BATCH },
  "payment_batch.cancelled": { subject: "payment-batches", payload: BATCH },
  "payment_batch.status_changed": statusEvent("payment-batches"),
  "payment_batch_item.status_changed": statusEvent("payment-batch-items"),
  "bank_transaction.status_changed": statusEvent("bank-transactions"),
};

const NAMES: BlockSqlNames = {
  reads: BANK_READS,
  entities: {
    bank_transaction: {
      table: "transactions",
      singular: "bank_transaction",
      primary: true,
    },
    bank_account: {
      table: "accounts",
      singular: "bank_account",
      subject: {
        title: "name",
        deletedAt: "archivedAt",
        permissions: { read: "read", write: "manage" },
      },
    },
    bank_statement: { table: "statements", singular: "bank_statement" },
    bank_match: { table: "matches", singular: "bank_match" },
    bank_rule: { table: "rules", singular: "bank_rule" },
    bank_connection: { table: "connections", singular: "bank_connection" },
  },
  events: EVENTS,
  hooks: [
    "after_bank_statement_import",
    "before_bank_transaction_match",
    "after_bank_transaction_match",
  ],
  options: ["primary", "optionalCurrency"],
  tables: {
    accounts: {
      name: "bank_accounts",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        iban: "iban",
        bic: "bic",
        currency: "currency",
        holder: "holder",
        isPrimary: "is_primary",
        position: "position",
        journal: "journal_id",
        archivedAt: "archived_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    rules: {
      name: "bank_rules",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        conditions: "conditions",
        account: "account_id",
        party: "party_id",
        dimensions: "dimensions",
        priority: "priority",
        active: "active",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    statements: {
      name: "bank_statements",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        account: "account_id",
        reference: "reference",
        fromOn: "from_on",
        untilOn: "until_on",
        openingBalance: "opening_balance",
        closingBalance: "closing_balance",
        format: "format",
        attachment: "attachment_id",
        importedBy: "imported_by",
        createdAt: "created_at",
      },
    },
    transactions: {
      name: "bank_transactions",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        account: "account_id",
        statement: "statement_id",
        bookedOn: "booked_on",
        valueOn: "value_on",
        amount: "amount",
        currency: "currency",
        counterpartyName: "counterparty_name",
        counterpartyIban: "counterparty_iban",
        remittance: "remittance",
        structuredReference: "structured_reference",
        endToEndId: "end_to_end_id",
        externalId: "external_id",
        status: "status",
        rule: "rule_id",
        matchedAt: "matched_at",
        matchedBy: "matched_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    matches: {
      name: "bank_matches",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        transaction: "transaction_id",
        targetType: "target_type",
        targetId: "target_id",
        amount: "amount",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    connections: {
      name: "bank_connections",
      app: {},
      lifecycle: {
        tenant: "tenant",
        export: true,
        credentials: ["credentialRef"],
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        account: "account_id",
        provider: "provider",
        providerRef: "provider_ref",
        credentialRef: "credential_ref",
        consentExpiresAt: "consent_expires_at",
        renewalNotifiedAt: "renewal_notified_at",
        cursor: "cursor",
        lastSyncedAt: "last_synced_at",
        status: "status",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    batches: BATCHES_TABLE,
    batchItems: BATCH_ITEMS_TABLE,
  },
};

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.
${bankingTables(ctx)}
${batchTablesSql(ctx)}
${bankingConnectionTables(ctx)}
${bankingFunctions(ctx)}
${bankingConnectionFunctions(ctx)}
${batchFunctions(ctx)}
${bankingPay(ctx)}
${bankingMatching(ctx)}
${bankingReconcile(ctx)}
${bankingReads(ctx)}
${linked(ctx, "accounting") ? accountingSourcesSql(ctx, bankingAccountingSources(ctx)) : ""}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "upsert_bank_account",
      args: ["{id}", "jsonb", "uuid"],
      returns: "jsonb",
    },
    { name: "list_bank_accounts", args: ["{id}", "boolean"], returns: "jsonb" },
    { name: "page_bank_accounts", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "import_bank_statement",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "list_bank_statements", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_bank_transactions",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_bank_transaction", args: ["uuid"], returns: "jsonb" },
    { name: "suggest_bank_matches", args: ["uuid"], returns: "jsonb" },
    {
      name: "match_bank_transaction",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "reconcile_bank_account",
      args: ["uuid", "numeric", "integer"],
      returns: "jsonb",
    },
    { name: "unmatch_bank_transaction", args: ["uuid"], returns: "jsonb" },
    {
      name: "ignore_bank_transaction",
      args: ["uuid", "boolean"],
      returns: "jsonb",
    },
    {
      name: "upsert_bank_rule",
      args: ["{id}", "jsonb", "uuid"],
      returns: "jsonb",
    },
    { name: "list_bank_rules", args: ["{id}"], returns: "jsonb" },
    { name: "delete_bank_rule", args: ["uuid"], returns: "void" },
    { name: "apply_bank_rules", args: ["uuid"], returns: "jsonb" },
    {
      name: "bank_reconciliation_status",
      args: ["uuid", "date"],
      returns: "jsonb",
    },
    {
      name: "bank_reconciliation_board",
      args: ["uuid", "integer"],
      returns: "jsonb",
    },
    {
      name: "upsert_bank_connection",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_bank_connection", args: ["uuid"], returns: "jsonb" },
    { name: "delete_bank_connection", args: ["uuid"], returns: "void" },
    { name: "notify_bank_consents", args: ["integer"], returns: "jsonb" },
    ...batchContract(ctx),
  ];
}

const CONTRIBUTES: BlockContributes = {
  accounting: (own) =>
    linked(own, "accounting")
      ? accountingContributions(own, bankingAccountingSources(own))
      : [],
};

export const BANKING: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "banking",
  scopes: ["tenant"],
  title: "Banking",
  description:
    "Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.",
  requires: ["memberships", "permissions"],
  integrates: [
    "accounting",
    "contacts",
    "invoices",
    "expenses",
    "attachments",
    "outbox",
    "audit",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  names: NAMES,
  contract,
  machines: BANKING_MACHINES,
  build,
};
