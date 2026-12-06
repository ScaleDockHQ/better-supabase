import type {
  AuthorizationPermissionFilter,
  AuthorizationProvider,
  ResolvedConfig,
} from "../../config/index.ts";
import type { ResolvedShares } from "../../config/shares.ts";
import type { CatalogFunction, CatalogTable } from "../introspect/types.ts";
import type { DoctorContext, FindingInput } from "./rules.ts";

import { tenantNameOf } from "../../config/index.ts";
import { resolveShares } from "../../config/shares.ts";
import { providerLabel } from "../authorization.ts";
import { bodyOf, list, obj, str, strings } from "../schema-reader/ast.ts";
import { parseStatements } from "../schema-reader/index.ts";
import { walk } from "../schema-reader/walk.ts";
import { catalogOf, qualified } from "./shared.ts";

/** Functions that read who the caller is, so two holders can get different rows. */
const IDENTITY = new Set([
  "current_setting",
  "current_user_id",
  "session_user",
  "current_user",
]);

/**
 * The keywords among `current_date`, `current_user` and the like that name a
 * role.
 */
const CALLER_VALUES = new Set([
  "SVFOP_CURRENT_ROLE",
  "SVFOP_CURRENT_USER",
  "SVFOP_USER",
  "SVFOP_SESSION_USER",
]);

/** The library's schema: a helper there that passes needs no listing. */
const LIBRARY_SCHEMA = "better_supabase";

/** One function call in a body: its name parts and its arguments. */
interface BodyCall {
  readonly name: readonly string[];
  readonly args: readonly unknown[];
}

/** What a function body reads, from its parse tree. */
interface BodyReads {
  readonly relations: readonly { schema?: string; name: string }[];
  readonly calls: readonly BodyCall[];
  /** `current_user`, `session_user` and the like. */
  readonly identity: boolean;
}

async function readsOf(source: string): Promise<BodyReads | undefined> {
  let statements;

  try {
    statements = await parseStatements(source);
  } catch {
    return undefined;
  }

  const relations: { schema?: string; name: string }[] = [];
  const calls: BodyCall[] = [];
  const ctes = new Set<string>();
  let identity = false;

  walk(
    statements.map((statement) => statement.stmt),
    {
      CommonTableExpr: (node) => {
        if (node.ctename) {
          ctes.add(node.ctename);
        }
      },
      RangeVar: (node) => {
        if (node.relname) {
          relations.push({
            ...(node.schemaname ? { schema: node.schemaname } : {}),
            name: node.relname,
          });
        }
      },
      FuncCall: (node) => {
        calls.push({ name: strings(node.funcname), args: list(node.args) });
      },
      SQLValueFunction: (node) => {
        identity ||= CALLER_VALUES.has(String(node.op));
      },
    },
  );

  return {
    relations: relations.filter(
      (relation) => relation.schema !== undefined || !ctes.has(relation.name),
    ),
    calls,
    identity,
  };
}

/** The string a literal argument holds, through any `::type` cast. */
function literal(node: unknown): string | undefined {
  const cast = bodyOf(node, "TypeCast");

  if (cast !== undefined) {
    return literal(cast["arg"]);
  }

  return str(obj(bodyOf(node, "A_Const")?.["sval"])["sval"]);
}

/**
 * The elements of a one-dimensional array literal (`{a,"b c"}`), or `undefined`
 * for any other text and for one with a null or empty element.
 */
function arrayElements(text: string): readonly string[] | undefined {
  const trimmed = text.trim();

  if (!trimmed.startsWith("{") || !trimmed.endsWith("}")) {
    return undefined;
  }

  const inner = trimmed.slice(1, -1);

  if (inner.trim() === "") {
    return [];
  }

  const elements: string[] = [];
  let current = "";
  let quoted = false;
  let wasQuoted = false;

  const close = (): boolean => {
    const value = wasQuoted ? current : current.trim();

    // An unquoted NULL is a null element, which names no key.
    if (value === "" || (!wasQuoted && value.toLowerCase() === "null")) {
      return false;
    }

    elements.push(value);
    current = "";
    wasQuoted = false;

    return true;
  };

  for (let index = 0; index < inner.length; index += 1) {
    const char = inner.charAt(index);

    if (char === "\\") {
      index += 1;
      current += inner.charAt(index);
    } else if (char === '"') {
      quoted = !quoted;
      wasQuoted = true;
    } else if (quoted) {
      current += char;
    } else if (char === "{" || char === "}") {
      return undefined;
    } else if (char === ",") {
      if (!close()) {
        return undefined;
      }
    } else {
      current += char;
    }
  }

  return !quoted && close() ? elements : undefined;
}

