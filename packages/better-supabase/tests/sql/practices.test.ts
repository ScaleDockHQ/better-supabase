import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { statementsOf } from "../../src/cli/schema-reader/index.ts";
import { primeAll } from "../helpers/facts.ts";

/**
 * The Supabase and Postgres practices the generated SQL is held to (plan Part
 * 6). Each rule counts its findings per module over the module goldens, and
 * `practices-baseline.json` holds the count each module has. A higher count is
 * a new finding to fix. A lower one fails too, until `UPDATE_PRACTICES=1`
 * records it, so a later change can't bring the fixed finding back unnoticed.
 */
const golden = join(import.meta.dirname, "__golden__");
const baselineFile = join(import.meta.dirname, "practices-baseline.json");

type Counts = Readonly<Record<string, number>>;

interface Rule {
  readonly name: string;
  readonly why: string;
  readonly count: (statements: readonly string[]) => number;
  /**
   * Counts the module's schema file only, once: the `alone` variant or the
   * `with every module` one, whichever has more findings, since the second
   * repeats the columns of the first and adds those of an integration. Data
   * files, upgrade steps and tests may hold `do` blocks: a schema diff never
   * reads them.
   */
  readonly schemaOnly?: true;
}

const startsWith = (statement: string, pattern: RegExp): boolean =>
  pattern.test(statement.replaceAll(/\s+/g, " "));

const POLICY = /^create policy /i;
const FUNCTION = /^create (?:or replace )?function /i;
const VIEW = /^create (?:or replace )?view /i;
const TABLE = /^create table /i;
const DO_BLOCK = /^do\s+(?:\$|language\b)/i;

/**
 * Dynamic SQL: `execute format(...)` or `execute '...'`, not `execute
 * function`.
 */
