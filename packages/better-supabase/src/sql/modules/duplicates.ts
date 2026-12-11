import type { DuplicatesEvents } from "../../blocks/duplicates/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { duplicateFunctions } from "./duplicates-functions.ts";
import { moduleOperations } from "./permissions-model.ts";

const EVENTS: BlockSqlEvents<DuplicatesEvents> = {
  "duplicate_candidate.rejected": {
    subject: "duplicate-candidates",
    payload: [
      "organizationId",
      "subjectType",
      "subjectId",
      "candidateId",
      "otherId",
    ],
  },
  "duplicate_merge.created": {
    subject: "duplicate-merges",
    payload: [
      "organizationId",
      "subjectType",
      "subjectId",
      "mergedId",
      "mergeId",
    ],
  },
  "subject.merged": {
    subject: "duplicate-merges",
    payload: [
      "organizationId",
      "subjectType",
      "subjectId",
      "mergedId",
      "mergeId",
    ],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    duplicate_candidate: {
      table: "candidates",
      singular: "duplicate_candidate",
      primary: true,
    },
    duplicate_merge: { table: "merges", singular: "duplicate_merge" },
  },
  events: EVENTS,
  hooks: ["before_duplicate_merge_create", "after_duplicate_merge_create"],
  tables: {
    candidates: {
      name: "duplicate_candidates",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        recordA: "record_a",
        recordB: "record_b",
        reasons: "reasons",
        status: "status",
        decidedBy: "decided_by",
        decidedAt: "decided_at",
        createdAt: "created_at",
      },
    },
    merges: {
      name: "duplicate_merges",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        survivor: "survivor_id",
        merged: "merged_id",
        snapshot: "snapshot",
        mergedBy: "merged_by",
        mergedAt: "merged_at",
      },
    },
  },
};

function duplicateTables(ctx: BlockSqlContext): string {
  const candidates = ctx.table("candidates");
  const merges = ctx.table("merges");
  const c = (column: string): string => ctx.col("candidates", column);
  const m = (column: string): string => ctx.col("merges", column);
  const read = ctx.permission("read", moduleOperations("duplicates").read);

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const appKey = (logical: string, what: string, columns: string): string =>
    ctx.owns(logical)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName(logical).name}_${what}_key`)} on ${ctx.table(logical)} (${columns});`;

  const pairKey = `${c("tenant")}, ${c("subjectType")}, ${c("recordA")}, ${c("recordB")}`;
  const mergedKey = `${m("tenant")}, ${m("subjectType")}, ${m("merged")}`;

  const candidatePolicy = renderPolicy(
    makePolicy({
      table: candidates,
      name: ctx.owns("candidates")
        ? name("candidates", "read")
        : sqlIdent(`bsb_${ctx.tableName("candidates").name}_read`),
      command: "select",
      roles: ["authenticated"],
      using: ctx.scope.check(c("tenant"), read),
    }),
    { target: candidates },
  );

  return `
-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table if not exists ${candidates} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("subjectType")} text not null,
  ${c("recordA")} text not null,
  ${c("recordB")} text not null,
  ${c("reasons")} text[] not null,
  ${c("status")} text not null default 'open' check (${c("status")} in ('open', 'rejected', 'merged', 'stale')),
  ${c("decidedBy")} uuid,
  ${c("decidedAt")} timestamptz,
  ${c("createdAt")} timestamptz not null default now(),
  check (${c("recordA")} < ${c("recordB")}),
  unique (${pairKey})
);${appKey("candidates", "pair", pairKey)}
create index if not exists ${name("candidates", "status_idx")} on ${candidates} (${c("tenant")}, ${c("subjectType")}, ${c("status")});
${lockTable(candidates, { read: true })}
${candidatePolicy}

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table if not exists ${merges} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${ctx.idType} not null,
  ${m("subjectType")} text not null,
  ${m("survivor")} text not null,
  ${m("merged")} text not null,
  ${m("snapshot")} jsonb not null,
  ${m("mergedBy")} uuid default auth.uid(),
  ${m("mergedAt")} timestamptz not null default now(),
  unique (${mergedKey})
);${appKey("merges", "merged", mergedKey)}
create index if not exists ${name("merges", "survivor_idx")} on ${merges} (${m("tenant")}, ${m("subjectType")}, ${m("survivor")});
${lockTable(merges)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.
${duplicateTables(ctx)}${duplicateFunctions(ctx)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "scan_duplicates",
      args: ["{id}", "text", "integer"],
      returns: "jsonb",
    },
    {
      name: "list_duplicate_candidates",
      args: ["{id}", "text", "text", "integer", "integer"],
      returns: "jsonb",
    },
    { name: "dismiss_duplicate", args: ["uuid"], returns: "jsonb" },
    {
      name: "merge_duplicates",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "merge_duplicate_candidate",
      args: ["uuid", "text"],
      returns: "jsonb",
    },
    {
      name: "resolve_merged_record",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "list_duplicate_merges",
      args: ["{id}", "text", "integer", "integer"],
      returns: "jsonb",
    },
  ];
}

export const DUPLICATES: BlockSqlDefinition = {
  name: "duplicates",
  scopes: ["tenant"],
  title: "Duplicates",
  description:
    "Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.",
  requires: ["memberships", "permissions"],
  integrates: ["subjects", "outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