/**
 * The keys a key argument names: one string literal, an `array[...]` of string
 * literals, or a `'{a,b}'::text[]` literal, through any cast. `undefined` when
 * the argument is anything else or an element isn't a string literal.
 */
function literalKeys(node: unknown): readonly string[] | undefined {
  const cast = bodyOf(node, "TypeCast");

  if (cast !== undefined) {
    const isArray = list(obj(cast["typeName"])["arrayBounds"]).length > 0;
    const text = literal(cast["arg"]);

    if (isArray && text !== undefined) {
      return arrayElements(text);
    }

    return literalKeys(cast["arg"]);
  }

  const array = bodyOf(node, "A_ArrayExpr");

  if (array !== undefined) {
    const elements = list(array["elements"]).map((element) =>
      bodyOf(element, "A_ArrayExpr") === undefined
        ? literal(element)
        : undefined,
    );

    return elements.every((element) => element !== undefined)
      ? elements
      : undefined;
  }

  const text = literal(node);

  return text === undefined ? undefined : [text];
}

/**
 * The parameter names that hold a function's tenant: the tenant column
 * (`organization_id`), with a `p_` or `_` prefix or without one.
 */
export function tenantParameterNames(column: string): readonly string[] {
  return [`p_${column}`, `_${column}`, column];
}

/** The tenant column whose parameter holds a shared function's tenant. */
export function shareTenantColumn(config: ResolvedConfig): string {
  return (
    config.sql.tenantColumn ??
    `${tenantNameOf(config.blocks) ?? "organization"}_id`
  );
}

/** What kind of expression `node` is, for a message. */
function expressionKind(node: unknown): string {
  if (bodyOf(node, "A_Const") !== undefined) {
    return "a literal";
  }

  if (bodyOf(node, "SubLink") !== undefined) {
    return "a subquery";
  }

  return node === undefined ? "missing" : "an expression";
}

/** How a tenant argument in a function body checks out. */
type TenantArgument =
  /** It is the shared function's own tenant parameter. */
  | { readonly kind: "own" }
  /** It is a parameter of a nested function, at this zero-based position. */
  | { readonly kind: "forwarded"; readonly position: number }
  | { readonly kind: "refused"; readonly problem: string };

/**
 * The parameter of `fn` that `node` names (`$1`, `fn.param`, or a bare
 * `p_param`/`_param`), or a problem. A bare name without the prefix could name
 * a column, which wins over a parameter in a SQL function.
 */
function parameterOf(
  node: unknown,
  fn: CatalogFunction,
): { readonly position: number } | { readonly problem: string } | undefined {
  const param = bodyOf(node, "ParamRef");

  if (param !== undefined) {
    const position = Number(param["number"]) - 1;

    return position >= 0 && position < fn.args.length
      ? { position }
      : { problem: `it is $${String(position + 1)}, which ${fn.name} lacks` };
  }

  const column = bodyOf(node, "ColumnRef");

  if (column === undefined) {
    return undefined;
  }

  const fields = strings(column["fields"]);
  const [first, second] = fields;

  const name =
    fields.length === 2 && first === fn.name
      ? second
      : fields.length === 1
        ? first
        : undefined;

  const position = fn.args.findIndex((arg) => arg.name === name);

  if (name === undefined || position === -1) {
    return { problem: `it is the column ${fields.join(".")}` };
  }

  if (fields.length === 1 && !name.startsWith("p_") && !name.startsWith("_")) {
    return {
      problem: `${name} could also name a column, which wins over a parameter in SQL. Write ${fn.name}.${name} or $${String(position + 1)}`,
    };
  }

  return { position };
}

/**
 * How `node`, a tenant argument in `fn`'s body, checks out. In the shared
 * function itself (`root`) it must be the tenant parameter. A nested function
 * may pass any of its parameters, and its caller's argument at that position is
 * then checked the same way.
 */