const EXECUTES = /\bexecute\s+(?:(?:pg_catalog\.)?format\s*\(|')/i;

interface Column {
  readonly name: string;
  readonly type: string;
}

const CONSTRAINT_START =
  /^(?:constraint|primary|unique|foreign|check|exclude|like)\b/i;

/**
 * The parts of a `create table` body split on top-level commas, so a check or a
 * default with commas stays one part.
 */
function tableParts(statement: string): readonly string[] {
  const open = statement.indexOf("(");
  const parts: string[] = [];
  let depth = 0;
  let quoted = false;
  let current = "";

  for (const char of statement.slice(open + 1)) {
    if (char === "'") {
      quoted = !quoted;
    }

    if (!quoted && char === "(") {
      depth += 1;
    }

    if (!quoted && char === ")") {
      if (depth === 0) {
        break;
      }

      depth -= 1;
    }

    if (!quoted && depth === 0 && char === ",") {
      parts.push(current.trim());
      current = "";
    } else {
      current += char;
    }
  }

  parts.push(current.trim());

  return parts.filter((part) => part.length > 0);
}

const ADD_COLUMN =
  /^alter table (?:only )?\S+ add column (?:if not exists )?("?)(\w+)\1 (.+)$/is;

/** Every column a module's `create table` and `add column` statements declare. */
function columnsOf(statements: readonly string[]): readonly Column[] {
  const columns: Column[] = [];

  for (const raw of statements) {
    const statement = raw.replaceAll(/--[^\n]*/g, "").replaceAll(/\s+/g, " ");

    if (TABLE.test(statement)) {
      for (const part of tableParts(statement)) {
        const match = /^("?)(\w+)\1 (.+)$/s.exec(part);

        if (match !== null && !CONSTRAINT_START.test(part)) {
          columns.push({ name: match[2] ?? "", type: match[3] ?? "" });
        }
      }
    }

    const added = ADD_COLUMN.exec(statement);

    if (added !== null) {
      columns.push({ name: added[2] ?? "", type: added[3] ?? "" });
    }
  }

  return columns;
}

interface Table {
  readonly name: string;
  readonly columns: readonly string[];
  /** The column each index, unique constraint and primary key starts with. */
  readonly leading: readonly string[];
}

const ADDED_TO = /^alter table (?:if exists )?(?:only )?(\S+) add /i;

/** The column an inline constraint or a constraint of the table starts with. */
function leadingOf(part: string): string | undefined {
  const key =
    /^(?:constraint \S+ )?(?:primary key|unique(?: nulls not distinct)?) ?\( ?"?(\w+)/i.exec(
      part,
    )?.[1];

  if (key !== undefined) {
    return key;
  }

  return !CONSTRAINT_START.test(part) &&
    /\b(?:primary key|unique)\b/i.test(part)
    ? /^"?(\w+)/.exec(part)?.[1]
    : undefined;
}

/** Every table a module creates, with what its indexes start with. */
function tablesOf(statements: readonly string[]): readonly Table[] {
  const flat = statements.map((raw) =>
    raw
      .replaceAll(/--[^\n]*/g, "")
      .replaceAll(/\s+/g, " ")
      .replaceAll('"', ""),
  );

  return flat
    .filter((statement) => TABLE.test(statement))
    .map((statement) => {
      const name =
        /^create table (?:if not exists )?([^\s(]+)/i.exec(statement)?.[1] ??
        "";

      const parts = [
        ...tableParts(statement),
        ...flat
          .filter((other) => ADDED_TO.exec(other)?.[1] === name)
          .map((other) =>
            other.replace(
              /^.*? add (?:column (?:if not exists )?)?(.*?);?$/is,
              "$1",
            ),
          ),
      ];

      const indexed = flat.flatMap((other) => {
        const index =
          /^create (?:unique )?index .*? on (?:only )?([^\s(]+)(?: using \w+)? ?\( ?"?(\w+)/i.exec(
            other,
          );

        return index?.[1] === name ? [index[2] ?? ""] : [];
      });

      return {
        name,
        columns: parts
          .filter((part) => !CONSTRAINT_START.test(part))
          .map((part) => /^"?(\w+)/.exec(part)?.[1] ?? ""),
        leading: [
          ...indexed,
          ...parts.map(leadingOf).filter((column) => column !== undefined),
        ],
      };
    });
}

/**
 * Columns that say when a row came to be under the name its domain gives it, so
 * a second `created_at` would hold the same moment.
 */
const CREATED_AT: ReadonlySet<string> = new Set([
  "acknowledged_at",
  "acquired_at",
  "added_at",
  "applied_at",
  "archived_at",
  "assessed_at",
  "assigned_at",
  "billed_at",
  "calibrated_at",
  "changed_at",
  "claimed_at",
  "closed_at",
  "collected_at",
  "computed_at",
  "counted_at",
  "created_at",
  "dead_at",
  "decided_at",
  "dismissed_at",
  "edited_at",
  "enrolled_at",
  "entered_at",
  "evaluated_at",
  "extracted_at",
  "fetched_at",
  "filed_at",
  "fired_at",
  "first_seen_at",
  "first_viewed_at",
  "granted_at",
  "installed_at",
  "invited_at",
  "issued_at",
  "joined_at",
  "listed_at",
  "merged_at",
  "notified_at",
  "occurred_at",
  "opened_at",
  "placed_at",
  "posted_at",
  "printed_at",
  "published_at",
  "read_at",
  "received_at",
  "recorded_at",
  "redeemed_at",
  "requested_at",
  "saved_at",
  "shown_at",
  "signed_at",
  "stamped_at",
  "started_at",
  "submitted_at",
  "taken_at",
  "trashed_at",
]);

const TENANT_COLUMNS: ReadonlySet<string> = new Set([
  "organization_id",
  "tenant_id",
]);

/** The text of every foreign key a module declares, inline or as a constraint. */
function foreignKeysOf(statements: readonly string[]): readonly string[] {
  const keys: string[] = [];

  for (const raw of statements) {
    const statement = raw.replaceAll(/--[^\n]*/g, "").replaceAll(/\s+/g, " ");

    if (TABLE.test(statement)) {
      keys.push(
        ...tableParts(statement).filter((part) => /\breferences\b/i.test(part)),
      );
    }

    if (
      /^alter table /i.test(statement) &&
      /\b(?:foreign key|references)\b/i.test(statement)
    ) {
      keys.push(statement);
    }
  }

  return keys;
}

const tableOfPolicy = (statement: string): string =>
  /\bon ((?:"[^"]+"|\w+)(?:\.(?:"[^"]+"|\w+))?)/i.exec(statement)?.[1] ?? "";

const RULES: readonly Rule[] = [
  {
    name: "definer-without-search-path",
    why: "A security definer function runs with its owner's rights and must pin `search_path`.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, FUNCTION) &&
          /security definer/i.test(statement) &&
          !/set search_path/i.test(statement),
      ).length,
  },
  {
    name: "user-metadata-in-policy",
    why: "`user_metadata` is editable by the user, so a policy never decides on it.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, POLICY) &&
          /raw_user_meta_data|user_metadata/i.test(statement),
      ).length,
  },
  {
    name: "view-without-security-invoker",
    why: "A view runs with its owner's rights unless it sets `security_invoker`, which skips the caller's RLS.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, VIEW) &&
          !/security_invoker\s*=\s*(?:true|on)/i.test(statement),
      ).length,
  },
  {
    name: "bare-timestamp-column",
    why: "`timestamp` has no time zone; columns use `timestamptz`.",
    count: (statements) =>
      statements
        .filter((statement) => startsWith(statement, TABLE))
        .reduce(
          (sum, statement) =>
            sum +
            (statement.match(/\s"?\w+"? timestamp(?!tz)(?! with)\b/gi) ?? [])
              .length,
          0,
        ),
  },
  {
    name: "serial-column",
    why: "`serial` columns are replaced by `generated always as identity`.",
    count: (statements) =>
      statements
        .filter((statement) => startsWith(statement, TABLE))
        .reduce(
          (sum, statement) =>
            sum + (statement.match(/\sbig?serial\b/gi) ?? []).length,
          0,
        ),
  },
  {
    name: "update-policy-without-select",
    why: "An update policy needs a select policy on the same table, or updates return no rows.",
    count: (statements) => {
      const policies = statements.filter((statement) =>
        startsWith(statement, POLICY),
      );

      const readable = new Set(
        policies
          .filter((statement) => / for (?:select|all)\b/i.test(statement))
          .map(tableOfPolicy),
      );

      const updating = new Set(
        policies
          .filter((statement) => / for update\b/i.test(statement))
          .map(tableOfPolicy),
      );

      return [...updating].filter((table) => !readable.has(table)).length;
    },
  },
  {
    name: "policy-bare-auth-call",
    why: "A policy calls `auth.uid()` and `auth.jwt()` inside `(select ...)`, so Postgres evaluates it once per statement instead of once per row.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, POLICY) &&
          /(?<!select\s)\bauth\.(?:uid|jwt|role)\(\)/i.test(
            statement.replaceAll(/\s+/g, " "),
          ),
      ).length,
  },
  {
    name: "uncapped-page-limit",
    why: "A list function clamps its page size; a raw `limit p_limit` lets one call read the whole table.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, FUNCTION) &&
          /\blimit\s+p_(?:limit|page_size|count)\b/i.test(statement),
      ).length,
  },
  {
    name: "security-definer-functions",
    why: "Definer functions only go down; each moves to security invoker when it can.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, FUNCTION) &&
          /security definer/i.test(statement),
      ).length,
  },
  {
    name: "row-triggers",
    why: "Row triggers only go down; a statement trigger does the same work once per statement.",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, /^create (?:or replace )?trigger /i) &&
          /for each row/i.test(statement),
      ).length,
  },
  {
    name: "fractional-number-column",
    schemaOnly: true,
    why: "Business values are integers: money in minor units with a currency, ratios in basis points, counts in their smallest unit (ScaleDock data conventions, ADR 1357).",
    count: (statements) =>
      columnsOf(statements).filter((column) =>
        /^(?:numeric|decimal|real|double precision|float\d*|money)\b/i.test(
          column.type,
        ),
      ).length,
  },
  {
    name: "percent-column",
    schemaOnly: true,
    why: "A percentage or rate is an integer `_bps` column, where 10000 is 100% (ScaleDock data conventions, ADR 1357).",
    count: (statements) =>
      columnsOf(statements).filter(
        (column) =>
          /(?:percent|percentage|_pct)(?:_|$)/i.test(column.name) &&
          !/_bps$/i.test(column.name),
      ).length,
  },
  {
    name: "foreign-key-without-on-delete",
    schemaOnly: true,
    why: "Every foreign key states its `on delete`; the default is never relied on (ScaleDock data conventions, ADR 1357).",
    count: (statements) =>
      foreignKeysOf(statements).filter((key) => !/\bon delete\b/i.test(key))
        .length,
  },
  {
    name: "email-column-not-lowercased",
    schemaOnly: true,
    why: "Emails are stored lowercased, with a `lower(...)` check or `citext` (ScaleDock data conventions, ADR 1357).",
    count: (statements) => {
      // A block may lowercase a column through a named check it adds with
      // `alter table`, so a check anywhere in the module counts.
      const all = statements.join("\n");

      return columnsOf(statements).filter(
        (column) =>
          /(?:^|_)email(?:_|$)/i.test(column.name) &&
          /^text\b/i.test(column.type) &&
          !/\blower\s*\(/i.test(column.type) &&
          !new RegExp(
            String.raw`\blower\s*\(\s*(?:\w+\.)?"?${column.name}"?\s*\)`,
            "i",
          ).test(all),
      ).length;
    },
  },
  {
    name: "table-without-created-at",
    schemaOnly: true,
    why: "Every table says when a row was created: `created_at`, or the name its domain gives that moment (ScaleDock data conventions, ADR 1357).",
    count: (statements) =>
      tablesOf(statements).filter(
        (table) => !table.columns.some((column) => CREATED_AT.has(column)),
      ).length,
  },
  {
    name: "tenant-table-without-tenant-index",
    schemaOnly: true,
    why: "A tenant table has an index, unique constraint or primary key that starts with the tenant, which its policies filter on (ScaleDock data conventions, ADR 1357).",
    count: (statements) =>
      tablesOf(statements).filter((table) => {
        const tenant = table.columns.find((name) => TENANT_COLUMNS.has(name));

        return tenant !== undefined && !table.leading.includes(tenant);
      }).length,
  },
  {
    name: "offset-paging",
    why: "Lists page with keyset cursors and return an opaque `nextCursor`; `offset` rescans every skipped row (ScaleDock data conventions, ADR 1357).",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, FUNCTION) &&
          /\boffset\s+(?:v_|greatest\s*\()/i.test(statement),
      ).length,
  },
  {
    name: "do-blocks",
    schemaOnly: true,
    why: "A top-level `do` block builds or changes objects at run time, which a schema diff cannot see (ADR 0251, ADR 0400).",
    count: (statements) =>
      statements.filter((statement) => startsWith(statement, DO_BLOCK)).length,
  },
  {
    name: "do-blocks-with-execute",
    schemaOnly: true,
    why: "A `do` block that runs `execute` writes its statements as text, so the diff cannot see them either (ADR 0400).",
    count: (statements) =>
      statements.filter(
        (statement) =>
          startsWith(statement, DO_BLOCK) && EXECUTES.test(statement),
      ).length,
  },
];

