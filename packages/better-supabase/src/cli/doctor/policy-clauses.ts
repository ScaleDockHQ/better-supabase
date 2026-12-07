import type { CatalogPolicy, CatalogTable } from "../introspect/types.ts";
import type { DoctorContext, FindingInput, Rule, TextFile } from "./rules.ts";

import { lineAt } from "./pgdelta.ts";
import { escape, functionBody, withoutComments } from "./rls.ts";
import { exposed, policyObject, qualified } from "./shared.ts";

const blank = (text: string): string => text.replaceAll(/[^\n]/g, " ");

/**
 * `text` with comments and the inside of string literals blanked, keeping every
 * offset, so a line number still points at the statement.
 */
export const codeOf = (text: string): string =>
  text.replaceAll(
    /--[^\n]*|\/\*[\s\S]*?\*\/|'(?:[^']|'')*'|\$([\w]*)\$[\s\S]*?\$\1\$/g,
    (found) =>
      found.startsWith("'")
        ? `'${blank(found.slice(1, -1))}'`
        : found.startsWith("$")
          ? found
          : blank(found),
  );

/** `text` with everything inside parentheses blanked, keeping offsets. */
export function topLevel(text: string): string {
  let depth = 0;
  let out = "";

  for (const char of text) {
    if (char === "(") {
      depth += 1;
      out += depth === 1 ? "(" : " ";
    } else if (char === ")") {
      out += depth === 1 ? ")" : " ";
      depth = Math.max(0, depth - 1);
    } else {
      out += depth > 0 && char !== "\n" ? " " : char;
    }
  }

  return out;
}

const NAME = String.raw`(?:"(?:[^"]|"")+"|[\w$]+)`;

const CREATE_POLICY = new RegExp(
  String.raw`\bcreate\s+policy\s+(${NAME})\s+on\s+((?:${NAME}\s*\.\s*)?${NAME})([^;]*)`,
  "gi",
);

const DROP_POLICY = new RegExp(
  String.raw`\bdrop\s+policy\s+(?:if\s+exists\s+)?(${NAME})\s+on\s+((?:${NAME}\s*\.\s*)?${NAME})`,
  "gi",
);

/** An unquoted, lowercased name, with `public.` for a bare table. */
const normalName = (name: string): string =>
  name.startsWith('"')
    ? name.slice(1, -1).replaceAll('""', '"')
    : name.toLowerCase();

const normalTable = (table: string): string => {
  const parts = table.split(/\s*\.\s*/).map(normalName);

  return parts.length === 1 ? `public.${parts[0]!}` : parts.join(".");
};

/** One `create policy` statement in a SQL file. */
interface PolicyStatement {
  readonly file: TextFile;
  readonly name: string;
  readonly table: string;
  readonly command: string;
  readonly using: boolean;
  readonly check: boolean;
  readonly body: string;
  readonly line: number;
}

/**
 * The SQL files the project writes policies in: schema files and the project's
 * own migrations, without the SQL module files better-supabase generates (`-- @bsb-block`).
 */
const ownFiles = (context: DoctorContext): readonly TextFile[] =>
  (context.sqlFiles ?? []).filter(
    (file) =>
      !/^-- @bsb-block /m.test(file.text) &&
      !file.path.includes("better-supabase-data/"),
  );

const isMigration = (file: TextFile): boolean =>
  file.path.includes("/migrations/");