function tenantArgumentOf(
  node: unknown,
  fn: CatalogFunction,
  names: readonly string[],
  root: boolean,
): TenantArgument {
  const cast = bodyOf(node, "TypeCast");

  if (cast !== undefined) {
    return tenantArgumentOf(cast["arg"], fn, names, root);
  }

  const tenant = fn.args.find((arg) => names.includes(arg.name));
  let expected = `only a parameter of ${fn.name} can carry the tenant of the shared function`;

  if (root) {
    expected =
      tenant === undefined
        ? `${fn.name} has no tenant parameter (${names.join(", ")})`
        : `the tenant parameter of ${fn.name} is ${tenant.name}`;
  }

  const found = parameterOf(node, fn);

  if (found === undefined) {
    return {
      kind: "refused",
      problem: `it is ${expressionKind(node)}, and ${expected}`,
    };
  }

  if ("problem" in found) {
    return { kind: "refused", problem: `${found.problem}, and ${expected}` };
  }

  if (!root) {
    return { kind: "forwarded", position: found.position };
  }

  const name = fn.args[found.position]?.name;

  return tenant !== undefined && name === tenant.name
    ? { kind: "own" }
    : {
        kind: "refused",
        problem: `it is the parameter ${name ?? ""}, and ${expected}`,
      };
}

/** The declared table `name` (an app key or `schema.name`) in the catalog. */
function tableNamed(
  tables: readonly CatalogTable[],
  name: string,
): CatalogTable | undefined {
  return tables.find(
    (table) => table.name === name || qualified(table) === name,
  );
}

const qualifiedFn = (fn: CatalogFunction): string => `${fn.schema}.${fn.name}`;

/** `name` or `schema.name`, as `schema.name` with `public` by default. */
export const qualifiedName = (name: string): string =>
  name.includes(".") ? name : `public.${name}`;

/** The schemas an unqualified name in `fn`'s body resolves through. */
function searchPathOf(fn: CatalogFunction): readonly string[] {
  return fn.searchPath === null
    ? [fn.schema, "public"]
    : fn.searchPath
        .split(",")
        .map((part) => part.trim().replaceAll('"', ""))
        .filter((part) => part !== "" && part !== "$user");
}

/** The result of checking one function, with the functions it calls. */
export interface ShareCheck {
  /** `schema.name`. */
  readonly name: string;
  /** Why a shared fill can't call it; empty when it can. */
  readonly reasons: readonly string[];
  /** The tables it and the functions it calls read, as `schema.name`. */
  readonly reads: readonly string[];
  /** The tables among those reads that the entry or the provider doesn't allow. */
  readonly outside: readonly string[];
  /** The literal keys it passes to the provider's `permissionFilters`. */
  readonly permissions: readonly string[];
  /**
   * The zero-based positions of its parameters that reach a permission filter's
   * tenant argument, which a caller must fill with its own tenant.
   */
  readonly forwardsTenant: readonly number[];
  /** Whether `sharedFunctions` lists it. */
  readonly listed: boolean;
  /** The functions it calls in the read schemas, checked the same way. */
  readonly calls: readonly ShareCheck[];
}

/** What `checkShareable` checks a function against. */
export interface ShareScope {
  readonly functions: readonly CatalogFunction[];
  readonly sources: Readonly<Record<string, string>> | undefined;
  /** `schema.name` of every `sharedFunctions` entry. */
  readonly listed: ReadonlySet<string>;
  /** The provider's `permissionFilters`, by `schema.name`. */
  readonly filters: Readonly<Record<string, AuthorizationPermissionFilter>>;
  /**
   * The entry's tables as `schema.name`. Without it, as for a candidate that
   * `sharedFunctions` doesn't list yet, a read must be a table the provider
   * shares per tenant.
   */
  readonly tables?: ReadonlySet<string>;
  /** `schema.name` of the tables the provider shares per tenant. */
  readonly tenantTables: ReadonlySet<string>;
  /**
   * The parameter names that hold a function's tenant, for a filter's
   * `tenantArgument` (`tenantParameterNames`).
   */
  readonly tenantParameters: readonly string[];
}

/** `scope` for a provider over a catalog. */
export function shareScope(
  provider: AuthorizationProvider | undefined,
  functions: readonly CatalogFunction[],
  tables: readonly CatalogTable[],
  sources: Readonly<Record<string, string>> | undefined,
  tenantColumn: string,
  shares?: ResolvedShares,
): ShareScope {
  const resolved =
    shares ??
    resolveShares({
      ...(provider === undefined ? {} : { authorization: provider }),
    });

  const tenantTables = new Set(
    Object.entries(resolved.tables).flatMap(([name, entry]) => {
      const found = tableNamed(tables, name);

      return entry.share.share === "tenant" && found ? [qualified(found)] : [];
    }),
  );

  return {
    functions,
    sources,
    listed: new Set(Object.keys(resolved.functions).map(qualifiedName)),
    filters: Object.fromEntries(
      Object.entries(provider?.permissionFilters ?? {}).map(
        ([name, filter]) => [qualifiedName(name), filter],
      ),
    ),
    tenantTables,
    tenantParameters: tenantParameterNames(tenantColumn),
  };
}

