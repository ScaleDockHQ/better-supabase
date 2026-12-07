import type { SetMembership } from "../../sql/policy-shape.ts";
import type { CatalogPolicy, CatalogTable } from "../introspect/types.ts";
import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { arrayMemberships, setMemberships } from "../../sql/policy-shape.ts";
import { configFor } from "../gen/shared.ts";
import {
  appliesTo,
  COMMANDS,
  escape,
  functionBody,
  functionObject,
  policyHelpers,
  withoutComments,
  withoutStrings,
} from "./rls.ts";
import {
  catalogOf,
  exposed,
  exposedSchemas,
  policyObject,
  qualified,
  tableObject,
} from "./shared.ts";

/** One set test on a column of the policy's own table. */
interface PolicyMembership {
  readonly table: CatalogTable;
  readonly policy: CatalogPolicy;
  /** The column name, unquoted. */
  readonly column: string;
  readonly found: SetMembership;
  /** Whether an index leads with the column. */
  readonly indexed: boolean;
}

/**
 * The set tests `find` reads from each policy of an exposed table with RLS, one
 * per column. A test on another table's column, such as `i.tenant_id` inside an
 * `exists`, is left out.
 */
function policyMemberships(
  context: DoctorContext,
  find: (expression: string) => SetMembership[],
): PolicyMembership[] {
  return exposed(context).flatMap((table) => {
    if (!table.rls) {
      return [];
    }

    return table.policies.flatMap((policy) => {
      const columns = new Map<string, SetMembership>();

      for (const found of [
        ...find(policy.using ?? ""),
        ...find(policy.check ?? ""),
      ]) {
        const parts = found.column
          .split(".")
          .map((part) => part.trim().replace(/^"(.*)"$/s, "$1"));

        const column = parts.at(-1)!;

        if (parts.length > 1 && parts.at(-2) !== table.name) {
          continue;
        }

        if (!columns.has(column)) {
          columns.set(column, found);
        }
      }

      return [...columns].map(([column, found]) => ({
        table,
        policy,
        column,
        found,
        indexed: table.indexes.some((index) => index.columns[0] === column),
      }));
    });
  });
}

const AUTH_ROLE = /\bauth"?\s*\.\s*"?role"?\s*\(\s*\)/i;

