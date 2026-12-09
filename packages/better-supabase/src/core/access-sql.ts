import type { AuthorizationFunctions } from "../config/authorization.ts";
import type { AccessPolicySql } from "../schema/types.ts";
import type { TemplateToken } from "./sql-template-tokens.ts";

import { tokenizeTemplate } from "./sql-template-tokens.ts";
import { sqlString } from "./template.ts";

const SCOPE = /^[a-z][a-z0-9_]*$/;

/** Whether `name` can be a scope: it is put unquoted into templates. */
export const isScopeName = (name: string): boolean => SCOPE.test(name);

/** The placeholders each authorization template may use. */
export const TEMPLATE_PLACEHOLDERS: Readonly<
  Record<keyof AuthorizationFunctions, readonly string[]>
> = {
  idsWith: ["permission", "scope", "sessionKind"],
  isPlatform: ["permission", "sessionKind"],
  idsReaching: ["permission", "scope", "sessionKind"],
  idsWithFor: ["user", "permission", "scope", "sessionKind"],
  isPlatformFor: ["user", "permission", "sessionKind"],
  memberIds: ["scope"],
  memberIdsFor: ["user", "scope"],
  teamIdsOf: ["user"],
  canAssign: ["role", "roles", "tenant", "scope", "sessionKind"],
  canAssignFor: ["user", "role", "roles", "tenant", "scope", "sessionKind"],
  roleIn: ["role", "tenant", "scope", "sessionKind"],
  permissionsFor: ["user", "tenant", "scope", "sessionKind"],
  isApprover: ["kind", "subject", "tenant", "requester", "approvers", "scope"],
  isApproverMany: ["requests", "scope"],
  holdersOf: ["permission", "tenant", "scope", "sessionKind"],
  actorMayWrite: [],
  permitted: ["permission", "id", "tenant", "resource", "scope", "sessionKind"],
  rowsWith: ["permission", "resource", "ids", "sessionKind"],
  rowsWithFor: ["user", "permission", "resource", "ids", "sessionKind"],
  roleOn: ["user", "resource", "id"],
  portalSubjects: ["action"],
  portalParties: [],
  subject: [],
  subjectForTenant: ["tenant", "scope"],
  bootstrapPermissions: ["tenant", "scope"],
  approverFor: ["kind", "id", "requester", "tenant"],
  managedUsers: ["tenant"],
  canIn: ["permission", "tenant", "scope", "sessionKind"],
  tenantsWithPlan: ["plan", "scope"],
};

/**
 * Whether a provider's `approverFor` template names the request, its requester
 * or its tenant. A template that names none of them is not read (ADR 1172).
 */
export const approverForNamesRequest = (template: string): boolean =>
  /\{(?:id|requester|tenant)\}/.test(template);

/** The Postgres types a scope's ids can have. */
export const SCOPE_ID_TYPES: readonly string[] = [
  "uuid",
  "text",
  "bigint",
  "integer",
];

/**
 * What is wrong with a provider's scopes: an unknown tenant scope or parent, a
 * parent cycle, an id type outside `SCOPE_ID_TYPES`, or a tenant scope without
 * one.
 */
export function scopeProblems(provider: {
  readonly scopes: readonly {
    readonly name: string;
    readonly idType?: string | undefined;
    readonly parent?: string | undefined;
  }[];
  readonly tenantScope: string;
}): string[] {
  const problems: string[] = [];
  const byName = new Map(provider.scopes.map((scope) => [scope.name, scope]));

  for (const scope of provider.scopes) {
    if (scope.idType !== undefined && !SCOPE_ID_TYPES.includes(scope.idType)) {
      problems.push(
        `scope "${scope.name}" has idType "${scope.idType}"; use ${SCOPE_ID_TYPES.join(", ")}`,
      );
    }

    if (scope.parent !== undefined && !byName.has(scope.parent)) {
      problems.push(
        `scope "${scope.name}" has parent "${scope.parent}", which is not a scope`,
      );
    }
  }

  const cyclic = new Set<string>();

  for (const scope of provider.scopes) {
    const seen = new Set<string>();
    let current: string | undefined = scope.name;

    while (current !== undefined && !seen.has(current)) {
      seen.add(current);
      current = byName.get(current)?.parent;
    }

    if (current !== undefined && !cyclic.has(current)) {
      for (const name of seen) {
        cyclic.add(name);
      }

      problems.push(`scope "${current}" is its own ancestor (a parent cycle)`);
    }
  }

  const tenant = byName.get(provider.tenantScope);

  if (tenant === undefined) {
    problems.push(`tenantScope "${provider.tenantScope}" is not a scope`);
  } else if (tenant.idType === undefined) {
    problems.push(`tenant scope "${tenant.name}" has no idType`);
  }

  return problems;
}

