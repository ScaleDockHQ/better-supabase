import type { TelephonyEvents } from "../../blocks/telephony/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { TelephonyNames } from "./telephony-names.ts";

import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { telephonyFunctions } from "./telephony-functions.ts";
import { telephonyNames } from "./telephony-names.ts";

const CALL_PAYLOAD = [
  "organizationId",
  "id",
  "direction",
  "status",
  "fromNumber",
  "toNumber",
  "durationSeconds",
  "subjectType",
  "subjectId",
] as const;

const NUMBER_PAYLOAD = [
  "organizationId",
  "id",
  "e164",
  "label",
  "provider",
  "recordingMode",
  "status",
] as const;

const EVENTS: BlockSqlEvents<TelephonyEvents> = {
  "call.started": { subject: "calls", payload: [...CALL_PAYLOAD] },
  "call.completed": {
    subject: "calls",
    payload: [...CALL_PAYLOAD],
    retries: true,
  },
  "call.missed": {
    subject: "calls",
    payload: [...CALL_PAYLOAD],
    retries: true,
  },
  "call.linked": {
    subject: "calls",
    payload: [...CALL_PAYLOAD],
    retries: true,
  },
  "phone_number.created": {
    subject: "phone-numbers",
    payload: [...NUMBER_PAYLOAD],
  },
  "phone_number.updated": {
    subject: "phone-numbers",
    payload: [...NUMBER_PAYLOAD],
  },
  "phone_number.deleted": {
    subject: "phone-numbers",
    payload: [...NUMBER_PAYLOAD],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    call: { table: "calls", singular: "call", primary: true },
    phone_number: { table: "numbers", singular: "phone_number" },
  },
  events: EVENTS,
  options: ["parties"],
  tables: {
    calls: {
      name: "calls",
      app: {},
      lifecycle: { tenant: "tenant", user: "userId", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        direction: "direction",
        status: "status",
        fromNumber: "from_number",
        toNumber: "to_number",
        number: "number_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        userId: "user_id",
        startedAt: "started_at",
        answeredAt: "answered_at",
        endedAt: "ended_at",
        durationSeconds: "duration_seconds",
        recordingPath: "recording_path",
        recordingConsent: "recording_consent",
        transcript: "transcript",
        summary: "summary",
        provider: "provider",
        providerCallId: "provider_call_id",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    numbers: {
      name: "phone_numbers",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        e164: "e164",
        label: "label",
        provider: "provider",
        providerRef: "provider_ref",
        forwardTo: "forward_to",
        recordingMode: "recording_mode",
        status: "status",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext, n: TelephonyNames): string {
  const { t, c, p } = n;
  const policy = (table: string): string => `${ctx.tableName(table).name}_read`;
  const index = (name: string): string => ctx.naming.rename(name);

  return `create table if not exists ${t("numbers")} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("e164")} text not null check (${p("e164")} ~ '^\\+[1-9][0-9]{6,14}$'),
  ${p("label")} text check (length(${p("label")}) <= 200),
  ${p("provider")} text not null check (length(${p("provider")}) between 1 and 100),
  ${p("providerRef")} text check (length(${p("providerRef")}) <= 200),
  ${p("forwardTo")} text check (${p("forwardTo")} ~ '^\\+[1-9][0-9]{6,14}$'),
  ${p("recordingMode")} text not null default 'off' check (${p("recordingMode")} in ('off', 'consent', 'always')),
  ${p("status")} text not null default 'active' check (${p("status")} in ('active', 'disabled')),
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now(),
  unique (${p("e164")})
);
create index if not exists ${index("phone_numbers_tenant_idx")} on ${t("numbers")} (${p("tenant")}, ${p("id")});
${lockTable(t("numbers"), { read: true })}
create table if not exists ${t("calls")} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("direction")} text not null check (${c("direction")} in ('in', 'out')),
  ${c("status")} text not null default 'ringing' check (${c("status")} in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')),
  ${c("fromNumber")} text not null check (length(${c("fromNumber")}) between 1 and 40),
  ${c("toNumber")} text not null check (length(${c("toNumber")}) between 1 and 40),
  ${c("number")} uuid references ${t("numbers")} (${p("id")}) on delete set null,
  ${c("subjectType")} text check (${c("subjectType")} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${c("subjectId")} text,
  ${c("userId")} uuid references auth.users (id) on delete set null,
  ${c("startedAt")} timestamptz not null default now(),
  ${c("answeredAt")} timestamptz,
  ${c("endedAt")} timestamptz,
  ${c("durationSeconds")} integer check (${c("durationSeconds")} >= 0),
  ${c("recordingPath")} text check (${c("recordingPath")} !~* '^[a-z][a-z0-9+.-]*://'),
  ${c("recordingConsent")} boolean not null default false,
  ${c("transcript")} text check (length(${c("transcript")}) <= 200000),
  ${c("summary")} text check (length(${c("summary")}) <= 10000),
  ${c("provider")} text not null check (length(${c("provider")}) between 1 and 100),
  ${c("providerCallId")} text not null check (length(${c("providerCallId")}) between 1 and 200),
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  check ((${c("subjectType")} is null) = (${c("subjectId")} is null)),
  unique (${c("tenant")}, ${c("provider")}, ${c("providerCallId")})
);
create index if not exists ${index("calls_started_idx")} on ${t("calls")} (${c("tenant")}, ${c("startedAt")} desc, ${c("id")} desc);
create index if not exists ${index("calls_subject_idx")} on ${t("calls")} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("startedAt")} desc) where ${c("subjectId")} is not null;
create index if not exists ${index("calls_number_idx")} on ${t("calls")} (${c("number")}) where ${c("number")} is not null;
create index if not exists ${index("calls_user_idx")} on ${t("calls")} (${c("userId")}) where ${c("userId")} is not null;
${lockTable(t("calls"), { read: true })}
${renderPolicy(makePolicy({ table: t("numbers"), name: policy("numbers"), command: "select", roles: ["authenticated"], using: ctx.scope.check(p("tenant"), n.read) }), { target: t("numbers") })}
${renderPolicy(makePolicy({ table: t("calls"), name: policy("calls"), command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), n.read) }), { target: t("calls") })}
`;
}

function build(ctx: BlockSqlContext): string {
  const n = telephonyNames(ctx);

  return `${schemaPreamble(ctx)}
-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
${tables(ctx, n)}${telephonyFunctions(ctx, n)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    { name: "upsert_phone_number", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "delete_phone_number", args: ["uuid"], returns: "boolean" },
    { name: "list_phone_numbers", args: ["{id}"], returns: "jsonb" },
    { name: "log_call", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "update_call", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "get_call", args: ["uuid"], returns: "jsonb" },
    { name: "page_calls", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "calls_of", args: ["text", "text", "integer"], returns: "jsonb" },
    { name: "record_call", args: ["{id}", "jsonb"], returns: "jsonb" },
  ];
}

export const TELEPHONY: BlockSqlDefinition = {
  name: "telephony",
  scopes: ["tenant"],
  title: "Telephony",
  description:
    "Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.",
  requires: ["memberships", "permissions", "subjects"],
  integrates: ["outbox", "audit", "data-lifecycle"],
  target: "schema",
  modes: ["managed"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