/** `create policy` statements in `files`, in file order. */
function policyStatements(files: readonly TextFile[]): PolicyStatement[] {
  return files.flatMap((file) => {
    const code = codeOf(file.text);

    return [...code.matchAll(CREATE_POLICY)].map((match) => {
      const rest = match[3]!;
      const top = topLevel(rest);

      return {
        file,
        name: normalName(match[1]!),
        table: normalTable(match[2]!),
        command:
          /\bfor\s+(select|insert|update|delete|all)\b/i
            .exec(top)?.[1]
            ?.toLowerCase() ?? "all",
        using: /\busing\s*\(/i.test(top),
        check: /\bwith\s+check\s*\(/i.test(top),
        body: rest,
        line: lineAt(code, match.index),
      };
    });
  });
}

/** USING on an insert policy, WITH CHECK on a select or delete policy. */
function wrongClauses(context: DoctorContext): FindingInput[] {
  return policyStatements(
    ownFiles(context).filter((file) => !isMigration(file)),
  ).flatMap((statement): FindingInput[] => {
    const wrong =
      statement.command === "insert" && statement.using
        ? "`using`, which insert policies don't take: an inserted row is only checked with `with check`"
        : (statement.command === "select" || statement.command === "delete") &&
            statement.check
          ? `\`with check\`, which ${statement.command} policies don't take: they never write a row`
          : undefined;

    if (wrong === undefined) {
      return [];
    }

    return [
      {
        message: `Policy "${statement.name}" on ${statement.table} is for ${statement.command} and has ${wrong}. Postgres rejects the statement, so the migration fails. Move the condition to ${statement.command === "insert" ? "`with check (...)`" : "`using (...)`"}.`,
        target: `${statement.table}.${statement.name}`,
        location: { file: statement.file.path, line: statement.line },
      },
    ];
  });
}

/**
 * A second `create policy` of one name on one table, with no `drop policy`
 * between them, across the schema files.
 */
function duplicateNames(context: DoctorContext): FindingInput[] {
  const files = ownFiles(context).filter((file) => !isMigration(file));
  const findings: FindingInput[] = [];

  const events = files.flatMap((file, order) => {
    const code = codeOf(file.text);

    return [
      ...[...code.matchAll(CREATE_POLICY)].map((match) => ({
        kind: "create" as const,
        order,
        index: match.index,
        file,
        line: lineAt(code, match.index),
        key: `${normalTable(match[2]!)}.${normalName(match[1]!)}`,
      })),
      ...[...code.matchAll(DROP_POLICY)].map((match) => ({
        kind: "drop" as const,
        order,
        index: match.index,
        file,
        line: lineAt(code, match.index),
        key: `${normalTable(match[2]!)}.${normalName(match[1]!)}`,
      })),
    ];
  });

  events.sort((a, b) => a.order - b.order || a.index - b.index);

  const created = new Map<string, { file: string; line: number }>();

  for (const event of events) {
    if (event.kind === "drop") {
      created.delete(event.key);
      continue;
    }

    const first = created.get(event.key);

    if (first !== undefined) {
      findings.push({
        message: `Policy ${event.key} is created twice: at ${first.file}:${String(first.line)} and here. Postgres refuses the second \`create policy\`, and pg-delta can't load the schema. Rename one of them, or merge their conditions into one policy.`,
        target: event.key,
        location: { file: event.file.path, line: event.line },
      });
      continue;
    }

    created.set(event.key, { file: event.file.path, line: event.line });
  }

  return findings;
}

/** A permissive policy whose command has no condition, so it grants nothing. */
const grantsNothing = (policy: CatalogPolicy): boolean => {
  if (!policy.permissive) {
    return false;
  }

  switch (policy.command) {
    case "insert": {
      return policy.check === null;
    }

    case "select":
    case "delete": {
      return policy.using === null;
    }

    case "update":
    case "all": {
      return policy.using === null && policy.check === null;
    }

    default: {
      const never: never = policy.command;

      return never;
    }
  }
};

/** `from` or `join` naming `table` in `text`, as Postgres or a person writes it. */
function readsTable(text: string, table: CatalogTable): boolean {
  const name = `"?${escape(table.name)}"?`;

  const qualified = `"?${escape(table.schema)}"?\\s*\\.\\s*${name}`;

  // pg_get_expr leaves out a schema that is on the search path, which public
  // usually is.
  const target =
    table.schema === "public" ? `(?:${qualified}|${name})` : qualified;

  return new RegExp(
    String.raw`\b(?:from|join)\s+(?:only\s+)?${target}(?![\w$".])`,
    "i",
  ).test(withoutComments(text));
}

/**
 * Policies that read their own table, directly or through a function that is
 * not security definer. Postgres applies the policy again to that read and
 * stops with 42P17 (infinite recursion) at query time.
 */
function selfReads(context: DoctorContext): FindingInput[] {
  const functions = context.snapshot.extras.functions ?? [];

  return exposed(context).flatMap((table) => {
    if (!table.rls) {
      return [];
    }

    return table.policies.flatMap((policy): FindingInput[] => {
      const text = `${policy.using ?? ""} ${policy.check ?? ""}`;
      const target = `${qualified(table)}.${policy.name}`;

      if (readsTable(text, table)) {
        return [
          {
            message: `Policy "${policy.name}" on ${qualified(table)} reads ${qualified(table)} in its own condition. Postgres applies the policy to that read too and fails with 42P17 (infinite recursion detected in policy). Move the lookup into a security definer function with \`set search_path = ''\`, and call it as \`(select fn())\`.`,
            target,
            object: policyObject(table, policy),
          },
        ];
      }

      const through = (policy.functions ?? []).filter((name) => {
        const dot = name.indexOf(".");
        const schema = name.slice(0, dot);
        const fn = name.slice(dot + 1);

        const definitions = functions.filter(
          (entry) => entry.schema === schema && entry.name === fn,
        );

        if (
          definitions.length === 0 ||
          definitions.some((entry) => entry.securityDefiner)
        ) {
          return false;
        }

        const body = functionBody(context, schema, fn);

        return body !== undefined && readsTable(body, table);
      });

      if (through.length === 0) {
        return [];
      }

      return [
        {
          message: `Policy "${policy.name}" on ${qualified(table)} calls ${through.join(", ")}, which reads ${qualified(table)} as the caller. Postgres applies the policy to that read too and fails with 42P17 (infinite recursion detected in policy). Make ${through.length === 1 ? "the function" : "the functions"} \`security definer\` with \`set search_path = ''\`.`,
          target,
          object: policyObject(table, policy),
        },
      ];
    });
  });
}

const FOLDERNAME = /\bstorage"?\s*\.\s*"?foldername"?\s*\(/i;

/** Storage policies in the project's SQL that call `storage.foldername`. */
function storageFolders(context: DoctorContext): FindingInput[] {
  const seen = new Set<string>();

  return policyStatements(ownFiles(context)).flatMap(
    (statement): FindingInput[] => {
      const key = `${statement.table}.${statement.name}`;

      if (
        statement.table !== "storage.objects" ||
        seen.has(key) ||
        !FOLDERNAME.test(statement.body)
      ) {
        return [];
      }

      seen.add(key);

      return [
        {
          message: `Policy "${statement.name}" on storage.objects calls storage.foldername(name), a PL/pgSQL function that runs for every object a list or upload checks (102 ms per 100,000 rows, against 10 ms for split_part). Write \`split_part(name, '/', 1)\` (or \`path_tokens[1]\`) for the first folder, compared as text, and put \`bucket_id = '<bucket>'\` first. For an object at the bucket root split_part returns the file name where foldername returns null, so never cast it to uuid unguarded.`,
          target: key,
          location: { file: statement.file.path, line: statement.line },
        },
      ];
    },
  );
}

/**
 * Checks for policies a project writes by hand, for projects without an
 * authorization library that writes them.
 */
export const POLICY_CLAUSE_RULES: readonly Rule[] = [
  {
    code: "BS120",
    severity: "error",
    title: "Policy clause its command doesn't take",
    description:
      "An insert policy with `using`, or a select or delete policy with `with check`, in a schema file. Postgres rejects the `create policy`, so the migration or the declarative sync fails. Insert policies check the new row with `with check`; select and delete policies only filter rows with `using`.",
    check: wrongClauses,
  },
  {
    code: "BS121",
    severity: "warning",
    title: "Permissive policy without a condition",
    description:
      "A permissive policy without `using` (and, for insert, update and all, without `with check`) matches no row, so it grants nothing; Postgres treats the missing condition as false. Write the condition, or `using (true)` when the policy is meant to open the command.",
    check: (context) =>
      exposed(context).flatMap((table) =>
        table.rls
          ? table.policies
              .filter(grantsNothing)
              .map((policy): FindingInput => ({
                message: `Policy "${policy.name}" on ${qualified(table)} is permissive and has no ${policy.command === "insert" ? "`with check`" : "`using`"}, so it grants ${policy.command} on no row. Add the condition it should allow.`,
                target: `${qualified(table)}.${policy.name}`,
                object: policyObject(table, policy),
              }))
          : [],
      ),
  },
  {
    code: "BS122",
    severity: "error",
    title: "Policy name used twice on one table",
    description:
      "Two `create policy` statements with one name on one table across the schema files, with no `drop policy` between them. Postgres refuses the second, so a reset or the declarative sync fails. Give each policy its own name, or merge them.",
    check: duplicateNames,
  },
  {
    code: "BS123",
    severity: "error",
    title: "Policy that reads its own table",
    description:
      "A policy whose condition selects from its own table, directly or through a function that is not `security definer`. Postgres applies the policy to that inner read as well and stops with 42P17 (infinite recursion detected in policy) at query time, not when the policy is created. Read the table in a `security definer` function with `set search_path = ''`.",
    check: selfReads,
  },
  {
    code: "BS124",
    severity: "info",
    title: "Storage policy calls storage.foldername",
    description:
      "`(storage.foldername(name))[1]` in a policy on `storage.objects` calls a PL/pgSQL function for every object Postgres checks: 102 ms per 100,000 rows, against 10 ms for `split_part(name, '/', 1)` or `path_tokens[1]`. Write `split_part` and compare it as text, since it returns the file name for an object at the bucket root where `foldername` returns null, and put `bucket_id = '<bucket>'` first so the bucket narrows the rows before the path check. Retire once supabase/storage#1803, which makes foldername an inlinable SQL function, is in the Storage release the CLI pins.",
    check: storageFolders,
  },
];
