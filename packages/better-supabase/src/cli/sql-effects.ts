import type { Obj } from "./schema-reader/ast.ts";
import type { ParsedStatement } from "./schema-reader/index.ts";

import { list, obj, str, unwrap } from "./schema-reader/ast.ts";
import { parseStatements } from "./schema-reader/index.ts";
import { walk } from "./schema-reader/walk.ts";

/** What the statements of a SQL text do to a database, one line per finding. */
export interface SqlEffects {
  /** Statements that change the schema. */
  readonly schema: readonly string[];
  /** Statements that remove rows, columns or relations. */
  readonly dataLoss: readonly string[];
  /** Statements that can let more people read or write rows. */
  readonly accessWidening: readonly string[];
  /** Statements that run code the parser can't look into, such as `do`. */
  readonly opaque: readonly string[];
  /** Statements that change the recorded policy or switch its triggers off. */
  readonly policy: readonly string[];
}

/** Statements that read, or write rows without removing any. */
const ROW_STATEMENTS: ReadonlySet<string> = new Set([
  "CheckPointStmt",
  "ClosePortalStmt",
  "ConstraintsSetStmt",
  "CopyStmt",
  "DeallocateStmt",
  "DeclareCursorStmt",
  "DeleteStmt",
  "DiscardStmt",
  "ExplainStmt",
  "FetchStmt",
  "InsertStmt",
  "ListenStmt",
  "LockStmt",
  "MergeStmt",
  "NotifyStmt",
  "PrepareStmt",
  "RefreshMatViewStmt",
  "SelectStmt",
  "TransactionStmt",
  "TruncateStmt",
  "UnlistenStmt",
  "UpdateStmt",
  "VacuumStmt",
  "VariableSetStmt",
  "VariableShowStmt",
]);

const OPAQUE_STATEMENTS: ReadonlySet<string> = new Set([
  "CallStmt",
  "DoStmt",
  "ExecuteStmt",
]);

/** Objects whose drop takes rows with it. */
const HOLDS_ROWS: ReadonlySet<string> = new Set([
  "OBJECT_EXTENSION",
  "OBJECT_MATVIEW",
  "OBJECT_SCHEMA",
  "OBJECT_TABLE",
]);

const API_ROLES: ReadonlySet<string> = new Set(["anon", "authenticated"]);

const POLICY_TABLE = "database_policies";
const POLICY_TRIGGER = "bsb_database_policy_";

const LINE = 100;

/** The statement's first line, without the comments before it. */
function headline(sql: string): string {
  const first =
    sql
      .split("\n")
      .map((line) => line.trim())
      .find((line) => line !== "" && !line.startsWith("--")) ?? "";

  return first.length > LINE ? `${first.slice(0, LINE)}...` : first;
}

const relation = (value: unknown): string => {
  const { schemaname, relname } = obj(value);
  const schema = str(schemaname) ?? "";

  return `${schema === "" ? "public" : schema}.${str(relname) ?? ""}`;
};

const reachesApiRole = (roles: unknown): boolean =>
  list(roles).some((role) => {
    const [, spec] = unwrap(role) ?? ["", {}];

    return (
      spec["roletype"] === "ROLESPEC_PUBLIC" ||
      API_ROLES.has(str(spec["rolename"]) ?? "")
    );
  });

/** The `[name, argument]` pairs of a `DefElem` list. */
const options = (value: unknown): readonly (readonly [string, unknown])[] =>
  list(value).map((item) => {
    const [, element] = unwrap(item) ?? ["", {}];

    return [str(element["defname"]) ?? "", element["arg"]] as const;
  });

const items = (value: unknown): unknown => obj(obj(value)["List"])["items"];

/** `true` for `security_invoker` alone, `= true`, `on`, `yes` and `1`. */
function isInvoker(value: unknown): boolean {
  return options(value).some(([name, argument]) => {
    if (name !== "security_invoker") {
      return false;
    }

    if (argument === undefined) {
      return true;
    }

    // `on` parses as a string, `yes` as a type name and `1` as an integer.
    const [, held] = unwrap(argument) ?? ["", {}];
    const [, named] = unwrap(list(held["names"]).at(-1)) ?? ["", {}];
    const word = str(held["sval"]) ?? str(named["sval"]) ?? "";

    return held["ival"] === 1 || /^(?:true|on|yes|1)$/iu.test(word);
  });
}

const isTrue = (argument: unknown): boolean =>
  obj(obj(argument)["Boolean"])["boolval"] === true;

const grants = (statement: Obj): boolean =>
  statement["is_grant"] === true && reachesApiRole(statement["grantees"]);

/** Relations a text creates: nobody could read them before it. */
function createdRelations(
  statements: readonly ParsedStatement[],
): ReadonlySet<string> {
  return new Set(
    statements.flatMap(({ stmt }) => {
      const [tag, node] = unwrap(stmt) ?? ["", {}];

      return tag === "CreateStmt" ? [relation(node["relation"])] : [];
    }),
  );
}

function widensAlter(node: Obj): boolean {
  return list(node["cmds"]).some((item) => {
    const [, command] = unwrap(item) ?? ["", {}];

    switch (command["subtype"]) {
      case "AT_DisableRowSecurity":
      case "AT_NoForceRowSecurity": {
        return true;
      }

      case "AT_ResetRelOptions": {
        return options(items(command["def"])).some(
          ([name]) => name === "security_invoker",
        );
      }

      case "AT_SetRelOptions": {
        const set = items(command["def"]);

        return (
          options(set).some(([name]) => name === "security_invoker") &&
          !isInvoker(set)
        );
      }

      default: {
        return false;
      }
    }
  });
}