const SCHEMA_VARIANTS = ["alone", "with every module"] as const;

/** The schema files one variant of a golden renders. */
function schemaSections(text: string, variant: string): string {
  return text
    .split(/^-- ==== /m)
    .filter((section) => section.startsWith(`${variant}: schema `))
    .map((section) => `-- ==== ${section}`)
    .join("\n");
}

async function measure(): Promise<Record<string, Counts>> {
  const result: Record<string, Counts> = {};

  for (const file of readdirSync(golden)
    .filter((name) => name.endsWith(".sql"))
    .toSorted()) {
    const text = readFileSync(join(golden, file), "utf-8");

    const variants = SCHEMA_VARIANTS.map((name) => schemaSections(text, name));

    await primeAll(text, ...variants);

    const statements = statementsOf(text).map((statement) => statement.text);

    const schemas = variants.map((variant) =>
      statementsOf(variant).map((statement) => statement.text),
    );

    const counts: Record<string, number> = {};

    for (const rule of RULES) {
      const found =
        rule.schemaOnly === true
          ? Math.max(...schemas.map(rule.count))
          : rule.count(statements);

      if (found > 0) {
        counts[rule.name] = found;
      }
    }

    if (Object.keys(counts).length > 0) {
      result[file.replace(/\.sql$/, "")] = counts;
    }
  }

  return result;
}

