import type { DoctorContext, FindingInput } from "./rules.ts";

import { isRecord } from "../guards.ts";
import { appliesTo, escape } from "./rls.ts";
import { catalogOf, tableObject } from "./shared.ts";

/**
 * The attachments subjects as the block resolves them, with the per-subject
 * keys each one has.
 */
function attachmentSubjects(
  context: DoctorContext,
): {
  readonly type: string;
  readonly table: string;
  readonly tenant: string;
  readonly keys: ReadonlySet<string>;
}[] {
  const registry = context.config.subjects;
  const raw = context.config.blocks["attachments"]?.on;

  const listed: [string, Readonly<Record<string, unknown>>][] =
    raw === undefined
      ? Object.keys(registry).map((type) => [type, {}])
      : Array.isArray(raw)
        ? raw
            .filter((type): type is string => typeof type === "string")
            .map((type) => [type, {}])
        : isRecord(raw)
          ? Object.entries(raw).flatMap(([type, entry]) =>
              isRecord(entry) ? [[type, entry]] : [],
            )
          : [];

  return listed.flatMap(([type, entry]) => {
    const registered = registry[type];
    const table = entry["table"] ?? registered?.table;
    const tenant = entry["tenant"] ?? registered?.tenant ?? "organization_id";

    if (typeof table !== "string" || typeof tenant !== "string") {
      return [];
    }

    const own = isRecord(entry["permissions"])
      ? Object.keys(entry["permissions"])
      : [];

    const fromRegistry = Object.keys(registered?.permissions ?? {}).filter(
      (key) => key !== "read",
    );

    // The subject's own read key (`permission`, or `read` in the registry) is
    // checked by `attachment_subject_readable` on top of `attachments.read`.
    const subjectRead =
      typeof entry["permission"] === "string" ||
      registered?.permissions?.["read"] !== undefined
        ? ["read"]
        : [];

    // `upload: "subject"` checks the subject row's own update policies.
    const subjectUpload = entry["upload"] === "subject" ? ["upload"] : [];

    return [
      {
        type,
        table,
        tenant,
        keys: new Set([
          ...own,
          ...fromRegistry,
          ...subjectRead,
          ...subjectUpload,
        ]),
      },
    ];
  });
}

/**
 * Whether `expression` only checks that the caller is a member of the row's
 * tenant: `current_tenant_id()`, a `*_ids_with` or `*member_*ids` function (in
 * `in (select ...)` or `= any(array(select ...))`) in any schema (the
 * provider's own helpers included), `can('tenant', ...)` or `member_can`,
 * joined by `and`, with a soft-delete `is null` and the support-session
 * `actor_may_write()` guard allowed. A permission call passes only with one of
 * `keys`.
 */
function tenantOnly(
  expression: string,
  column: string,
  keys: ReadonlySet<string>,
): boolean {
  const col = `(?:"?\\w+"?\\.)?"?${escape(column)}"?(?:::\\w+)?`;
  const key = `'([^']*)'(?:::text)?`;

  const atoms = [
    `${col}\\s*=\\s*\\(?\\s*(?:select\\s+)?better_supabase\\.current_tenant_id\\(\\)(?:\\s+as\\s+\\w+)?`,
    `${col}\\s+in\\s+\\(\\s*select\\s+(?:\\w+\\.)?\\w*_ids_with\\(\\s*${key}\\s*\\)(?:\\s+as\\s+\\w+)?\\s*\\)`,
    `${col}\\s+in\\s+\\(\\s*select\\s+(?:\\w+\\.)?\\w*member_\\w*ids\\(\\s*\\)(?:\\s+as\\s+\\w+)?\\s*\\)`,
    `${col}\\s*=\\s*any\\s*\\(\\s*array\\s*\\(\\s*select\\s+(?:\\w+\\.)?\\w*_ids_with\\(\\s*${key}\\s*\\)(?:\\s+as\\s+\\w+)?\\s*\\)\\s*\\)`,
    `${col}\\s*=\\s*any\\s*\\(\\s*array\\s*\\(\\s*select\\s+(?:\\w+\\.)?\\w*member_\\w*ids\\(\\s*\\)(?:\\s+as\\s+\\w+)?\\s*\\)\\s*\\)`,
    `better_supabase\\.can\\(\\s*'tenant'(?:::text)?\\s*,\\s*${col}\\s*,\\s*${key}\\s*\\)`,
    `better_supabase\\.member_can\\(\\s*${col}\\s*,\\s*${key}\\s*\\)`,
    `(?:"?\\w+"?\\.)?"?\\w+"?\\s+is\\s+null`,
    `\\(?\\s*(?:select\\s+)?better_supabase\\.actor_may_write\\(\\)(?:\\s+as\\s+\\w+)?\\s*\\)?`,
  ];

  const used: string[] = [];
  let rest = expression;

  for (const atom of atoms) {
    rest = rest.replaceAll(new RegExp(atom, "gi"), (_match, key?: unknown) => {
      if (typeof key === "string") {
        used.push(key);
      }

      return " ";
    });
  }

  return (
    used.every((key) => keys.has(key)) &&
    rest.replaceAll(/\band\b|[()\s]/gi, "") === ""
  );
}

