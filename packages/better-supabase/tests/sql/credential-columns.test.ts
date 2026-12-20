import { describe, expect, it } from "vitest";

import { SQL_MODULES } from "../../src/sql/registry.ts";
import { moduleBody } from "../../src/sql/render.ts";

/**
 * Modules that own secrets by design: Vault itself, webhook signing and signing
 * keys.
 */
const ALLOWED = (name: string): boolean =>
  name === "credentials" ||
  name === "vault" ||
  name === "signing-keys" ||
  name.includes("webhook");

/**
 * Not credentials: the domain and hostname challenges are published in a DNS
 * TXT record, and a chunk's token count and a run's token counts are numbers.
 */
const KNOWN = new Set([
  '"better_supabase"."sso_domains".verification_token',
  '"better_supabase"."hostnames".verification_token',
  '"better_supabase"."knowledge_chunks".token_count',
  ...[
    "input_tokens",
    "output_tokens",
    "cache_read_tokens",
    "cache_write_tokens",
    "reasoning_tokens",
  ].map((column) => `"better_supabase"."ai_runs".${column}`),
]);

/** Columns named like a token that hold no third-party credential, per module. */
const NOT_CREDENTIALS: Readonly<Record<string, readonly string[]>> = {
  // Hook tokens address a Workflow SDK hook, and a lock call's fencing token is
  // the lock's version number; the DDL is @workflow/world-postgres's.
  "workflow-sdk": [
    "workflow.workflow_lock_calls.fencing_token",
    "workflow.workflow_hooks.token",
    "workflow.workflow_hooks.claims_token",
    "workflow.workflow_start_hook_admissions.token",
    "?.claims_token",
    "workflow.workflow_hooks.token_retention_until",
    "?.token",
    "?.token_retention_until",
  ],
  // A claim token proves who holds a task's lease when it is renewed or released.
  tasks: ['"better_supabase"."task_claims".token'],
  // A lock token proves who holds a Chat SDK thread lock when it is released.
  "chat-sdk-state": ['"better_supabase"."chat_state_locks".token'],
  // A push token addresses a device; sending to it needs the provider's own credential.
  // The RFC 7591 metadata name of how a client authenticates; the secret is in secret_hash.
  "oauth-server": [
    '"better_supabase"."oauth_clients".token_endpoint_auth_method',
  ],
  push: ['"better_supabase"."push_devices".token'],
  // An RFC 3161 timestamp token is signed evidence of when a signature was
  // sealed; anyone may verify it, so it grants nothing.
  signatures: ["?.timestamp_token"],
  // The installation's token is sealed in Vault; the column holds the Vault
  // secret id. Secret refs are the app's ids for the keys it handed out.
  "vercel-marketplace": ["?.access_token_secret_id", "?.secret_refs"],
  // A SET is a signed, public security event the transmitter mints, not a credential.
  "security-events": ['"better_supabase"."ssf_events".token'],
};

const SENSITIVE = /token|secret|api_?key/;

const CREATE_TABLE =
  /create table(?: if not exists)?\s+([\w."]+)\s*\(([\s\S]*?)\n\);/gi;

const ADD_COLUMN = /add column(?: if not exists)?\s+"?(\w+)"?/gi;

/** `table.column` for every column a module's SQL creates or adds. */
function columnsOf(sql: string): string[] {
  const columns: string[] = [];

  for (const [, table, body] of sql.matchAll(CREATE_TABLE)) {
    for (const line of body!.split("\n")) {
      const name = /^\s*"?([a-z_][a-z0-9_]*)"?\s+[a-z]/i.exec(line)?.[1];

      if (
        name !== undefined &&
        !/^(constraint|primary|unique|check|foreign|exclude|like)$/i.test(name)
      ) {
        columns.push(`${table}.${name}`);
      }
    }
  }

  for (const [, name] of sql.matchAll(ADD_COLUMN)) {
    columns.push(`?.${name}`);
  }

  return columns;
}

/** Columns named like a token or key that hold more than a hash. */
function credentialColumns(sql: string): string[] {
  return columnsOf(sql).filter((column) => {
    const name = column.slice(column.lastIndexOf(".") + 1);

    return (
      SENSITIVE.test(name) && !name.endsWith("_hash") && !KNOWN.has(column)
    );
  });
}

describe("credential columns", () => {
  it("parses created and added columns", () => {
    expect(
      credentialColumns(`create table public.grants (
  id uuid primary key,
  access_token text,
  token_hash text not null,
  credential_ref jsonb,
  constraint grants_token check (true)
);
alter table public.grants add column if not exists api_key text;`),
    ).toEqual(["public.grants.access_token", "?.api_key"]);
  });

  it.each(Object.keys(SQL_MODULES))(
    "%s declares its credential_ref columns for exports and the purge",
    (name) => {
      for (const [logical, table] of Object.entries(
        SQL_MODULES[name]?.names?.tables ?? {},
      )) {
        const refs = Object.entries(table.columns)
          .filter(([, column]) => column === "credential_ref")
          .map(([key]) => key);

        expect(
          table.lifecycle?.credentials ?? [],
          `${name}.${logical}`,
        ).toEqual(refs);
        expect(
          refs.length === 0 || table.lifecycle?.tenant !== undefined,
          `${name}.${logical} needs a lifecycle tenant`,
        ).toBe(true);
      }
    },
  );

  it.each(
    Object.keys(SQL_MODULES).filter(
      (name) => name !== "pgtap" && !ALLOWED(name),
    ),
  )("%s stores credentials as a credential_ref", (name) => {
    const sql = moduleBody(name) ?? "";
    const allowed = NOT_CREDENTIALS[name] ?? [];

    expect(
      credentialColumns(sql).filter((column) => !allowed.includes(column)),
    ).toEqual([]);
  });
});
