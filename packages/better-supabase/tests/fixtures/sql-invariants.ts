import { PgParser } from "@supabase/pg-parser";

const parser = new PgParser({ version: 17 });

/** The roles a Supabase API request runs as, which row level security binds. */
const API_ROLES: ReadonlySet<string> = new Set([
  "anon",
  "authenticated",
  "public",
]);

/**
 * The library's own schema. The prelude creates it, and nothing grants default
 * privileges in it, so a table there starts with no privilege for an API role.
 * Any other schema may carry default grants (Supabase grants every new table in
 * `public` to `anon` and `authenticated`), so a table there needs a revoke of
 * its own or of the schema's defaults.
 */
const OWN_SCHEMA = "better_supabase";

/** Schemas a Supabase project has before any migration runs. */
const PROJECT_SCHEMAS: ReadonlySet<string> = new Set([
  "public",
  "auth",
  "storage",
  "extensions",
]);

/** The table privileges a policy can cover; RLS does not apply to the others. */
const POLICY_COMMANDS: ReadonlySet<string> = new Set([
  "select",
  "insert",
  "update",
  "delete",
]);

interface Node {
  readonly [key: string]: unknown;
}

const isNode = (value: unknown): value is Node =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const field = (node: unknown, key: string): unknown =>
  isNode(node) ? node[key] : undefined;

const list = (value: unknown): readonly unknown[] =>
  Array.isArray(value) ? value : [];

const text = (value: unknown): string =>
  typeof value === "string" ? value : "";

/** `schema.name` of a `RangeVar`, with `public` for an unqualified name. */
function relationName(range: unknown): string {
  const schema = text(field(range, "schemaname"));

  return `${schema === "" ? "public" : schema}.${text(field(range, "relname"))}`;
}

/** The `sval` of each `String` node of a list, such as a column list. */
const names = (value: unknown): readonly string[] =>
  list(value).map((entry) => text(field(field(entry, "String"), "sval")));

/** The role a `RoleSpec` names: `public` for the keyword. */
function roleName(spec: unknown): string {
  const role = field(spec, "RoleSpec");

  return field(role, "roletype") === "ROLESPEC_PUBLIC"
    ? "public"
    : text(field(role, "rolename"));
}

interface ForeignKey {
  readonly table: string;
  readonly columns: readonly string[];
  readonly statement: string;
}

interface Grant {
  readonly table: string;
  readonly privilege: string;
  readonly role: string;
  readonly statement: string;
}

/** What the invariants read from one render. */
interface Facts {
  readonly tables: Map<string, string>;
  /** The columns of each table, from its create and later alter statements. */
  readonly columns: Map<string, Set<string>>;
  /**
   * Tables created in a schema that neither the project nor the SQL before them
   * made.
   */
  readonly homeless: string[];
  readonly schemas: Set<string>;
  readonly views: Set<string>;
  readonly secured: Set<string>;
  /** Tables with every privilege revoked from each API role, by role. */
  readonly revoked: Map<string, Set<string>>;
  /** Schemas whose default table privileges are revoked, by role. */
  readonly revokedDefaults: Map<string, Set<string>>;
  readonly grants: Grant[];
  /** `table`, then `command`, then the roles a policy names. */
  readonly policies: Map<string, Map<string, Set<string>>>;
  readonly foreignKeys: ForeignKey[];
  /** The leading columns of each index, primary key and unique key, by table. */
  readonly keys: Map<string, (readonly string[])[]>;
  readonly definers: { readonly name: string; readonly sets: boolean }[];
}

function addTo<K, V>(map: Map<K, V[]>, key: K, value: V): void {
  const values = map.get(key) ?? [];
  values.push(value);
  map.set(key, values);
}

/** Reads the constraints of a column or a table into the facts. */
function readConstraint(
  facts: Facts,
  table: string,
  constraint: unknown,
  column: string | undefined,
  statement: string,
): void {
  const node = field(constraint, "Constraint");
  const type = field(node, "contype");

  if (type === "CONSTR_FOREIGN") {
    const columns = names(field(node, "fk_attrs"));

    facts.foreignKeys.push({
      table,
      columns:
        columns.length === 0 && column !== undefined ? [column] : columns,
      statement,
    });
  }

  if (type === "CONSTR_PRIMARY" || type === "CONSTR_UNIQUE") {
    const columns = names(field(node, "keys"));
    addTo(
      facts.keys,
      table,
      columns.length === 0 && column !== undefined ? [column] : columns,
    );
  }
}