const CALL_KEYWORDS = new Set([
  "all",
  "and",
  "any",
  "array",
  "as",
  "cast",
  "coalesce",
  "exists",
  "from",
  "greatest",
  "in",
  "is",
  "least",
  "not",
  "nullif",
  "on",
  "or",
  "row",
  "select",
  "some",
  "values",
  "when",
  "where",
]);

/**
 * What makes a template unsafe to put into generated SQL: a dollar-quote tag, a
 * `;`, a comment, an unterminated string, quoted identifier or comment, a stray
 * `{`, or a function call without a schema. Strings and quoted identifiers are
 * read whole, so what is inside them never counts.
 */
export function templateProblems(template: string): string[] {
  const tokens = tokenizeTemplate(template);
  const problems: string[] = [];
  const seen = new Set<string>();

  const report = (problem: string): void => {
    if (!seen.has(problem)) {
      seen.add(problem);
      problems.push(problem);
    }
  };

  let code: TemplateToken[] = [];

  for (const token of tokens) {
    const last = code.at(-1);

    const glued =
      (token.kind === "word" || token.kind === "placeholder") &&
      (last?.kind === "word" || last?.kind === "placeholder") &&
      !(last.kind === "word" && last.quoted);

    if (glued) {
      code[code.length - 1] = {
        kind: "word",
        text: last.text + token.text,
        quoted: false,
      };
    } else if (token.kind === "placeholder") {
      code.push({ kind: "word", text: token.text, quoted: false });
    } else {
      code.push(token);
    }
  }

  code = code.filter((token) => token.kind !== "space");

  for (const [position, token] of code.entries()) {
    switch (token.kind) {
      case "dollar": {
        report(`contains "${token.text}"`);
        break;
      }

      case "comment": {
        report(`contains "${token.text.startsWith("--") ? "--" : "/*"}"`);
        break;
      }

      case "error": {
        report(
          token.text === "{"
            ? 'contains a "{" that is not a {name} placeholder'
            : `contains an unterminated ${token.text.startsWith("/*") ? "comment" : token.text.startsWith('"') ? "identifier" : "string"}`,
        );
        break;
      }

      case "punct": {
        if (token.text === ";") {
          report('contains ";"');
        }

        break;
      }

      case "word": {
        const next = code[position + 1];
        const previous = code[position - 1];

        if (
          next?.kind === "punct" &&
          next.text === "(" &&
          !(previous?.kind === "punct" && [".", ":"].includes(previous.text)) &&
          (token.quoted || !CALL_KEYWORDS.has(token.text.toLowerCase()))
        ) {
          report(`calls ${token.text}() without a schema`);
        }

        break;
      }

      case "string":
      case "placeholder":
      case "space": {
        break;
      }

      default: {
        token satisfies never;
      }
    }
  }

  return problems;
}

/**
 * Problems with one provider template: an unknown name, a placeholder it does
 * not take, or SQL that is not safe to inline. Empty when the template is
 * fine.
 */
function isTemplateName(
  name: string,
): name is keyof typeof TEMPLATE_PLACEHOLDERS {
  return Object.hasOwn(TEMPLATE_PLACEHOLDERS, name);
}

export function templatePlaceholderProblems(
  name: string,
  template: string,
): readonly string[] {
  if (!isTemplateName(name)) {
    return [`functions.${name} is not a known template`];
  }

  const allowed = TEMPLATE_PLACEHOLDERS[name];
  const problems: string[] = [];

  const takes =
    allowed.length === 0
      ? "no placeholders"
      : allowed.map((key) => `{${key}}`).join(", ");

  for (const placeholder of templatePlaceholders(template)) {
    if (!allowed.includes(placeholder)) {
      problems.push(
        `functions.${name} uses {${placeholder}}; it takes ${takes}`,
      );
    }
  }

  for (const problem of templateProblems(template)) {
    problems.push(`functions.${name}: the template ${problem}`);
  }

  return problems;
}

/** The `{name}` placeholders in a template. */
export const templatePlaceholders = (template: string): string[] => [
  ...new Set([...template.matchAll(/\{(\w+)\}/g)].map((match) => match[1]!)),
];

/**
 * Fills a template's `{name}` placeholders. `where` names the setting in the
 * error for a placeholder `values` doesn't have.
 */
export function fillTemplate(
  where: string,
  template: string,
  values: Readonly<Record<string, string>>,
): string {
  const problems = templateProblems(template);

  if (problems.length > 0) {
    throw new TypeError(`${where}: the template ${problems.join(", ")}`);
  }

  return template.replaceAll(/\{(\w+)\}/g, (match, name: string) => {
    const value =
      values[name] ??
      (name === "sessionKind"
        ? "better_supabase.support_session_kind()"
        : undefined);

    if (value === undefined) {
      throw new TypeError(
        `${where}: ${match} is not available here. Use ${Object.keys(values)
          .map((key) => `{${key}}`)
          .join(", ")}`,
      );
    }

    return value;
  });
}