const PASSED: Omit<ShareCheck, "name" | "listed"> = {
  reasons: [],
  reads: [],
  outside: [],
  permissions: [],
  forwardsTenant: [],
  calls: [],
};

/**
 * Every reason a shared fill can't call `fn`, and the same check for each
 * function it calls. A function that calls itself is checked once.
 */
export async function checkShareable(
  fn: CatalogFunction,
  scope: ShareScope,
  seen: Set<string> = new Set<string>(),
  root = true,
): Promise<ShareCheck> {
  const name = qualifiedFn(fn);
  const listed = scope.listed.has(name);

  if (seen.has(name)) {
    return { name, listed, ...PASSED };
  }

  seen.add(name);

  const reasons: string[] = [];
  const reads = new Set<string>();
  const outside = new Set<string>();
  const permissions = new Set<string>();
  const forwards = new Set<number>();
  const calls: ShareCheck[] = [];

  const checkTenant = (
    args: readonly unknown[],
    callee: string,
    position: number,
  ): void => {
    const tenant = tenantArgumentOf(
      args[position],
      fn,
      scope.tenantParameters,
      root,
    );

    if (tenant.kind === "forwarded") {
      forwards.add(tenant.position);
    } else if (tenant.kind === "refused") {
      reasons.push(
        `it calls ${callee} with a tenant (argument ${String(position + 1)}) that isn't this function's tenant: ${tenant.problem}`,
      );
    }
  };

  if (fn.securityDefiner) {
    reasons.push(
      "it is security definer, so it reads past the caller's RLS. Make it security invoker",
    );
  }

  if (fn.language !== "sql") {
    reasons.push(
      `it is written in ${fn.language}, whose body doctor can't read. Rewrite it in language sql`,
    );
  }

  if (fn.volatility === "volatile") {
    reasons.push(
      "it is volatile, so it may write or return different rows per call. Mark it stable",
    );
  }

  const source = fn.source ?? scope.sources?.[name];
  let body: BodyReads | undefined;

  if (fn.language === "sql") {
    if (source === undefined || source.trim() === "") {
      reasons.push("the catalog has no body for it");
    } else {
      body = await readsOf(source);

      if (!body) {
        reasons.push("its body doesn't parse");
      }
    }
  }

  if (body) {
    if (body.identity) {
      reasons.push("it reads the caller (current_user or session_user)");
    }

    const path = searchPathOf(fn);

    for (const call of body.calls) {
      const callee = call.name.at(-1) ?? "";
      const schema = call.name.length > 1 ? call.name.at(-2) : undefined;
      const text = call.name.join(".");

      if (schema === "auth" || IDENTITY.has(callee)) {
        reasons.push(
          callee === "current_setting"
            ? `it calls ${text}, which reads the caller's settings and claims`
            : `it calls ${text}, which reads the caller`,
        );
        continue;
      }

      const candidates =
        schema === undefined
          ? path.map((entry) => `${entry}.${callee}`)
          : [`${schema}.${callee}`];

      const filterName = candidates.find((entry) => entry in scope.filters);

      if (filterName !== undefined) {
        const filter = scope.filters[filterName]!;
        const keys = literalKeys(call.args[filter.keyArgument]);

        if (keys === undefined) {
          reasons.push(
            `it calls ${filterName} with a permission key (argument ${String(filter.keyArgument + 1)}) that isn't a string literal or an array of string literals, so the key can't join the share key`,
          );
        } else {
          for (const key of keys) {
            permissions.add(key);
          }
        }

        if (filter.tenantArgument !== undefined) {
          checkTenant(call.args, filterName, filter.tenantArgument);
        }

        continue;
      }

      const target = candidates
        .map((entry) =>
          scope.functions.find((candidate) => qualifiedFn(candidate) === entry),
        )
        .find((found) => found !== undefined);

      if (!target) {
        if (schema !== undefined && schema !== "pg_catalog") {
          reasons.push(
            `it calls ${text}, which isn't in the schemas doctor read, so doctor can't check it`,
          );
        }

        continue;
      }

      const checked = await checkShareable(target, scope, seen, false);

      calls.push(checked);

      for (const position of checked.forwardsTenant) {
        checkTenant(call.args, checked.name, position);
      }

      for (const table of checked.reads) {
        reads.add(table);
      }

      for (const key of checked.permissions) {
        permissions.add(key);
      }

      for (const table of checked.outside) {
        outside.add(table);
      }

      if (checked.listed) {
        for (const table of checked.outside) {
          reasons.push(
            `it calls ${checked.name}, which reads ${table}, outside the tables of this entry`,
          );
        }

        continue;
      }

      if (target.schema === LIBRARY_SCHEMA) {
        if (checked.reasons.length > 0) {
          reasons.push(
            `it calls ${checked.name}, which a shared function can't call: ${checked.reasons.join("; ")}`,
          );
        }

        continue;
      }

      reasons.push(
        checked.reasons.length === 0
          ? `it calls ${checked.name}, which sharedFunctions doesn't list (it passes on its own, so listing it is enough)`
          : `it calls ${checked.name}, which sharedFunctions doesn't list and which can't be shared either: ${checked.reasons.join("; ")}`,
      );
    }

    for (const relation of body.relations) {
      const names =
        relation.schema === undefined
          ? path.map((entry) => `${entry}.${relation.name}`)
          : [`${relation.schema}.${relation.name}`];

      const allowed = scope.tables ?? scope.tenantTables;
      const found = names.find((entry) => allowed.has(entry));

      if (found) {
        reads.add(found);
      } else {
        outside.add(names[0] ?? relation.name);
        reasons.push(
          scope.tables
            ? `it reads ${names[0] ?? relation.name}, which its tables don't list`
            : `it reads ${names[0] ?? relation.name}, which the provider's tables don't share per tenant`,
        );
      }
    }
  }

  return {
    name,
    reasons,
    reads: [...reads].toSorted(),
    outside: [...outside].toSorted(),
    permissions: [...permissions].toSorted(),
    forwardsTenant: [...forwards].toSorted((a, b) => a - b),
    listed,
    calls,
  };
}