/** The top-level `or` branches of `expression`, outer parentheses removed. */
function branches(expression: string): string[] {
  let text = expression.trim();

  while (text.startsWith("(") && closingParen(text) === text.length - 1) {
    text = text.slice(1, -1).trim();
  }

  const parts: string[] = [];
  let depth = 0;
  let start = 0;

  for (let index = 0; index < text.length; index += 1) {
    const char = text[index];

    if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;
    } else if (depth === 0 && /^\sor\s/i.test(text.slice(index, index + 4))) {
      parts.push(text.slice(start, index));
      start = index + 4;
    }
  }

  parts.push(text.slice(start));

  return parts;
}

/** The index of the parenthesis closing the one at the start of `text`. */
function closingParen(text: string): number {
  let depth = 0;

  for (let index = 0; index < text.length; index += 1) {
    if (text[index] === "(") {
      depth += 1;
    } else if (text[index] === ")") {
      depth -= 1;

      if (depth === 0) {
        return index;
      }
    }
  }

  return -1;
}

/**
 * Tenant membership alone lets the caller through: the whole check, or one `or`
 * branch of it.
 */
function tenantSuffices(
  expression: string,
  column: string,
  keys: ReadonlySet<string>,
): boolean {
  return [expression, ...branches(expression)].some((part) =>
    tenantOnly(part, column, keys),
  );
}

/**
 * A `record-shares` grant: it lets the holder of one record's share change that
 * record, so it widens who may write and says nothing about the table's own
 * write rules.
 */
function shareGrant(expression: string | null): boolean {
  return expression !== null && /\bshared_record_ids"?\s*\(/i.test(expression);
}

export function attachmentSubjectsOnDefaults(
  context: DoctorContext,
): FindingInput[] {
  if (!context.config.blockNames.includes("attachments")) {
    return [];
  }

  const { tables } = catalogOf(context);
  const overrides = context.config.blocks["attachments"]?.permissions ?? {};

  // The block's read policy already asks whether the caller can read the
  // subject row, so only upload can let a member past the table's policies.
  const actions = [
    { action: "upload", commands: ["insert", "update"], what: "writes" },
  ] as const;

  return attachmentSubjects(context).flatMap(
    ({ type, table: name, tenant, keys }): FindingInput[] => {
      const [schema, bare] = name.includes(".")
        ? name.split(".", 2)
        : ["public", name];

      const table = tables.find(
        (candidate) => candidate.schema === schema && candidate.name === bare,
      );

      if (table?.kind !== "table" || !table.rls) {
        return [];
      }

      const stricter = actions.filter(({ action, commands }) => {
        if (keys.has(action)) {
          return false;
        }

        const blockKey = overrides[action] ?? `attachments.${action}`;

        return commands.some((command) => {
          const applying = table.policies.filter(
            (policy) =>
              policy.permissive &&
              (policy.command === "all" || policy.command === command) &&
              appliesTo(policy, "authenticated") &&
              !shareGrant(policy.check ?? policy.using),
          );

          // Many tables let no client add or change rows; that says nothing about who may attach files.
          if (applying.length === 0) {
            return false;
          }

          return !applying.some((policy) => {
            const expression = policy.check ?? policy.using;

            return (
              expression !== null &&
              tenantSuffices(expression, tenant, new Set([blockKey]))
            );
          });
        });
      });

      if (stricter.length === 0) {
        return [];
      }

      const target = `${table.schema}.${table.name}`;
      const names = stricter.map(({ action }) => action).join(" and ");
      const what = stricter.map(({ what: verb }) => verb).join(" and ");

      return [
        {
          message: `Attachments on ${type} use the block-wide ${names} key, but ${target} checks more than tenant membership for ${what}, so anyone who can read a ${type} can attach files to one they can't change. Set subjects.${type}.permissions.upload or blocks.attachments.on.${type}.permissions.upload to the key the table checks, set blocks.attachments.on.${type}.upload to "subject" so uploads follow the table's own update policies, or baseline the finding when readers may attach.`,
          target,
          object: tableObject(table),
        },
      ];
    },
  );
}
