/**
 * Access widening: a planned change after which more people can read or write
 * rows. It is read from the plan's deltas, the structured before and after of
 * each object, never from the SQL text (ADR 1463).
 */

/** The part of a pg-delta object id the classification reads. */
export interface PlanIdLike {
  readonly kind: string;
}

/** The part of a pg-delta `Fact` the classification reads. */
export interface PlanFactLike {
  readonly id: PlanIdLike;
  readonly payload: Readonly<Record<string, unknown>>;
}

/** A pg-delta `Delta`; the real one fits it structurally. */
export type PlanDeltaLike =
  | { readonly verb: "add" | "remove"; readonly fact: PlanFactLike }
  | {
      readonly verb: "set";
      readonly id: PlanIdLike;
      readonly attr: string;
      readonly from: unknown;
      readonly to: unknown;
    }
  | { readonly verb: "link" | "unlink"; readonly edge: unknown };

/** What was opened. */
export type AccessWideningKind =
  | "row_security"
  | "policy"
  | "grant"
  | "view"
  | "function"
  | "default_privileges"
  | "role";

/** One object the plan opens further. */
export interface AccessWidening {
  readonly kind: AccessWideningKind;
  /** The object, as `schema.name` or a role name. */
  readonly object: string;
  /** What opens, in one line. */
  readonly message: string;
}

export interface AccessWideningOptions {
  /**
   * The restrictive policies the target has, as `schema.table.policy`. A delta
   * that changes a policy's roles does not say whether the policy is
   * restrictive, which turns the meaning around.
   */
  readonly restrictive?: ReadonlySet<string>;
}

/** The roles the Data API runs requests as. */
const API_ROLES: ReadonlySet<string> = new Set([
  "PUBLIC",
  "anon",
  "authenticated",
]);

/** Privileges that reach rows. */
const ROW_PRIVILEGES: ReadonlySet<string> = new Set([
  "SELECT",
  "INSERT",
  "UPDATE",
  "DELETE",
  "TRUNCATE",
  "EXECUTE",
  "USAGE",
  "CREATE",
]);

/** Targets whose grants reach rows; a sequence, type or language does not. */
const GRANT_TARGETS: ReadonlySet<string> = new Set([
  "table",
  "view",
  "materializedView",
  "foreignTable",
  "schema",
  "function",
  "procedure",
]);

/** `pg_default_acl.defaclobjtype` of tables, functions and schemas. */
const DEFAULT_ACL_TYPES: Readonly<Record<string, string>> = {
  r: "tables",
  f: "functions",
  n: "schemas",
};

const text = (value: unknown, key: string): string => {
  const held =
    typeof value === "object" && value !== null
      ? new Map<string, unknown>(Object.entries(value)).get(key)
      : undefined;

  return typeof held === "string" ? held : "";
};

const strings = (value: unknown): readonly string[] =>
  Array.isArray(value)
    ? value.filter((item): item is string => typeof item === "string")
    : [];

const target = (id: PlanIdLike): PlanIdLike | undefined => {
  const held: unknown = "target" in id ? id.target : undefined;

  return typeof held === "object" &&
    held !== null &&
    "kind" in held &&
    typeof held.kind === "string"
    ? { ...held, kind: held.kind }
    : undefined;
};

/** `schema.name`, `schema.table.policy`, or a role or schema name. */
function nameOf(id: PlanIdLike): string {
  return [text(id, "schema"), text(id, "table"), text(id, "name")]
    .filter((part) => part !== "")
    .join(".");
}

const args = (id: PlanIdLike): string =>
  "args" in id ? `(${strings(id.args).join(", ")})` : "";

const keyOf = (id: PlanIdLike): string => `${id.kind}:${nameOf(id)}${args(id)}`;

const gained = (from: unknown, to: unknown): readonly string[] => {
  const held = new Set(strings(from));

  return strings(to).filter((value) => !held.has(value));
};