/**
 * The `schema.name` of every schema-qualified function a template calls, with
 * `{scope}` filled.
 */
export function templateFunctions(template: string, scope?: string): string[] {
  const filled =
    scope === undefined ? template : template.replaceAll("{scope}", scope);

  return [
    ...new Set(
      [
        ...filled.matchAll(
          /(?<![\w$."])"?([a-z_][\w$]*)"?\s*\.\s*"?([a-z_{][\w${}]*)"?\s*\(/gi,
        ),
      ]
        .map((match) => `${match[1]!}.${match[2]!}`)
        // Supabase's own function, which every role can run.
        .filter((name) => name !== "auth.uid"),
    ),
  ];
}

/** A resource name as `{resource}` in a function name stands for it. */
const RESOURCE_NAME = "[a-z_][a-z0-9_]*";

const resourcePattern = (name: string): RegExp =>
  new RegExp(
    `^${name
      .split("{resource}")
      .map((part) => part.replaceAll(/[$.]/g, String.raw`\$&`))
      .join(RESOURCE_NAME)}$`,
    "i",
  );

/**
 * Whether two function names, such as one a template calls and one
 * `authorization.requires` lists, name the same function. `{resource}` in
 * either matches any resource name: `authz.{resource}_ids` matches
 * `authz.customers_ids`.
 */
export function sameTemplateFunction(left: string, right: string): boolean {
  if (left.toLowerCase() === right.toLowerCase()) {
    return true;
  }

  return (
    (left.includes("{resource}") && resourcePattern(left).test(right)) ||
    (right.includes("{resource}") && resourcePattern(right).test(left))
  );
}

/** What a bucket or topic access policy decides with. */
export interface AccessTarget {
  /** `tenant` (default), `platform`, or with `sql` any scope its templates take. */
  readonly scope?: string;
  /** `"provider"` is replaced with `authorization.functions` by `gen`. */
  readonly sql?: AccessPolicySql | "provider";
}

/**
 * `target` with `sql: "provider"` replaced by the provider's `idsWith` and
 * `isPlatform`. `where` names the policy in the error when there is no
 * provider.
 */
export function resolveProviderSql<T extends AccessTarget>(
  where: string,
  target: T,
  functions: AuthorizationFunctions | undefined,
): T {
  if (target.sql !== "provider") {
    return target;
  }

  if (functions === undefined) {
    throw new TypeError(
      `${where}: sql "provider" needs \`authorization\` in better-supabase.config.ts`,
    );
  }

  return {
    ...target,
    sql: { idsWith: functions.idsWith, isPlatform: functions.isPlatform },
  };
}

/**
 * The SQL condition for one permission key of an access policy. `id` is the
 * text expression holding the scope id, compared as text so a malformed path
 * never raises a cast error. Without `sql` it calls the access contract
 * (`tenant_ids_with`, `is_platform`); with it, the templates.
 */
export function accessCheck(
  where: string,
  target: AccessTarget,
  key: string,
  id: string | undefined,
): string {
  if (key === "") {
    throw new TypeError(`${where}: a permission key is empty`);
  }

  const scope = target.scope ?? "tenant";
  const permission = sqlString(key);

  if (target.sql === "provider") {
    throw new TypeError(
      `${where}: sql "provider" needs the config's authorization provider; write the policy with \`better-supabase gen\` or pass its templates`,
    );
  }

  if (!target.sql) {
    if (scope === "platform") {
      return `(select better_supabase.is_platform(${permission}))`;
    }

    if (scope !== "tenant") {
      throw new TypeError(
        `${where}: scope "${scope}" needs sql templates; without them use "tenant" or "platform"`,
      );
    }

    if (id === undefined) {
      throw new TypeError(`${where}: scope "tenant" needs a segment`);
    }

    return `${id} in (select t::text from better_supabase.tenant_ids_with(${permission}) t)`;
  }

  if (scope === "platform") {
    return `(select ${fillTemplate(`${where} sql.isPlatform`, target.sql.isPlatform, { permission })})`;
  }

  if (!isScopeName(scope)) {
    throw new TypeError(`${where}: invalid scope "${scope}"`);
  }

  if (id === undefined) {
    throw new TypeError(`${where}: scope "${scope}" needs a segment`);
  }

  return `${id} in (select t.id::text from ${fillTemplate(`${where} sql.idsWith`, target.sql.idsWith, { permission, scope })} as t(id))`;
}