function readColumn(
  facts: Facts,
  table: string,
  definition: unknown,
  statement: string,
): void {
  const column = field(definition, "ColumnDef");
  const name = text(field(column, "colname"));
  const known = facts.columns.get(table) ?? new Set<string>();
  facts.columns.set(table, known.add(name));

  for (const constraint of list(field(column, "constraints"))) {
    readConstraint(facts, table, constraint, name, statement);
  }
}

function readCreate(facts: Facts, node: unknown, statement: string): void {
  const table = relationName(field(node, "relation"));
  const parent = list(field(node, "inhRelations"))[0];

  // A partition is reached through its parent, whose grants, policies and
  // indexes it takes; only a table of its own is checked.
  if (field(node, "partbound") !== undefined && parent !== undefined) {
    return;
  }

  facts.tables.set(table, statement);

  const [schema = ""] = table.split(".");

  if (!facts.schemas.has(schema) && !PROJECT_SCHEMAS.has(schema)) {
    facts.homeless.push(table);
  }

  for (const element of list(field(node, "tableElts"))) {
    if (isNode(element) && "ColumnDef" in element) {
      readColumn(facts, table, element, statement);
    } else {
      readConstraint(facts, table, element, undefined, statement);
    }
  }
}

function readAlterTable(facts: Facts, node: unknown, statement: string): void {
  const table = relationName(field(node, "relation"));

  for (const entry of list(field(node, "cmds"))) {
    const command = field(entry, "AlterTableCmd");
    const subtype = field(command, "subtype");
    const definition = field(command, "def");

    if (subtype === "AT_EnableRowSecurity") {
      facts.secured.add(table);
    }

    if (subtype === "AT_AddConstraint") {
      readConstraint(facts, table, definition, undefined, statement);
    }

    if (subtype === "AT_AddColumn") {
      readColumn(facts, table, definition, statement);
    }
  }
}

function readGrant(facts: Facts, node: unknown, statement: string): void {
  if (
    field(node, "objtype") !== "OBJECT_TABLE" ||
    field(node, "targtype") !== "ACL_TARGET_OBJECT"
  ) {
    return;
  }

  const tables = list(field(node, "objects")).map((object) =>
    relationName(field(object, "RangeVar")),
  );

  const roles = list(field(node, "grantees")).map(roleName);

  // No privilege list means `all`.
  const privileges = list(field(node, "privileges")).map((entry) =>
    text(field(field(entry, "AccessPriv"), "priv_name")),
  );

  for (const table of tables) {
    for (const role of roles) {
      if (field(node, "is_grant") === true) {
        for (const privilege of privileges.length === 0
          ? ["all"]
          : privileges) {
          facts.grants.push({ table, privilege, role, statement });
        }
      } else if (privileges.length === 0) {
        const revoked = facts.revoked.get(table) ?? new Set<string>();
        revoked.add(role);
        facts.revoked.set(table, revoked);
      }
    }
  }
}

function readDefaults(facts: Facts, node: unknown): void {
  const action = field(node, "action");

  if (
    field(action, "is_grant") !== false ||
    field(action, "objtype") !== "OBJECT_TABLE" ||
    list(field(action, "privileges")).length > 0
  ) {
    return;
  }

  const schemas = list(field(node, "options"))
    .map((option) => field(option, "DefElem"))
    .filter((option) => field(option, "defname") === "schemas")
    .flatMap((option) =>
      names(field(field(field(option, "arg"), "List"), "items")),
    );

  for (const schema of schemas) {
    const revoked = facts.revokedDefaults.get(schema) ?? new Set<string>();

    for (const role of list(field(action, "grantees")).map(roleName)) {
      revoked.add(role);
    }

    facts.revokedDefaults.set(schema, revoked);
  }
}