/** Whether a view's options leave it running with its owner's rights. */
function readsAsOwner(reloptions: unknown): boolean {
  return !strings(reloptions).some((option) =>
    /^security_invoker=(?:true|on|yes|1)$/iu.test(option),
  );
}

/**
 * Whether a function runs with its owner's rights. The planner keeps it only in
 * the definition `pg_get_functiondef` prints, so this reads the attribute lines
 * Postgres writes between ` LANGUAGE` and `AS`, never the body.
 */
function runsAsOwner(def: unknown): boolean {
  if (typeof def !== "string") {
    return false;
  }

  const attributes = /^ LANGUAGE [^\n]*\n(?<lines>(?: [^\n]*\n)*)/mu.exec(def)
    ?.groups?.["lines"];

  return attributes?.includes("SECURITY DEFINER") === true;
}

const quoted = (values: readonly string[]): string => values.join(", ");

/** What each object of the plan is before and after, looked up by key. */
interface PlanIndex {
  readonly added: ReadonlySet<string>;
  readonly removed: ReadonlySet<string>;
  /** Table-level privileges a grantee loses, as `table|grantee|privilege`. */
  readonly revoked: ReadonlySet<string>;
  readonly restrictive: ReadonlySet<string>;
  /** Views and materialized views the plan adds that read past RLS. */
  readonly unguarded: ReadonlySet<string>;
}

const tableKeyOf = (policy: PlanIdLike): string =>
  `table:${text(policy, "schema")}.${text(policy, "table")}`;

function indexPlan(
  deltas: readonly PlanDeltaLike[],
  restrictive: ReadonlySet<string>,
): PlanIndex {
  const added = new Set<string>();
  const removed = new Set<string>();
  const revoked = new Set<string>();
  const unguarded = new Set<string>();

  const revoke = (id: PlanIdLike, privileges: readonly string[]): void => {
    const on = target(id);

    if (on !== undefined && text(id, "column") === "") {
      for (const privilege of privileges) {
        revoked.add(`${keyOf(on)}|${text(id, "grantee")}|${privilege}`);
      }
    }
  };

  for (const delta of deltas) {
    if (delta.verb === "add") {
      const { id, payload } = delta.fact;

      added.add(keyOf(id));

      if (
        id.kind === "materializedView" ||
        id.kind === "foreignTable" ||
        (id.kind === "view" && readsAsOwner(payload["reloptions"]))
      ) {
        unguarded.add(keyOf(id));
      }
    } else if (delta.verb === "remove") {
      const { id, payload } = delta.fact;

      removed.add(keyOf(id));

      if (id.kind === "acl") {
        revoke(id, strings(payload["privileges"]));
      }
    } else if (
      delta.verb === "set" &&
      delta.id.kind === "acl" &&
      delta.attr === "privileges"
    ) {
      revoke(delta.id, gained(delta.to, delta.from));
    }
  }

  return { added, removed, revoked, restrictive, unguarded };
}

/** The privileges `grantee` gains on the target of an `acl` id. */
function grantWidening(
  id: PlanIdLike,
  privileges: readonly string[],
  index: PlanIndex,
): AccessWidening[] {
  const on = target(id);
  const grantee = text(id, "grantee");

  if (
    on === undefined ||
    !API_ROLES.has(grantee) ||
    !GRANT_TARGETS.has(on.kind)
  ) {
    return [];
  }

  const key = keyOf(on);
  const column = text(id, "column");
  const reads = index.unguarded.has(key) && privileges.includes("SELECT");

  // Nobody could reach an object the plan creates before, and its policies
  // cover it. A view that reads past them is open from the start.
  if (index.added.has(key) && !reads) {
    return [];
  }

  const opened = privileges.filter(
    (privilege) =>
      ROW_PRIVILEGES.has(privilege) &&
      // `revoke select on t` with `grant select (a) on t` narrows.
      !(column !== "" && index.revoked.has(`${key}|${grantee}|${privilege}`)),
  );

  if (opened.length === 0) {
    return [];
  }

  const object = `${nameOf(on)}${args(on)}`;

  if (reads) {
    return [
      {
        kind: "view",
        object,
        message: `${object} is new, reads past row level security and ${grantee} can select from it`,
      },
    ];
  }

  return [
    {
      kind: "grant",
      object,
      message: `${grantee} gets ${quoted(opened)}${column === "" ? "" : ` (${column})`} on ${object}`,
    },
  ];
}