/** A check of who is calling: the JWT, the user id, or the session role. */
const CALLER_CHECK =
  /\bauth"?\s*\.\s*"?(?:uid|jwt)"?\s*\(|request\.jwt|\b(?:current_user|session_user|current_role)\b|has_organization_role|member_organization_ids|\bis_service_role"?\s*\(/i;

const ACCESS_CONTRACT_CHECK =
  /\bbetter_supabase"?\s*\.\s*"?(?:can|can_user|is_platform|tenant_ids_with)"?\s*\(/i;

const ANY_CALL = /(?<![\w."])(?:"?(\w+)"?\s*\.\s*)?"?(\w+)"?\s*\(/g;

/**
 * The `schema.name` each of the provider's function templates can produce
 * (`centrakit.authz_{scope}_ids_with({permission})` matches
 * `centrakit.authz_organization_ids_with`), as patterns.
 */
export function providerFunctionPatterns(
  functions: object | undefined,
): readonly RegExp[] {
  return Object.values(functions ?? {}).flatMap((template: unknown) => {
    if (typeof template !== "string") {
      return [];
    }

    const call = template.slice(
      0,
      template.includes("(") ? template.indexOf("(") : template.length,
    );

    if (!call.includes(".")) {
      return [];
    }

    return [
      new RegExp(
        `^${call
          .replaceAll('"', "")
          .split(/(\{\w+\})/)
          .map((part) => (/^\{\w+\}$/.test(part) ? "\\w+" : escape(part)))
          .join("")}$`,
        "i",
      ),
    ];
  });
}

const requiredSchemas = (
  requires: readonly { readonly function: string }[],
): ReadonlySet<string> =>
  new Set(
    requires.flatMap((entry) =>
      entry.function.includes(".")
        ? [entry.function.split(".")[0]!.replaceAll('"', "").toLowerCase()]
        : [],
    ),
  );

/** The unqualified names the provider's `requires` entries give. */
const requiredNames = (
  requires: readonly { readonly function: string }[],
): ReadonlySet<string> =>
  new Set(
    requires.map((entry) =>
      (entry.function.split(".").at(-1) ?? "")
        .replaceAll('"', "")
        .toLowerCase(),
    ),
  );

/**
 * Whether `body` checks the caller itself: it reads the JWT or the user id, or
 * it calls a function in a schema of the authorization provider's functions
 * (`authorization.requires`), by schema or by an unqualified name the provider
 * lists, or the access contract's `can`, `is_platform` or `tenant_ids_with`.
 * Comments and string literals never count as a call.
 */
function checksCaller(
  text: string,
  requires: readonly { readonly function: string }[],
): boolean {
  const body = withoutComments(text);
  const code = withoutStrings(body);
  const schemas = requiredSchemas(requires);
  const names = requiredNames(requires);

  return (
    CALLER_CHECK.test(body) ||
    ACCESS_CONTRACT_CHECK.test(code) ||
    [...code.matchAll(ANY_CALL)].some((match) =>
      match[1] === undefined
        ? names.has((match[2] ?? "").toLowerCase())
        : schemas.has(match[1].toLowerCase()),
    )
  );
}

/**
 * Whether a callee checks the caller, by the provider's `requires` list and
 * `schema.name`.
 */
const calleeChecks = new WeakMap<object, Map<string, boolean>>();

/**
 * Whether `body` checks the caller, or calls one app function whose own body
 * does (one level, so a thin wrapper over a checked helper passes).
 */
function callsAccessCheck(
  context: DoctorContext,
  text: string,
  requires: readonly { readonly function: string }[],
): boolean {
  if (checksCaller(text, requires)) {
    return true;
  }

  const code = withoutStrings(withoutComments(text));
  const known = context.snapshot.extras.functions ?? [];

  for (const match of code.matchAll(ANY_CALL)) {
    const name = match[2] ?? "";

    for (const callee of known) {
      if (
        callee.name !== name ||
        (match[1] !== undefined && callee.schema !== match[1]) ||
        !context.config.schemas.includes(callee.schema)
      ) {
        continue;
      }

      const key = `${callee.schema}.${callee.name}`;
      let checked = calleeChecks.get(requires)?.get(key);

      if (checked === undefined) {
        const inner = functionBody(context, callee.schema, callee.name);
        checked = inner !== undefined && checksCaller(inner, requires);

        const perKey = calleeChecks.get(requires) ?? new Map<string, boolean>();
        perKey.set(key, checked);
        calleeChecks.set(requires, perKey);
      }

      if (checked) {
        return true;
      }
    }
  }

  return false;
}

/** Whether anon or public holds any privilege on the table or a column. */
const anonHolds = (table: {
  readonly grants: readonly { readonly role: string }[];
  readonly columnGrants?: readonly { readonly role: string }[];
}): boolean =>
  [...table.grants, ...(table.columnGrants ?? [])].some((grant) =>
    ["anon", "public"].includes(grant.role.toLowerCase()),
  );

const USER_METADATA = /\buser_metadata\b/i;

/**
 * Whether splinter's security advisor runs in this doctor run, so its
 * `rls_references_user_metadata` lint reports the policy text.
 */
const advisorCoversPolicyText = (context: DoctorContext): boolean =>
  context.advisors !== undefined &&
  !("skipped" in context.advisors) &&
  context.codes?.includes("BS100") === true;

/** Privileges an API role never needs on a table. */
const NEEDLESS = ["TRUNCATE", "REFERENCES", "TRIGGER"] as const;

const policyText = (policy: CatalogPolicy): string =>
  withoutStrings(`${policy.using ?? ""} ${policy.check ?? ""}`);

/** A permissive policy lets `role` run `command` on the table. */
const allows = (
  table: CatalogTable,
  command: (typeof COMMANDS)[number],
  role: string,
): boolean =>
  table.policies.some(
    (policy) =>
      policy.permissive &&
      (policy.command === "all" || policy.command === command) &&
      appliesTo(policy, role),
  );

/** Policy commands on `storage.objects` the SQL files create, by policy name. */
function storagePolicies(context: DoctorContext): Map<string, string> {
  const commands = new Map<string, string>();

  const pattern =
    /create\s+policy\s+("(?:[^"]|"")+"|\S+)\s+on\s+"?storage"?\s*\.\s*"?objects"?\b([^;]*)/gi;

  for (const file of context.sqlFiles ?? []) {
    for (const match of withoutStrings(file.text).matchAll(pattern)) {
      const name = match[1]!;

      if (commands.has(name)) {
        continue;
      }

      const command = /\bfor\s+(select|insert|update|delete|all)\b/i.exec(
        match[2]!,
      )?.[1];

      commands.set(name, command?.toLowerCase() ?? "all");
    }
  }

  return commands;
}

export const POLICY_RULES: readonly Rule[] = [
  {
    code: "BS109",
    severity: "warning",
    title: "auth.role() in a policy or function",
    description:
      "Supabase deprecated `auth.role()`. Scope the policy with `to authenticated`, or read the claim with `(select auth.jwt() ->> 'role')`.",
    check: (context) => {
      const findings: FindingInput[] = [];

      for (const table of catalogOf(context).tables) {
        for (const policy of table.policies) {
          if (!AUTH_ROLE.test(policyText(policy))) {
            continue;
          }

          findings.push({
            message: `Policy "${policy.name}" on ${qualified(table)} calls auth.role(), which Supabase deprecated. Use \`to authenticated\` on the policy, or \`(select auth.jwt() ->> 'role')\`.`,
            target: `${qualified(table)}.${policy.name}`,
            object: policyObject(table, policy),
          });
        }
      }

      const bodies = new Map(policyHelpers(context));

      for (const fn of context.snapshot.generator.functions) {
        if (!context.config.schemas.includes(fn.schema) || !fn.definition) {
          continue;
        }

        bodies.set(`${fn.schema}.${fn.name}`, withoutStrings(fn.definition));
      }

      for (const [name, body] of bodies) {
        if (!AUTH_ROLE.test(body)) {
          continue;
        }

        const dot = name.indexOf(".");
        findings.push({
          message: `${name} calls auth.role(), which Supabase deprecated. Read \`auth.jwt() ->> 'role'\` instead.`,
          target: name,
          object: {
            kind: "function",
            schema: name.slice(0, dot),
            name: name.slice(dot + 1),
          },
        });
      }

      return findings;
    },
  },
  {
    code: "BS110",
    severity: "warning",
    title: "Update policy without a select policy or with check",
    description:
      "An update has to find the rows first, so without a select policy for the same role it matches no rows and reports success. Without `with check`, Postgres checks the new row against `using`, which hides whether moving a row to another owner or tenant is allowed.",
    check: (context) =>
      exposed(context).flatMap((table) => {
        if (!table.rls) {
          return [];
        }

        return table.policies.flatMap((policy): FindingInput[] => {
          if (!policy.permissive || policy.command !== "update") {
            return [];
          }

          const roles =
            policy.roles.length === 0 || policy.roles.includes("public")
              ? ["anon", "authenticated"]
              : policy.roles;

          const blind = roles.filter((role) => !allows(table, "select", role));
          const target = `${qualified(table)}.${policy.name}`;

          if (blind.length > 0) {
            return [
              {
                message: `Policy "${policy.name}" on ${qualified(table)} allows update for ${blind.join(", ")}, but no select policy does, so updates match no rows without an error. Add a select policy for ${blind.join(", ")}.`,
                target,
                object: policyObject(table, policy),
              },
            ];
          }

          if (policy.check !== null) {
            return [];
          }

          return [
            {
              severity: "info",
              message: `Policy "${policy.name}" on ${qualified(table)} has no \`with check\`, so Postgres checks updated rows against \`using\`. State the rule for the new row with \`with check (...)\`.`,
              target,
              object: policyObject(table, policy),
            },
          ];
        });
      }),
  },
  {
    code: "BS111",
    severity: "warning",
    title: "API roles hold privileges they don't use",
    description:
      "`anon` and `authenticated` never need `truncate`, `references` or `trigger`, and `truncate` skips RLS. A grant to `anon` on a table no policy opens to it does nothing except list the table in the Data API schema.",
    check: (context) =>
      exposed(context).flatMap((table) => {
        if (table.kind !== "table") {
          return [];
        }

        const findings: FindingInput[] = [];

        for (const role of ["anon", "authenticated"] as const) {
          const privileges = new Set(
            table.grants
              .filter((grant) => grant.role === role)
              .flatMap((grant) => grant.privileges),
          );

          const needless = NEEDLESS.filter((privilege) =>
            privileges.has(privilege),
          );

          if (needless.length > 0) {
            findings.push({
              message: `${role} has ${needless.join(", ").toLowerCase()} on ${qualified(table)}. \`truncate\` bypasses RLS. Run \`revoke ${needless.join(", ").toLowerCase()} on table ${qualified(table)} from ${role};\`.`,
              target: `${qualified(table)}:${role}`,
              object: tableObject(table),
            });
          }

          if (role !== "anon" || !table.rls) {
            continue;
          }

          const unused = COMMANDS.filter(
            (command) =>
              privileges.has(command.toUpperCase()) &&
              !allows(table, command, role),
          );

          if (unused.length > 0) {
            findings.push({
              severity: "info",
              message: `anon has ${unused.join(", ")} on ${qualified(table)}, but no policy allows it for anon, so the grant only lists the table in the Data API schema. Run \`revoke ${unused.join(", ")} on table ${qualified(table)} from anon;\`.`,
              target: `${qualified(table)}:anon:unused`,
              object: tableObject(table),
            });
          }
        }

        return findings;
      }),
  },
  {
    code: "BS112",
    severity: "warning",
    title: "Exposed security definer function that doesn't check the caller",
    description:
      "A `security definer` function in an exposed schema runs as its owner, past RLS, and the Data API serves it at `/rpc`. When anon or authenticated may execute it and its body never reads `auth.uid()` or `auth.jwt()`, any caller gets the owner's access. Check the caller, revoke `execute`, or move it to a schema the API doesn't expose.",
    check: (context) =>
      (context.snapshot.extras.functions ?? []).flatMap(
        (fn): FindingInput[] => {
          if (
            !fn.securityDefiner ||
            !context.config.schemas.includes(fn.schema)
          ) {
            return [];
          }

          const callers = fn.execute ?? [];

          if (callers.length === 0) {
            return [];
          }

          const body = functionBody(context, fn.schema, fn.name);

          if (
            body === undefined ||
            callsAccessCheck(
              context,
              body,
              context.config.authorization?.requires ?? [],
            )
          ) {
            return [];
          }

          return [
            {
              message: `${fn.schema}.${fn.name}(${fn.signature}) is security definer, ${callers.join(" and ")} may execute it through /rpc, and it never checks auth.uid() or auth.jwt(). Check the caller, run \`revoke execute on function ${fn.schema}.${fn.name}(${fn.signature}) from ${callers.join(", ")};\`, or move it to a private schema.`,
              target: `${fn.schema}.${fn.name}`,
              object: functionObject(fn),
            },
          ];
        },
      ),
  },
  {
    code: "BS113",
    severity: "info",
    title: "Storage upload policy without the upsert policies",
    description:
      "An upload with `upsert: true` (`x-upsert`) needs `select` and `update` policies on `storage.objects` besides `insert`; without them, replacing an existing file fails with a 403. Doctor reads the policies in `supabase/schemas` and the migrations.",
    check: (context) => {
      const commands = new Set(storagePolicies(context).values());

      if (!commands.has("insert") || commands.has("all")) {
        return [];
      }

      const missing = (["select", "update"] as const).filter(
        (command) => !commands.has(command),
      );

      if (missing.length === 0) {
        return [];
      }

      return [
        {
          message: `storage.objects has an insert policy but no ${missing.join(" or ")} policy, so uploads with \`upsert: true\` fail with 403 when the file exists. Add ${missing.join(" and ")} policies with the same bucket and path check.`,
          target: "storage.objects",
        },
      ];
    },
  },
  {
    code: "BS114",
    severity: "error",
    title: "Policy helper reads user_metadata",
    description:
      "Users can change their own `raw_user_meta_data` with `auth.updateUser()`, so a policy or a helper that reads `user_metadata` to decide access lets them grant themselves rights. Read `app_metadata`, which only the service role can write. This checks the functions policies call, and the policy text itself unless the security advisor (BS100) runs in the same doctor run, since splinter's `rls_references_user_metadata` reports the policy text then.",
    check: (context) => [
      ...(advisorCoversPolicyText(context)
        ? []
        : exposed(context).flatMap((table) =>
            table.policies
              .filter((policy) =>
                USER_METADATA.test(
                  `${policy.using ?? ""} ${policy.check ?? ""}`,
                ),
              )
              .map((policy): FindingInput => ({
                message: `Policy "${policy.name}" on ${qualified(table)} reads user_metadata, which users can write themselves. Read \`(select auth.jwt()) -> 'app_metadata'\` instead.`,
                target: `${qualified(table)}.${policy.name}`,
                object: policyObject(table, policy),
              })),
          )),
      ...[...policyHelpers(context).keys()].flatMap((name): FindingInput[] => {
        const dot = name.indexOf(".");

        // The claim is always a string literal, which the helper bodies blank out.
        const body = functionBody(
          context,
          name.slice(0, dot),
          name.slice(dot + 1),
        );

        if (!body || !USER_METADATA.test(body)) {
          return [];
        }

        return [
          {
            message: `${name} reads user_metadata, which users can write themselves, and policies call it. Read \`auth.jwt() -> 'app_metadata'\` instead.`,
            target: name,
            object: {
              kind: "function",
              schema: name.slice(0, dot),
              name: name.slice(dot + 1),
            },
          },
        ];
      }),
    ],
  },
  {
    code: "BS115",
    severity: "warning",
    title: "Table without a policy still granted to the Data API",
    description:
      "A table with RLS on and no permissive policy for `anon` or `authenticated` answers every Data API request with no rows or a denied write, yet a grant lists it in the API schema. Under `blocks['grants'].options.fromPolicies`, `better-supabase upgrade` revokes these grants and keeps `service_role`; until the migration is applied, doctor reports the live grants. Tables in `expose` are skipped.",
    check: (context) =>
      exposed(context).flatMap((table): FindingInput[] => {
        if (table.kind !== "table" || !table.rls) {
          return [];
        }

        const options = configFor(
          context.config.tables,
          table.schema,
          table.name,
        );

        if (options?.exclude || options?.serviceRole) {
          return [];
        }

        if (
          context.config.expose[qualified(table)] ??
          context.config.expose[table.name]
        ) {
          return [];
        }

        const roles = (["anon", "authenticated"] as const).filter((role) =>
          table.grants.some(
            (grant) =>
              (grant.role === role || grant.role === "PUBLIC") &&
              grant.privileges.length > 0,
          ),
        );

        if (roles.length === 0) {
          return [];
        }

        if (
          table.policies.some(
            (policy) =>
              policy.permissive &&
              roles.some((role) => appliesTo(policy, role)),
          )
        ) {
          return [];
        }

        return [
          {
            message: `${qualified(table)} has RLS on and no permissive policy for ${roles.join(" or ")}, but ${roles.join(" and ")} still hold grants on it. Run \`revoke all on table ${qualified(table)} from public, anon, authenticated;\`, or set \`blocks['grants'].options.fromPolicies\` and run \`better-supabase upgrade\` so the migration revokes it.`,
            target: qualified(table),
            object: tableObject(table),
          },
        ];
      }),
  },
  {
    code: "BS116",
    severity: "warning",
    title:
      "Security definer function open to the API roles without being exposed",
    description:
      "Postgres grants `execute` on a new function to `public`, so a `security definer` function in an exposed schema is callable at `/rpc` by `anon` and `authenticated` unless it is revoked. When no `expose` entry lists it and no policy calls it, nothing in the project says the API roles should reach it. Doctor never revokes it; list it in `expose` with the roles that call it, or revoke `execute` from `public`, `anon` and `authenticated` and grant it back to those roles.",
    check: (context) => {
      const schemas = exposedSchemas(context);

      const listed = new Set([
        ...Object.keys(context.config.exposeFunctions).map((signature) => {
          const name = signature.slice(0, signature.indexOf("(")).trim();

          return name.includes(".") ? name : `public.${name}`;
        }),
      ]);

      // Helpers a policy calls only through another helper, and the functions
      // triggers run, count as uses as well.
      const inPolicies = new Set([
        ...catalogOf(context).tables.flatMap((table) =>
          table.policies.flatMap((policy) => policy.functions ?? []),
        ),
        ...policyHelpers(context).keys(),
        ...catalogOf(context).tables.flatMap((table) =>
          table.triggers.map((trigger) => trigger.function),
        ),
      ]);

      const providerHelpers = providerFunctionPatterns(
        context.config.authorization?.functions,
      );

      return (context.snapshot.extras.functions ?? []).flatMap(
        (fn): FindingInput[] => {
          const name = `${fn.schema}.${fn.name}`;
          const callers = fn.execute ?? [];

          if (
            !fn.securityDefiner ||
            !schemas.includes(fn.schema) ||
            callers.length === 0 ||
            listed.has(name) ||
            inPolicies.has(name) ||
            providerHelpers.some((pattern) => pattern.test(name))
          ) {
            return [];
          }

          return [
            {
              message: `${name}(${fn.signature}) is security definer, ${callers.join(" and ")} may execute it through /rpc, and no \`expose\` entry or policy uses it. Run \`revoke all on function ${name}(${fn.signature}) from public, anon, authenticated;\`, then \`grant execute on function ${name}(${fn.signature}) to <the roles that call it>;\`, or list it in \`expose\`.`,
              target: name,
              object: functionObject(fn),
            },
          ];
        },
      );
    },
  },
  {
    code: "BS117",
    severity: "warning",
    title: "Policy without a role",
    description:
      "A policy without `to`, or with `to public`, applies to `public`, which is every role, `anon` included. Postgres then evaluates it for requests it was never meant for, and a later change to its expression can open the table to signed-out users. Name the roles with `to authenticated` (or `to anon, authenticated`). Restrictive policies only narrow access, so they are skipped.",
    check: (context) =>
      catalogOf(context).tables.flatMap((table) =>
        table.policies
          .filter(
            (policy) =>
              policy.permissive &&
              (policy.roles.length === 0 || policy.roles.includes("public")),
          )
          .map((policy): FindingInput => ({
            // Without a privilege anon fails before the policy runs.
            ...(anonHolds(table) ? {} : { severity: "info" as const }),
            message: `Policy "${policy.name}" on ${qualified(table)} applies to public (no \`to\` role, or \`to public\`), which is every role, anon included. Recreate it with \`to authenticated\`, or list the roles that need it.`,
            target: `${qualified(table)}.${policy.name}`,
            object: policyObject(table, policy),
          })),
      ),
  },
  {
    code: "BS215",
    severity: "warning",
    title: "Policy calls a helper per row that could run once",
    description:
      "A call such as `current_tenant_id()` takes no column of the row, so its result is the same for every row. Wrapped as `(select current_tenant_id())`, Postgres runs it once per statement as an InitPlan. Splinter's `auth_rls_initplan` covers `auth.*` calls; this covers your own helpers. A set-returning helper belongs in `col = any(array(select fn()))`, not `col in (select fn())` (BS246).",
    check: (context) => {
      const volatility = new Map(
        (context.snapshot.extras.functions ?? []).map((fn) => [
          `${fn.schema}.${fn.name}`,
          fn.volatility,
        ]),
      );

      return exposed(context).flatMap((table) => {
        if (!table.rls) {
          return [];
        }

        return table.policies.flatMap((policy): FindingInput[] => {
          const text = policyText(policy);

          const bare = (policy.functions ?? []).filter((name) => {
            const dot = name.indexOf(".");
            const schema = name.slice(0, dot);

            if (schema === "auth" || volatility.get(name) === "immutable") {
              return false;
            }

            return new RegExp(
              `(?<!\\bselect\\s+)(?<![\\w."])(?:"?${escape(schema)}"?\\.)?"?${escape(name.slice(dot + 1))}"?\\s*\\(\\s*\\)`,
              "i",
            ).test(text);
          });

          if (bare.length === 0) {
            return [];
          }

          return [
            {
              message: `Policy "${policy.name}" on ${qualified(table)} calls ${bare.map((name) => `${name}()`).join(", ")} without \`(select ...)\`, so it runs once per row. Write \`(select ${bare[0]}())\`.`,
              target: `${qualified(table)}.${policy.name}`,
              object: policyObject(table, policy),
            },
          ];
        });
      });
    },
  },
  {
    // supabase/splinter#226 proposes this check as a splinter lint. Retire it
    // once a pinned splinter release reports the same policies. PermDock's
    // PD146 is the same check for its helpers.
    code: "BS246",
    severity: "warning",
    title: "Policy set test that can't use its index",
    description:
      "`col in (select fn())` in a policy stays a hashed SubPlan that filters every row the scan reads, because Postgres never turns a sublink in a security qual into a join. `col = any(array(select fn()))` runs `fn()` once as an InitPlan and becomes an index condition on `col`. Both forms return the same rows. On Postgres 17 with 500,000 rows over 200 tenants, an unfiltered count as a member of one tenant took 35 ms and 24,165 buffers in the first form and 0.8 ms and 2,518 buffers in the second. Reported only when an index leads with the column: without one the hashed form is the faster one (BS247).",
    check: (context) =>
      policyMemberships(context, setMemberships).flatMap(
        ({ table, policy, column, found, indexed }): FindingInput[] =>
          indexed
            ? [
                {
                  message: `Policy "${policy.name}" on ${qualified(table)} tests \`${found.text}\`, which Postgres runs as a filter over every row the scan reads. Write \`${found.column} = any(array(select ${found.call}))\`, so the set becomes an index condition on the index that leads with ${column}.`,
                  target: `${qualified(table)}.${policy.name}.${column}`,
                  object: policyObject(table, policy),
                },
              ]
            : [],
      ),
  },
  {
    // PermDock's PD147 is the same check for its helpers.
    code: "BS247",
    severity: "warning",
    title: "Policy set test without an index",
    description:
      "`col = any(array(select fn()))` in a policy is fast only when an index leads with `col`. Without one, Postgres compares every row with each element of the array: on 200,000 rows, 1,000 ids took 427 ms in that form against 21 ms for the hashed `col in (select fn())`. Add an index that leads with the column. Generated tenant tables come with one.",
    check: (context) =>
      policyMemberships(context, arrayMemberships).flatMap(
        ({ table, policy, column, found, indexed }): FindingInput[] =>
          indexed
            ? []
            : [
                {
                  message: `Policy "${policy.name}" on ${qualified(table)} tests \`${found.text}\`, and no index leads with ${column}, so Postgres compares every row with each id in the array. Add one: create index on ${qualified(table)} (${column});`,
                  target: `${qualified(table)}.${policy.name}.${column}`,
                  object: policyObject(table, policy),
                },
              ],
      ),
  },
  {
    code: "BS119",
    severity: "warning",
    title: "Partner check in a tenant table policy",
    description:
      "partner_tenant_ids and partner_can belong on partners, partner_members and partner_scopes. A tenant data table that calls either exposes every column the policy can see. Partners read tenant metadata through partner_tenants().",
    check: (context) => {
      const allowed = new Set([
        "partners",
        "partner_members",
        "partner_scopes",
      ]);

      return exposed(context).flatMap((table) => {
        if (allowed.has(table.name)) {
          return [];
        }

        return table.policies.flatMap((policy): FindingInput[] => {
          const text = policyText(policy);

          if (!/partner_tenant_ids\s*\(|partner_can\s*\(/.test(text)) {
            return [];
          }

          return [
            {
              message: `Policy "${policy.name}" on ${qualified(table)} calls partner_tenant_ids or partner_can. Tenant data tables must not. Read partner metadata through better_supabase.partner_tenants().`,
              target: `${qualified(table)}.${policy.name}`,
              object: policyObject(table, policy),
            },
          ];
        });
      });
    },
  },
];