function readPolicy(facts: Facts, node: unknown): void {
  // A restrictive policy counts too: a block grants a tenant table to
  // `authenticated` for the app's own permissive policies, and its restrictive
  // tenant scope keeps them to the caller's organizations (ADR 0099). A grant
  // with no policy at all is one an app policy would widen without bound.
  const table = relationName(field(node, "table"));
  const command = text(field(node, "cmd_name"));
  const roles = list(field(node, "roles")).map(roleName);
  const byCommand = facts.policies.get(table) ?? new Map();
  const known = byCommand.get(command) ?? new Set<string>();

  for (const role of roles.length === 0 ? ["public"] : roles) {
    known.add(role);
  }

  byCommand.set(command, known);
  facts.policies.set(table, byCommand);
}

function readIndex(facts: Facts, node: unknown): void {
  const table = relationName(field(node, "relation"));

  const columns = list(field(node, "indexParams")).map((param) =>
    text(field(field(param, "IndexElem"), "name")),
  );

  // An expression column ends the prefix a foreign key can use.
  const end = columns.indexOf("");
  addTo(facts.keys, table, end === -1 ? columns : columns.slice(0, end));
}

function readFunction(facts: Facts, node: unknown): void {
  const options = list(field(node, "options")).map((option) =>
    field(option, "DefElem"),
  );

  const definer = options.some(
    (option) =>
      field(option, "defname") === "security" &&
      field(field(field(option, "arg"), "Boolean"), "boolval") === true,
  );

  if (!definer) {
    return;
  }

  facts.definers.push({
    name: names(field(node, "funcname")).join("."),
    sets: options.some(
      (option) =>
        field(option, "defname") === "set" &&
        field(field(field(option, "arg"), "VariableSetStmt"), "name") ===
          "search_path",
    ),
  });
}

/** One parsed statement with its source text. */
interface Statement {
  readonly node: unknown;
  readonly text: string;
}

/** Every top-level statement of the SQL, parsed with Postgres 17's grammar. */
async function parseStatements(sql: string): Promise<readonly Statement[]> {
  const parsed = await parser.parse(sql);

  if (parsed.error !== undefined) {
    throw new Error(`The SQL does not parse: ${parsed.error.message}`);
  }

  const bytes = new TextEncoder().encode(sql);
  const decoder = new TextDecoder();

  return (parsed.tree.stmts ?? []).map((entry) => {
    const start = entry.stmt_location ?? 0;

    const end =
      entry.stmt_len === undefined || entry.stmt_len === 0
        ? bytes.length
        : start + entry.stmt_len;

    return {
      node: entry.stmt,
      text: decoder.decode(bytes.slice(start, end)).trim(),
    };
  });
}

/** The reader of each statement kind the invariants look at, by AST node name. */
const READERS: Readonly<
  Record<string, (facts: Facts, node: unknown, statement: string) => void>
> = {
  CreateStmt: readCreate,
  AlterTableStmt: readAlterTable,
  GrantStmt: readGrant,
  AlterDefaultPrivilegesStmt: readDefaults,
  CreatePolicyStmt: readPolicy,
  IndexStmt: readIndex,
  CreateFunctionStmt: readFunction,
  CreateSchemaStmt: (facts, node) => {
    facts.schemas.add(text(field(node, "schemaname")));
  },
  ViewStmt: (facts, node) => {
    facts.views.add(relationName(field(node, "view")));
  },
};

function factsOf(statements: readonly Statement[]): Facts {
  const facts: Facts = {
    tables: new Map(),
    columns: new Map(),
    homeless: [],
    schemas: new Set(),
    views: new Set(),
    secured: new Set(),
    revoked: new Map(),
    revokedDefaults: new Map(),
    grants: [],
    policies: new Map(),
    foreignKeys: [],
    keys: new Map(),
    definers: [],
  };

  for (const statement of statements) {
    for (const [kind, node] of Object.entries(statement.node ?? {})) {
      READERS[kind]?.(facts, node, statement.text);
    }
  }

  return facts;
}