describe("generated SQL practices", async () => {
  const now = await measure();

  if (process.env["UPDATE_PRACTICES"] === "1") {
    writeFileSync(baselineFile, `${JSON.stringify(now, null, 2)}\n`);
  }

  // SAFETY: the baseline is this test's own file, written by `measure`.
  const baseline = JSON.parse(readFileSync(baselineFile, "utf-8")) as Record<
    string,
    Counts
  >;

  // Each rule's `why` is the reason a module's count may not grow.
  it.each(RULES.map((rule) => [rule.name, rule] as const))(
    "%s matches its baseline in every module",
    (_name, rule) => {
      const modules = [
        ...new Set([...Object.keys(now), ...Object.keys(baseline)]),
      ];

      const counts = modules.map((module) => ({
        module,
        found: now[module]?.[rule.name] ?? 0,
        allowed: baseline[module]?.[rule.name] ?? 0,
      }));

      const line = (count: (typeof counts)[number]): string =>
        `${count.module}: ${String(count.found)} (baseline ${String(count.allowed)})`;

      const grown = counts.filter(({ found, allowed }) => found > allowed);
      const fixed = counts.filter(({ found, allowed }) => found < allowed);

      // The hints say what to do with a module that is listed.
      expect({ [`grew: ${rule.why}`]: grown.map(line) }).toEqual({
        [`grew: ${rule.why}`]: [],
      });
      expect({ "fixed, run `UPDATE_PRACTICES=1`": fixed.map(line) }).toEqual({
        "fixed, run `UPDATE_PRACTICES=1`": [],
      });
    },
  );

  it("takes a tenant index from any key that starts with the tenant", () => {
    const rule = RULES.find(
      ({ name }) => name === "tenant-table-without-tenant-index",
    )!;

    const table = (columns: string): string =>
      `create table if not exists s.t (id uuid primary key, tenant_id uuid not null${columns})`;

    expect(
      [
        [table("")],
        [table(", unique (name, tenant_id)")],
        [table(""), "create index t_name_idx on s.t (name, tenant_id)"],
        [table(""), "create index o_tenant_idx on s.other (tenant_id)"],
      ].map(rule.count),
    ).toEqual([1, 1, 1, 1]);

    expect(
      [
        [table(", unique (tenant_id, name)")],
        [table(""), "create index t_idx on s.t using btree (tenant_id, name)"],
        [
          table(""),
          "alter table s.t add constraint t_key unique (tenant_id, name)",
        ],
        ["create table s.p (tenant_id uuid primary key)"],
        [
          "create table s.c (a int, tenant_id uuid, primary key (tenant_id, a))",
        ],
      ].map(rule.count),
    ).toEqual([0, 0, 0, 0, 0]);
  });

  it("finds each rule's pattern in a minimal statement", () => {
    const sample = [
      "create function f() returns int language sql security definer as $$ select 1 $$",
      "create policy p on t for update using (auth.jwt() -> 'user_metadata' = 'x')",
      "create view v as select 1",
      "create table t (id bigserial, at timestamp)",
      "do $$ begin execute 'select 1'; end $$",
      "create policy b on o for select using (owner = auth.uid())",
      "create function l(p_limit int) returns setof t language sql as $$ select * from t limit p_limit $$",
      "create table m (total numeric(10, 2), discount_percent integer, ok_bps integer, t_id uuid references t (id), u_id uuid references u (id) on delete cascade)",
      "alter table m add column fee real",
      "create table e (email text not null, billing_email text check (billing_email = lower(billing_email)), email_verified boolean)",
      "create table w (organization_id uuid, created_at timestamptz)",
      "create function o(v_offset int) returns setof t language sql as $$ select * from t limit 10 offset v_offset $$",
    ];

    expect(
      Object.fromEntries(RULES.map((rule) => [rule.name, rule.count(sample)])),
    ).toEqual({
      "definer-without-search-path": 1,
      "user-metadata-in-policy": 1,
      "view-without-security-invoker": 1,
      "bare-timestamp-column": 1,
      "serial-column": 1,
      "update-policy-without-select": 1,
      "policy-bare-auth-call": 2,
      "uncapped-page-limit": 1,
      "security-definer-functions": 1,
      "row-triggers": 0,
      "do-blocks": 1,
      "do-blocks-with-execute": 1,
      "fractional-number-column": 2,
      "percent-column": 1,
      "foreign-key-without-on-delete": 1,
      "offset-paging": 1,
      "email-column-not-lowercased": 1,
      "table-without-created-at": 3,
      "tenant-table-without-tenant-index": 1,
    });
  });
});