/** Whether a statement can let more people read or write rows. */
function widens(tag: string, node: Obj, created: ReadonlySet<string>): boolean {
  switch (tag) {
    case "DropStmt": {
      return node["removeType"] === "OBJECT_POLICY";
    }

    case "AlterTableStmt": {
      return !created.has(relation(node["relation"])) && widensAlter(node);
    }

    case "CreatePolicyStmt": {
      return (
        node["permissive"] !== false && !created.has(relation(node["table"]))
      );
    }

    case "AlterPolicyStmt": {
      return !created.has(relation(node["table"]));
    }

    case "GrantStmt": {
      const objects = list(node["objects"]);

      return (
        grants(node) &&
        !(
          objects.length > 0 &&
          objects.every((item) => {
            const [kind, body] = unwrap(item) ?? ["", {}];

            return kind === "RangeVar" && created.has(relation(body));
          })
        )
      );
    }

    case "GrantRoleStmt": {
      return node["is_grant"] === true && reachesApiRole(node["grantee_roles"]);
    }

    case "AlterDefaultPrivilegesStmt": {
      return grants(obj(node["action"]));
    }

    case "ViewStmt": {
      return !isInvoker(node["options"]);
    }

    case "CreateTableAsStmt": {
      return node["objtype"] === "OBJECT_MATVIEW";
    }

    case "CreateFunctionStmt": {
      return options(node["options"]).some(
        ([name, argument]) => name === "security" && isTrue(argument),
      );
    }

    case "AlterFunctionStmt": {
      return options(node["actions"]).some(
        ([name, argument]) => name === "security" && isTrue(argument),
      );
    }

    case "AlterRoleStmt":
    case "CreateRoleStmt": {
      return options(node["options"]).some(
        ([name, argument]) =>
          (name === "bypassrls" || name === "superuser") && isTrue(argument),
      );
    }

    default: {
      return false;
    }
  }
}

/** The nodes that write rows or a table inside a `select`. */
const WRITES = [
  "DeleteStmt",
  "InsertStmt",
  "IntoClause",
  "MergeStmt",
  "UpdateStmt",
];

/** Whether the tree holds a node of one of these types. */
function contains(stmt: unknown, tags: readonly string[]): boolean {
  const found: string[] = [];

  walk(
    stmt,
    Object.fromEntries(tags.map((tag) => [tag, () => found.push(tag)])),
  );

  return found.length > 0;
}

/** Whether a statement removes rows, also a `delete` inside a `with`. */
function losesData(tag: string, node: Obj, stmt: unknown): boolean {
  if (contains(stmt, ["DeleteStmt"])) {
    return true;
  }

  switch (tag) {
    case "DropStmt": {
      return HOLDS_ROWS.has(str(node["removeType"]) ?? "");
    }

    case "AlterTableStmt": {
      return list(node["cmds"]).some((item) => {
        const [, command] = unwrap(item) ?? ["", {}];

        return (
          command["subtype"] === "AT_DropColumn" ||
          command["subtype"] === "AT_AlterColumnType"
        );
      });
    }

    case "TruncateStmt":
    case "DropOwnedStmt":
    case "DropdbStmt": {
      return true;
    }

    default: {
      return false;
    }
  }
}

/** Whether a statement changes the recorded policy or what enforces it. */
function touchesPolicy(tag: string, node: Obj, stmt: unknown): boolean {
  switch (tag) {
    case "VariableSetStmt": {
      return str(node["name"])?.toLowerCase() === "session_replication_role";
    }

    case "AlterEventTrigStmt": {
      return (str(node["trigname"]) ?? "").startsWith(POLICY_TRIGGER);
    }

    case "DropStmt": {
      const wanted = JSON.stringify(node["objects"]);

      return (
        wanted.includes(`"${POLICY_TABLE}"`) ||
        wanted.includes(`"${POLICY_TRIGGER}`)
      );
    }

    default: {
      const names: unknown[] = [];

      walk(stmt, {
        RangeVar(range) {
          names.push(range.relname);
        },
      });

      return names.includes(POLICY_TABLE) && !isPlainRead(tag, stmt);
    }
  }
}

/** A `select` without a write in its `with`, which may read the policy. */
function isPlainRead(tag: string, stmt: unknown): boolean {
  return tag === "SelectStmt" && !contains(stmt, WRITES);
}

/**
 * What the statements of a SQL text do, read from the parse tree. It judges
 * each statement alone: it can't know whether a rewritten policy narrows or a
 * column type change keeps every value, so those count.
 */
export async function sqlEffects(
  text: string,
  settings: { readonly path?: string; readonly majorVersion?: number } = {},
): Promise<SqlEffects> {
  const statements = await parseStatements(text, settings);
  const created = createdRelations(statements);
  const bytes = Buffer.from(text, "utf-8");
  const schema: string[] = [];
  const dataLoss: string[] = [];
  const widening: string[] = [];
  const opaque: string[] = [];
  const policy: string[] = [];

  for (const { stmt, start, length } of statements) {
    const [tag, node] = unwrap(stmt) ?? ["", {}];

    const line = headline(
      bytes
        .subarray(start, length === 0 ? undefined : start + length)
        .toString("utf-8"),
    );

    if (OPAQUE_STATEMENTS.has(tag)) {
      opaque.push(line);
    } else if (
      !ROW_STATEMENTS.has(tag) ||
      Object.keys(obj(node["intoClause"])).length > 0
    ) {
      schema.push(line);
    }

    if (losesData(tag, node, stmt)) {
      dataLoss.push(line);
    }

    if (widens(tag, node, created)) {
      widening.push(line);
    }

    if (touchesPolicy(tag, node, stmt)) {
      policy.push(line);
    }
  }

  return { schema, dataLoss, accessWidening: widening, opaque, policy };
}