/** A table the SQL creates. */
export interface CreatedTable {
  readonly columns: ReadonlySet<string>;
  /**
   * The privileges it grants the role: lowercase names, `all` for a grant of
   * every one and none for a table the role has no grant on. Revokes are not
   * subtracted: the modules never revoke from `service_role`.
   */
  readonly privileges: ReadonlySet<string>;
}

/**
 * Each table the SQL creates, by `schema.table`, with its columns and what the
 * SQL grants `role` on it.
 */
export async function createdTables(
  sql: string,
  role: string,
): Promise<ReadonlyMap<string, CreatedTable>> {
  const facts = factsOf(await parseStatements(sql));

  return new Map(
    [...facts.tables.keys()].map((table) => [
      table,
      {
        columns: facts.columns.get(table) ?? new Set<string>(),
        privileges: new Set(
          facts.grants
            .filter((grant) => grant.table === table && grant.role === role)
            .map((grant) => grant.privilege),
        ),
      },
    ]),
  );
}

/** Whether `columns` are the first columns of `key`, in any order. */
function leads(key: readonly string[], columns: readonly string[]): boolean {
  const prefix = new Set(key.slice(0, columns.length));

  return (
    columns.length > 0 &&
    key.length >= columns.length &&
    columns.every((column) => prefix.has(column))
  );
}

/** Whether a policy for the privilege's command applies to the role. */
function covered(facts: Facts, grant: Grant): boolean {
  const byCommand = facts.policies.get(grant.table);

  const commands =
    grant.privilege === "all" ? [...POLICY_COMMANDS] : [grant.privilege];

  return commands.every((command) =>
    [command, "all"].some((each) => {
      const roles = byCommand?.get(each);

      return roles?.has(grant.role) === true || roles?.has("public") === true;
    }),
  );
}

/**
 * The broken invariants of rendered SQL, one line each, empty when every one
 * holds:
 *
 * - Every table it creates sits in a schema the project has or the SQL creates
 *   first;
 * - Every table it creates enables row level security, and outside
 *   `better_supabase` revokes every privilege from `anon` and `authenticated`,
 *   on the table or as the schema's default;
 * - Every privilege it grants an API role on one of its tables is one a policy
 *   covers, for that role;
 * - Every security definer function sets `search_path`;
 * - Every foreign key has an index, primary key or unique key that starts with
 *   its columns.
 */
export async function sqlInvariantViolations(
  sql: string,
): Promise<readonly string[]> {
  const facts = factsOf(await parseStatements(sql));
  const violations: string[] = [];

  for (const table of facts.tables.keys()) {
    if (!facts.secured.has(table)) {
      violations.push(`${table}: no row level security`);
    }

    const [schema = ""] = table.split(".");

    const revoked = new Set([
      ...(facts.revoked.get(table) ?? []),
      ...(facts.revokedDefaults.get(schema) ?? []),
    ]);

    for (const role of ["anon", "authenticated"]) {
      if (
        schema !== OWN_SCHEMA &&
        !revoked.has(role) &&
        !revoked.has("public")
      ) {
        violations.push(`${table}: no revoke from ${role}`);
      }
    }
  }

  for (const grant of facts.grants) {
    if (!facts.tables.has(grant.table) || !API_ROLES.has(grant.role)) {
      continue;
    }

    if (grant.privilege !== "all" && !POLICY_COMMANDS.has(grant.privilege)) {
      violations.push(
        `${grant.table}: grants ${grant.privilege} to ${grant.role}, which no policy covers`,
      );
    } else if (!covered(facts, grant)) {
      violations.push(
        `${grant.table}: grants ${grant.privilege} to ${grant.role} without a policy`,
      );
    }
  }

  for (const table of facts.homeless) {
    violations.push(`${table}: created before its schema`);
  }

  for (const definer of facts.definers) {
    if (!definer.sets) {
      violations.push(`${definer.name}: security definer without search_path`);
    }
  }

  for (const key of facts.foreignKeys) {
    const indexed = (facts.keys.get(key.table) ?? []).some((each) =>
      leads(each, key.columns),
    );

    if (!indexed) {
      violations.push(
        `${key.table} (${key.columns.join(", ")}): foreign key without a leading index`,
      );
    }
  }

  return violations;
}