/**
 * The provider's `sharedFunctions` a shared fill can't trust, with every reason
 * per function: a function that is security definer, isn't `language sql`, is
 * volatile, reads the caller, reads a table its entry doesn't list, or calls a
 * function that doesn't pass the same check.
 */
export async function functionShares(
  context: DoctorContext,
): Promise<FindingInput[]> {
  const provider = context.config.authorization;
  const shares = resolveShares(context.config);
  const declared = Object.entries(shares.functions);

  if (declared.length === 0) {
    return [];
  }

  const catalog = catalogOf(context);

  const base = shareScope(
    provider,
    catalog.functions,
    catalog.tables,
    context.snapshot.extras.functionSources,
    shareTenantColumn(context.config),
    shares,
  );

  const findings: FindingInput[] = [];

  for (const [key, declaredShare] of declared) {
    const entry = declaredShare.share;

    const target =
      declaredShare.source === "app"
        ? `shares.functions.${key}`
        : `authorization.sharedFunctions.${key}`;

    const label =
      declaredShare.source === "app" || provider === undefined
        ? "shares.functions"
        : `${providerLabel(provider)} sharedFunctions`;

    const name = qualifiedName(key);

    const fn = catalog.functions.find(
      (candidate) => qualifiedFn(candidate) === name,
    );

    if (!fn) {
      findings.push({
        message: `${label} declares ${key}, but the database has no such function.`,
        target,
      });
      continue;
    }

    const tables = new Set<string>();

    for (const table of entry.tables) {
      const found = tableNamed(catalog.tables, table);

      if (found) {
        tables.add(qualified(found));
      } else {
        findings.push({
          message: `${label} declares ${qualifiedFn(fn)} as reading ${table}, but the database has no such table.`,
          target,
        });
      }

      if (shares.tables[table]?.share.share !== "tenant") {
        findings.push({
          message: `${label} declares ${qualifiedFn(fn)} as reading ${table}, which the provider's tables and shares.tables don't share per tenant, so no shared fill can call the function.`,
          target,
        });
      }
    }

    const checked = await checkShareable(fn, { ...base, tables });

    const declaredKeys = new Set<string>(entry.permissions);

    const reasons = [
      ...checked.reasons,
      ...checked.permissions
        .filter((permission) => !declaredKeys.has(permission))
        .map(
          (permission) =>
            `it filters by the permission ${permission}, which its permissions don't list, so the share key leaves it out. Add it`,
        ),
    ];

    if (reasons.length > 0) {
      findings.push({
        message: `${label} declares ${qualifiedFn(fn)}, but ${reasons.length === 1 ? reasons[0] : reasons.map((reason, index) => `(${String(index + 1)}) ${reason}`).join("; ")}. A shared entry could hand one caller's rows to another.`,
        target,
        object: { kind: "function", schema: fn.schema, name: fn.name },
      });
    }
  }

  return findings;
}