/** Postgres gives PUBLIC execute on a function unless a row says otherwise. */
const isRevokedDefault = (fact: PlanFactLike): boolean =>
  text(fact.id, "grantee") === "PUBLIC" &&
  strings(fact.payload["privileges"]).length === 0;

function defaultWidening(
  id: PlanIdLike,
  privileges: readonly string[],
): AccessWidening[] {
  const grantee = text(id, "grantee");
  const objects = DEFAULT_ACL_TYPES[text(id, "objtype")];

  const opened = privileges.filter((privilege) =>
    ROW_PRIVILEGES.has(privilege),
  );

  if (objects === undefined || !API_ROLES.has(grantee) || opened.length === 0) {
    return [];
  }

  const schema = text(id, "schema");
  const role = text(id, "role");

  return [
    {
      kind: "default_privileges",
      object: schema === "" ? role : `${role} in ${schema}`,
      message: `${grantee} gets ${quoted(opened)} on the ${objects} ${role} creates${schema === "" ? "" : ` in ${schema}`} from now on`,
    },
  ];
}

function addWidening(fact: PlanFactLike, index: PlanIndex): AccessWidening[] {
  const { id, payload } = fact;

  switch (id.kind) {
    case "policy": {
      const table = tableKeyOf(id);
      const policy = nameOf(id);

      // A policy the plan also removes is reported once, as removed.
      return payload["permissive"] === true && !index.added.has(table)
        ? [
            {
              kind: "policy",
              object: policy,
              message: `permissive policy ${policy} lets ${quoted(strings(payload["roles"]))} through`,
            },
          ]
        : [];
    }

    case "acl": {
      return grantWidening(id, strings(payload["privileges"]), index);
    }

    case "defaultPrivilege": {
      return defaultWidening(id, strings(payload["privileges"]));
    }

    case "membership": {
      const member = text(id, "member");
      const role = text(id, "role");

      return API_ROLES.has(member)
        ? [
            {
              kind: "role",
              object: member,
              message: `${member} becomes a member of ${role}`,
            },
          ]
        : [];
    }

    default: {
      return [];
    }
  }
}

function removeWidening(
  fact: PlanFactLike,
  index: PlanIndex,
): AccessWidening[] {
  const { id } = fact;

  switch (id.kind) {
    case "policy": {
      const policy = nameOf(id);

      return index.removed.has(tableKeyOf(id))
        ? []
        : [
            {
              kind: "policy",
              object: policy,
              message: `policy ${policy} is dropped`,
            },
          ];
    }

    case "acl": {
      const on = target(id);

      return on !== undefined &&
        (on.kind === "function" || on.kind === "procedure") &&
        !index.removed.has(keyOf(on)) &&
        isRevokedDefault(fact)
        ? grantWidening(id, ["EXECUTE"], index)
        : [];
    }

    case "defaultPrivilege": {
      return text(id, "objtype") === "f" && isRevokedDefault(fact)
        ? defaultWidening(id, ["EXECUTE"])
        : [];
    }

    default: {
      return [];
    }
  }
}

function policyWidening(
  delta: Extract<PlanDeltaLike, { readonly verb: "set" }>,
  index: PlanIndex,
): AccessWidening[] {
  const policy = nameOf(delta.id);
  const restrictive = index.restrictive.has(policy);

  const found = (message: string): AccessWidening[] => [
    { kind: "policy", object: policy, message },
  ];

  switch (delta.attr) {
    // Whether one expression admits more rows than another can't be proved.
    case "usingExpr": {
      return found(`policy ${policy} changes its USING expression`);
    }

    case "checkExpr": {
      return found(`policy ${policy} changes its WITH CHECK expression`);
    }

    case "roles": {
      const roles = restrictive
        ? gained(delta.to, delta.from)
        : gained(delta.from, delta.to);

      if (roles.length === 0) {
        return [];
      }

      return found(
        restrictive
          ? `restrictive policy ${policy} no longer holds ${quoted(roles)}`
          : `policy ${policy} lets ${quoted(roles)} through`,
      );
    }

    case "cmd": {
      // `for all` to one command narrows a permissive policy and opens the
      // other commands of a restrictive one.
      return (restrictive ? delta.to === "*" : delta.from === "*")
        ? []
        : found(`policy ${policy} covers other commands`);
    }

    case "permissive": {
      return delta.to === true
        ? found(`policy ${policy} turns from restrictive to permissive`)
        : [];
    }

    default: {
      return [];
    }
  }
}

function setWidening(
  delta: Extract<PlanDeltaLike, { readonly verb: "set" }>,
  index: PlanIndex,
): AccessWidening[] {
  const { id, attr, from, to } = delta;
  const object = `${nameOf(id)}${args(id)}`;

  switch (id.kind) {
    case "table": {
      if (from !== true || to === true) {
        return [];
      }

      return attr === "rowSecurity"
        ? [
            {
              kind: "row_security",
              object,
              message: `row level security is turned off on ${object}`,
            },
          ]
        : attr === "forceRowSecurity"
          ? [
              {
                kind: "row_security",
                object,
                message: `row level security is no longer forced on the owner of ${object}`,
              },
            ]
          : [];
    }

    case "policy": {
      return policyWidening(delta, index);
    }

    case "view": {
      return attr === "reloptions" && !readsAsOwner(from) && readsAsOwner(to)
        ? [
            {
              kind: "view",
              object,
              message: `${object} is no longer security_invoker, so it reads past row level security`,
            },
          ]
        : [];
    }

    case "function":
    case "procedure": {
      return attr === "def" && !runsAsOwner(from) && runsAsOwner(to)
        ? [
            {
              kind: "function",
              object,
              message: `${object} becomes security definer`,
            },
          ]
        : [];
    }

    case "acl": {
      return attr === "privileges"
        ? grantWidening(id, gained(from, to), index)
        : [];
    }

    case "defaultPrivilege": {
      return attr === "privileges" ? defaultWidening(id, gained(from, to)) : [];
    }

    case "role": {
      return (attr === "bypassRls" || attr === "superuser") && to === true
        ? [
            {
              kind: "role",
              object,
              message: `role ${object} gets ${attr === "bypassRls" ? "BYPASSRLS" : "SUPERUSER"}`,
            },
          ]
        : [];
    }

    default: {
      return [];
    }
  }
}

/**
 * The changes in `deltas` that let more people read or write rows, one per
 * object and reason, in plan order.
 *
 * A change that can't be proved to narrow counts: a rewritten policy expression
 * and every dropped policy, permissive ones included. An object the plan
 * creates does not count, because nobody could read it before, unless it is a
 * view that reads past row level security. The body of a view or a function is
 * not judged.
 */
export function accessWidening(
  deltas: readonly PlanDeltaLike[],
  options: AccessWideningOptions = {},
): AccessWidening[] {
  const index = indexPlan(deltas, options.restrictive ?? new Set());

  const found = deltas.flatMap((delta): AccessWidening[] => {
    switch (delta.verb) {
      case "add": {
        return addWidening(delta.fact, index);
      }

      case "remove": {
        return removeWidening(delta.fact, index);
      }

      case "set": {
        return setWidening(delta, index);
      }

      case "link":
      case "unlink": {
        return [];
      }

      default: {
        const unreachable: never = delta;

        return unreachable;
      }
    }
  });

  const seen = new Set<string>();

  return found.filter(({ message }) => {
    if (seen.has(message)) {
      return false;
    }

    seen.add(message);

    return true;
  });
}
