import * as v from "valibot";

import type {
  BetterSupabaseConfig,
  BlocksInput,
  BlocksList,
  EnvironmentConfig,
  ExposePrivilege,
  Generator,
  TopicTriggerValueConfig,
} from "../config/index.ts";
import type { FrameworkBinding } from "../plugins/index.ts";
import type { ParityPaths } from "./type-parity.ts";

import {
  APP_COLUMN_ACCESS,
  APP_COLUMN_FORMATS,
  APP_COLUMN_TYPES,
  APP_ON_DELETE_ACTIONS,
  APP_ROLLUP_AGGREGATES,
  APP_TABLE_EVENT_KINDS,
  providerApiProblem,
  SKILLS_AGENTS,
} from "../config/index.ts";
import { frameworkProblem } from "../plugins/index.ts";
import { CONVENTION_FIELDS } from "../preset/index.ts";
import { SCOPE_ID_TYPES, scopeProblems } from "../sql/index.ts";
import * as blockSchemas from "./block-config-schema.ts";
import { bucketSchema } from "./config-schema-bucket.ts";
import { entityPageSchema } from "./config-schema-entity-page.ts";
import { hooksSchema, sourceSchema } from "./config-schema-gen.ts";
import { GEN_TASKS, INTEGRATIONS } from "./names.ts";
import { powersyncGenSchema } from "./powersync/config-schema.ts";

const strings = v.array(v.string());
const stringRecord = v.record(v.string(), v.string());

const EXPOSE_PRIVILEGE =
  /^(?:select|insert|update|delete|(?:select|insert|update)\s*\(\s*(?:[a-z_][a-z0-9_$]*(?:\s*,\s*[a-z_][a-z0-9_$]*)*|\*(?:\s*,\s*-\s*[a-z_][a-z0-9_$]*)*)\s*\))$/;

// SAFETY: EXPOSE_PRIVILEGE accepts only the strings ExposePrivilege
// describes. A guard action would make a failed item untyped, and the
// expose union would then report one message instead of one per item.
const privilege = v.pipe(
  v.string(),
  v.regex(
    EXPOSE_PRIVILEGE,
    'Use select, insert, update or delete, name columns such as "update(title, body)", or exclude them from every column with "select(*, -secret)"',
  ),
) as v.GenericSchema<string, ExposePrivilege>;

const privileges = v.array(privilege);

const triggerValue: v.GenericSchema<TopicTriggerValueConfig> = v.union([
  v.string(),
  v.strictObject({
    from: v.string(),
    via: v.lazy(() => triggerValue),
    select: v.string(),
    key: v.exactOptional(v.string()),
  }),
]);

const triggerValues = v.record(v.string(), triggerValue);

const isGenerator = (value: unknown): value is Generator =>
  typeof value === "object" &&
  value !== null &&
  "name" in value &&
  typeof value.name === "string" &&
  "generate" in value &&
  typeof value.generate === "function";

const generator = v.custom<Generator>(
  isGenerator,
  "must be a generator: { name, generate(input) }",
);

const framework = v.custom<FrameworkBinding>(
  (value) => frameworkProblem(value) === undefined,
  "must be a framework binding built with defineFramework",
);

/**
 * The top level of `better-supabase.config.*`. It rejects unknown keys and
 * checks the leaves a typo or an old value breaks; nested objects the library
 * reads loosely stay loose.
 */
const entityName = v.pipe(
  v.string(),
  v.regex(
    /^[a-z][a-z0-9_]{0,40}$/,
    "an entity name is lowercase letters, digits and underscores",
  ),
);

const instanceKeys = {
  block: v.optional(v.string()),
  on: v.optional(
    v.union([strings, v.record(v.string(), v.record(v.string(), v.unknown()))]),
  ),
  uses: v.optional(stringRecord),
  tables: v.optional(v.record(v.string(), v.nullable(v.string()))),
};

const blockEntries = {
  ...instanceKeys,
  ownership: v.optional(v.picklist(["managed", "custom"])),
  schema: v.optional(v.string()),
  columns: v.optional(
    v.record(
      v.string(),
      v.record(
        v.string(),
        v.union([
          v.nullable(v.string()),
          v.strictObject({
            column: v.string(),
            required: v.optional(v.boolean()),
          }),
        ]),
      ),
    ),
  ),
  values: v.optional(blockSchemas.valueMapsSchema),
  idType: v.optional(v.string()),
  owner: v.optional(v.picklist(["tenant", "user", "none"])),
  ownTablePolicies: v.optional(v.picklist(["block", "app"])),
  tenantScope: v.optional(blockSchemas.tenantScopeSchema),
  indexes: v.optional(
    v.strictObject({
      skip: v.optional(
        v.array(
          v.pipe(
            v.string(),
            v.regex(
              /^[a-z_][a-z0-9_]*$/,
              "an index name is lowercase letters, digits and underscores",
            ),
          ),
        ),
      ),
    }),
  ),
  subjectColumns: v.optional(
    v.record(
      v.string(),
      v.record(
        v.string(),
        v.union([
          v.string(),
          v.strictObject({
            column: v.string(),
            table: v.optional(v.string()),
            id: v.optional(v.string()),
            idType: v.optional(
              v.picklist(["uuid", "bigint", "integer", "text"]),
            ),
            onDelete: v.optional(v.picklist(["cascade", "restrict"])),
            sameTenant: v.optional(v.boolean()),
          }),
        ]),
      ),
    ),
  ),
  functions: v.optional(stringRecord),
  permissions: v.optional(stringRecord),
  names: v.optional(
    v.union([
      entityName,
      v.record(
        v.string(),
        v.union([
          entityName,
          v.strictObject({
            name: v.optional(entityName),
            plural: v.optional(entityName),
            url: v.optional(v.string()),
            subject: v.optional(v.literal(false)),
            team: v.optional(v.strictObject({ actions: strings })),
            auditReads: v.optional(v.boolean()),
            search: v.optional(
              v.union([
                v.literal(false),
                v.strictObject({
                  title: v.optional(v.string()),
                  body: v.optional(v.array(v.string())),
                }),
              ]),
            ),
          }),
        ]),
      ),
    ]),
  ),
  options: v.optional(v.record(v.string(), v.unknown())),
  callbacks: v.optional(
    v.strictObject({
      schema: v.optional(v.string()),
      functions: v.optional(stringRecord),
    }),
  ),
  events: v.optional(
    v.union([
      v.boolean(),
      v.strictObject({
        payload: v.optional(
          v.record(
            v.string(),
            v.record(
              v.string(),
              v.union([v.string(), v.strictObject({ sql: v.string() })]),
            ),
          ),
        ),
        style: v.optional(v.picklist(["snake", "kebab"])),
        rename: v.optional(stringRecord),
        off: v.optional(strings),
      }),
    ]),
  ),
  audit: v.optional(v.boolean()),
  schedules: v.optional(v.record(v.string(), v.literal(false))),
  api: v.optional(
    v.union([
      v.string(),
      v.literal(false),
      v.strictObject({ schema: v.string(), functions: v.optional(strings) }),
    ]),
  ),
};

const disabledRow = v.strictObject({
  table: v.string(),
  id: v.string(),
  disabledAt: v.optional(v.string()),
  status: v.optional(v.string()),
  active: v.optional(strings),
});

const activeTenantSource = v.union([
  v.picklist(["claim", "resolver"]),
  v.strictObject({ profileColumn: v.string(), key: v.optional(v.string()) }),
]);

const permissionsBlock = v.strictObject({
  ...blockEntries,
  model: v.optional(v.picklist(["roles", "catalog", "provider", "custom"])),
  roles: v.optional(v.record(v.string(), strings)),
  functions: v.optional(
    v.strictObject({
      can: v.optional(v.string()),
      tenantIdsWith: v.optional(v.string()),
      isPlatform: v.optional(v.string()),
      canUser: v.optional(v.string()),
      canAssign: v.optional(v.string()),
      canAssignFor: v.optional(v.string()),
      permissionClaims: v.optional(v.string()),
    }),
  ),
  platformClaim: v.optional(v.string()),
  scopes: v.optional(v.record(v.string(), strings)),
  clients: v.optional(
    v.record(
      v.pipe(v.string(), v.minLength(1)),
      v.union([v.literal(true), strings]),
    ),
  ),
  interactiveOnly: v.optional(strings),
  disabled: v.optional(
    v.strictObject({
      tenant: v.optional(v.union([v.string(), disabledRow])),
      user: v.optional(v.union([v.string(), disabledRow])),
      userKey: v.optional(v.string()),
    }),
  ),
  activeTenant: v.optional(activeTenantSource),
});

/**
 * `blocks`: a list of block names and `{ block, name?, ...entry }` objects. The
 * schema checks the keys every block shares; `resolveConfig` checks the tables,
 * columns, functions, actions, hooks and entities each module declares. The
 * object keyed by block name is rejected with the codemod that converts it.
 */
const blockListEntry = v.strictObject({
  ...blockEntries,
  block: v.string(),
  name: v.optional(v.string()),
});

/** The `permissions` entry takes the permissions block's own keys. */
const permissionsListEntry = v.strictObject({
  ...permissionsBlock.entries,
  block: v.literal("permissions"),
  name: v.optional(v.string()),
});

const listEntry = v.lazy((input) =>
  typeof input === "string"
    ? v.string()
    : typeof input === "object" &&
        input !== null &&
        "block" in input &&
        input.block === "permissions"
      ? permissionsListEntry
      : blockListEntry,
);

// SAFETY: resolveConfig checks the names each block narrows.
const blocksSchema = v.lazy((input) =>
  Array.isArray(input)
    ? v.array(listEntry)
    : v.never("blocks is a list of names and { block, name?, ... } objects."),
) as v.GenericSchema<unknown, BlocksList | BlocksInput>;

const SCOPE_NAME = /^[a-z][a-z0-9_]*$/;

const scopeName = v.pipe(
  v.string(),
  v.regex(SCOPE_NAME, "Use lower case letters, digits and _"),
);

const membershipScope = v.union([
  v.strictObject({ column: v.string() }),
  v.strictObject({ value: v.string() }),
]);

const authorization = v.strictObject({
  apiVersion: v.literal(1),
  name: v.string(),
  scopes: v.array(
    v.strictObject({
      name: scopeName,
      idType: v.optional(v.picklist(SCOPE_ID_TYPES)),
      parent: v.optional(v.string()),
    }),
  ),
  tenantScope: scopeName,
  functions: v.strictObject({
    idsWith: v.string(),
    isPlatform: v.string(),
    idsReaching: v.optional(v.string()),
    idsWithFor: v.optional(v.string()),
    isPlatformFor: v.optional(v.string()),
    memberIds: v.optional(v.string()),
    memberIdsFor: v.optional(v.string()),
    teamIdsOf: v.optional(v.string()),
    canAssign: v.optional(v.string()),
    canAssignFor: v.optional(v.string()),
    roleIn: v.optional(v.string()),
    permissionsFor: v.optional(v.string()),
    isApprover: v.optional(v.string()),
    isApproverMany: v.optional(v.string()),
    holdersOf: v.optional(v.string()),
    actorMayWrite: v.optional(v.string()),
    permitted: v.optional(v.string()),
    rowsWith: v.optional(v.string()),
    rowsWithFor: v.optional(v.string()),
    roleOn: v.optional(v.string()),
    portalSubjects: v.optional(v.string()),
    portalParties: v.optional(v.string()),
    subject: v.optional(v.string()),
    subjectForTenant: v.optional(v.string()),
    bootstrapPermissions: v.optional(v.string()),
    approverFor: v.optional(v.string()),
    managedUsers: v.optional(v.string()),
    canIn: v.optional(v.string()),
    tenantsWithPlan: v.optional(v.string()),
  }),
  requires: v.optional(
    v.array(
      v.strictObject({
        function: v.string(),
        args: v.optional(v.string()),
        role: v.string(),
      }),
    ),
  ),
  permissions: v.optional(
    v.array(
      v.strictObject({
        key: v.string(),
        sqlComplete: v.optional(v.boolean()),
        scopes: v.optional(strings),
        levels: v.optional(strings),
      }),
    ),
  ),
  operations: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        permission: v.pipe(v.string(), v.minLength(1)),
        meta: v.optional(
          v.strictObject({
            risk: v.optional(v.picklist(["low", "medium", "high"])),
            effects: v.optional(
              v.array(
                v.picklist([
                  "read",
                  "write",
                  "delete",
                  "external",
                  "pay",
                  "publish",
                  "access",
                ]),
              ),
            ),
            title: v.optional(v.string()),
          }),
        ),
        approval: v.optional(
          v.strictObject({
            steps: v.array(v.record(v.string(), v.unknown())),
            mode: v.optional(v.picklist(["sequential", "parallel"])),
            effects: v.optional(strings),
          }),
        ),
      }),
    ),
  ),
  doctor: v.optional(
    v.strictObject({
      command: v.array(v.string()),
      cwd: v.optional(v.string()),
      timeoutMs: v.optional(v.pipe(v.number(), v.integer(), v.minValue(1))),
    }),
  ),
  actionKeys: v.optional(
    v.strictObject({
      blocks: v.optional(
        v.record(v.string(), v.record(v.string(), v.string())),
      ),
      recordTypes: v.optional(
        v.record(v.string(), v.record(v.string(), v.string())),
      ),
      buckets: v.optional(
        v.record(v.string(), v.record(v.string(), v.string())),
      ),
      topics: v.optional(
        v.record(v.string(), v.record(v.string(), v.string())),
      ),
    }),
  ),
  memberships: v.optional(
    v.array(
      v.strictObject({
        table: v.string(),
        userColumn: v.string(),
        userKey: v.optional(v.string()),
        scope: membershipScope,
        idColumn: v.string(),
        rolesTable: v.optional(v.string()),
        disabledAt: v.optional(v.string()),
      }),
    ),
  ),
  suspension: v.optional(
    v.strictObject({
      user: v.optional(v.union([v.string(), disabledRow])),
      tenant: v.optional(disabledRow),
      userKey: v.optional(v.string()),
    }),
  ),
  roleSources: v.optional(
    v.array(
      v.strictObject({
        table: v.string(),
        role: v.strictObject({
          column: v.string(),
          through: v.strictObject({
            table: v.string(),
            id: v.string(),
            column: v.string(),
            tenant: v.optional(v.string()),
            where: v.optional(v.string()),
          }),
        }),
      }),
    ),
  ),
  platformRoles: v.optional(
    v.strictObject({
      table: v.string(),
      user: v.string(),
      role: v.string(),
      through: v.optional(
        v.strictObject({
          table: v.string(),
          id: v.string(),
          column: v.string(),
          where: v.optional(v.string()),
        }),
      ),
      canAssign: v.optional(v.string()),
      canAssignFor: v.optional(v.string()),
    }),
  ),
  personas: v.optional(
    v.union([
      v.literal("roles"),
      v.array(
        v.strictObject({
          name: scopeName,
          setup: v.string(),
          claims: v.optional(v.record(v.string(), v.unknown())),
          permissions: strings,
        }),
      ),
    ]),
  ),
  fixtureRoles: v.optional(
    v.array(
      v.strictObject({
        name: scopeName,
        setup: v.string(),
        permissions: strings,
        claims: v.optional(v.record(v.string(), v.unknown())),
      }),
    ),
  ),
  decidingColumns: v.optional(
    v.array(
      v.pipe(
        v.string(),
        v.regex(
          /^[A-Za-z_][\w$]*\.[A-Za-z_][\w$]*\.[A-Za-z_][\w$]*$/,
          "Use schema.table.column",
        ),
      ),
    ),
  ),
  tokenHook: v.optional(
    v.strictObject({
      function: v.string(),
      tenantClaim: v.optional(v.string()),
      activeOrganizationFrom: v.optional(activeTenantSource),
      ownedClaims: v.pipe(strings, v.minLength(1, "List at least one claim")),
      truncatedClaim: v.optional(v.string()),
      teamIdsTruncatedClaim: v.optional(v.string()),
      registeredClaims: v.optional(
        v.array(v.strictObject({ name: v.string(), function: v.string() })),
      ),
      budget: v.optional(
        v.strictObject({
          claims: strings,
          bytes: v.pipe(
            v.number(),
            v.integer("Use a whole number of bytes"),
            v.minValue(1, "Use at least 1 byte"),
          ),
          truncatedClaim: v.optional(v.string()),
        }),
      ),
      markers: v.optional(
        v.strictObject({
          hook: v.optional(v.string()),
          grants: v.optional(v.string()),
        }),
      ),
      grantsCommand: v.optional(v.string()),
    }),
  ),
  versions: v.optional(blockSchemas.authorizationVersionsSchema),
  delegation: v.optional(
    v.strictObject({
      scopes: v.optional(v.record(v.string(), strings)),
      interactiveOnly: v.optional(strings),
      clients: v.optional(
        v.record(
          v.pipe(v.string(), v.minLength(1)),
          v.union([v.literal(true), strings]),
        ),
      ),
    }),
  ),
  wildcards: v.optional(v.picklist(["all", "prefix", "none"])),
  fieldWrites: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        columns: v.optional(strings),
        hint: v.optional(v.string()),
      }),
    ),
  ),
  fieldViews: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        view: v.string(),
        fieldsColumn: v.optional(v.string()),
      }),
    ),
  ),
  readLogged: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        function: v.string(),
        permission: v.string(),
        args: v.optional(
          v.strictObject({
            permission: v.optional(v.string()),
            ids: v.optional(v.string()),
            purpose: v.optional(v.string()),
          }),
        ),
        purposeHint: v.optional(v.string()),
      }),
    ),
  ),
  tables: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        share: v.picklist(["tenant", "row"]),
        permissions: strings,
      }),
    ),
  ),
  sharedFunctions: v.optional(
    v.record(
      v.string(),
      v.strictObject({ tables: strings, permissions: strings }),
    ),
  ),
  permissionFilters: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        keyArgument: v.pipe(v.number(), v.integer(), v.minValue(0)),
        tenantArgument: v.optional(
          v.pipe(v.number(), v.integer(), v.minValue(0)),
        ),
      }),
    ),
  ),
  tenantIdSets: v.optional(
    v.record(
      v.string(),
      v.strictObject({ args: v.string(), idType: v.string() }),
    ),
  ),
  problems: v.optional(strings),
});

const checkedAuthorization = v.pipe(
  authorization,
  v.rawCheck(({ dataset, addIssue }) => {
    if (!dataset.typed) {
      return;
    }

    for (const problem of scopeProblems(dataset.value)) {
      addIssue({ message: problem });
    }
  }),
);

const jsonSchema = v.record(v.string(), v.unknown());

/** A JSON Schema object, or a `"./file.ts#name"` module reference. */
const jsonSchemaOrRef = v.union([jsonSchema, v.string()]);

const presetInstance = v.strictObject({
  ...instanceKeys,
  names: v.optional(stringRecord),
  subjects: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        team: v.optional(v.strictObject({ actions: strings })),
        auditReads: v.optional(v.boolean()),
      }),
    ),
  ),
  options: v.optional(jsonSchema),
});

const onDelete = v.optional(v.picklist(APP_ON_DELETE_ACTIONS));

const appTableEntries = {
  columns: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        type: v.picklist(APP_COLUMN_TYPES),
        nullable: v.optional(v.boolean()),
        default: v.optional(v.string()),
        unique: v.optional(v.boolean()),
        references: v.optional(
          v.union([
            v.strictObject({ table: v.string(), onDelete }),
            v.strictObject({ block: v.string(), table: v.string(), onDelete }),
          ]),
        ),
        format: v.optional(v.picklist(APP_COLUMN_FORMATS)),
        options: v.optional(v.array(v.string())),
        min: v.optional(v.number()),
        max: v.optional(v.number()),
        comment: v.optional(v.string()),
        identity: v.optional(v.boolean()),
        access: v.optional(v.picklist(APP_COLUMN_ACCESS)),
        encrypted: v.optional(v.boolean()),
        lookup: v.optional(v.boolean()),
        translatable: v.optional(v.boolean()),
        locales: v.optional(v.array(v.string())),
      }),
    ),
  ),
  timestamps: v.optional(v.boolean()),
  id: v.optional(v.picklist(["uuid", "bigint"])),
  unique: v.optional(v.array(v.array(v.string()))),
  indexes: v.optional(v.array(v.array(v.string()))),
  comment: v.optional(v.string()),
  auditReads: v.optional(v.boolean()),
  embedding: v.optional(
    v.strictObject({
      content: v.array(v.string()),
      dimensions: v.number(),
      type: v.optional(v.picklist(["vector", "halfvec"])),
      index: v.optional(v.picklist(["full", "binary"])),
      schedule: v.optional(v.string()),
      batch: v.optional(v.number()),
    }),
  ),
  columnGroups: v.optional(
    v.record(
      v.string(),
      v.strictObject({ columns: v.array(v.string()), update: v.string() }),
    ),
  ),
  subject: v.optional(
    v.strictObject({
      type: v.string(),
      title: v.optional(v.string()),
      url: v.optional(v.string()),
      search: v.optional(
        v.strictObject({
          title: v.optional(v.string()),
          body: v.optional(v.array(v.string())),
        }),
      ),
      permissions: v.optional(v.record(v.string(), v.string())),
      rank: v.optional(
        v.union([
          v.literal(true),
          v.strictObject({ group: v.optional(v.string()) }),
        ]),
      ),
      softDelete: v.optional(v.boolean()),
      versions: v.optional(
        v.union([
          v.literal(true),
          v.strictObject({
            columns: v.optional(strings),
            auto: v.optional(v.boolean()),
          }),
        ]),
      ),
    }),
  ),
  rollups: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        table: v.string(),
        via: v.string(),
        aggregate: v.picklist(APP_ROLLUP_AGGREGATES),
        column: v.optional(v.string()),
        where: v.optional(
          v.strictObject({ column: v.string(), equals: v.string() }),
        ),
      }),
    ),
  ),
  lookups: v.optional(
    v.record(
      v.string(),
      v.strictObject({ via: v.string(), column: v.string() }),
    ),
  ),
  events: v.optional(
    v.union([
      v.literal(true),
      v.strictObject({
        on: v.optional(v.array(v.picklist(APP_TABLE_EVENT_KINDS))),
        include: v.optional(strings),
      }),
    ]),
  ),
  search: v.optional(
    v.union([
      v.literal(true),
      v.strictObject({ columns: v.optional(strings) }),
    ]),
  ),
};

const appTableOwner = v.optional(v.picklist(["inherit", "user", "none"]));

const appTables = v.record(
  v.string(),
  v.strictObject({ ...appTableEntries, owner: appTableOwner }),
);

/** A `/create` design keeps `scope` until designs move to the config shape. */
const designAppTables = v.record(
  v.string(),
  v.strictObject({ ...appTableEntries, scope: appTableOwner }),
);

const FLAT = {
  source: v.optional(sourceSchema),
  schemas: v.optional(strings),
  casing: v.optional(v.picklist(["snake", "camel"])),
  tables: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        casing: v.optional(v.picklist(["snake", "camel"])),
        exclude: v.optional(v.boolean()),
        serviceRole: v.optional(v.boolean()),
        relations: v.optional(stringRecord),
        insertOptional: v.optional(strings),
      }),
    ),
  ),
  file: v.optional(v.string()),
  postgrestVersion: v.optional(v.string()),
  records: v.optional(v.boolean()),
  hooks: v.optional(hooksSchema),
  json: v.optional(
    v.record(
      v.string(),
      v.union(
        [
          v.strictObject({
            import: v.string(),
            schema: v.optional(jsonSchemaOrRef),
          }),
          v.strictObject({
            type: v.string(),
            schema: v.optional(jsonSchemaOrRef),
          }),
          v.strictObject({ schema: v.string() }),
        ],
        "Use { import } or { type } with an optional schema, or { schema: './file.ts#name' }",
      ),
    ),
  ),
  codecs: v.optional(
    v.strictObject({
      timestamptz: v.optional(v.picklist(["string", "instant", "utc"])),
      int8: v.optional(v.picklist(["number", "string", "bigint"])),
      numeric: v.optional(v.picklist(["number", "string"])),
    }),
  ),
  relations: v.optional(
    v.strictObject({ nullableUnderRls: v.optional(v.boolean()) }),
  ),
  sensitive: v.optional(strings),
  storagePaths: v.optional(stringRecord),
  functions: v.optional(
    v.record(
      v.string(),
      v.strictObject({
        notNull: v.optional(v.union([v.literal(true), strings])),
        returns: v.optional(
          v.union([
            v.strictObject({ schema: v.string() }),
            v.strictObject({ type: v.string() }),
            v.strictObject({ import: v.string() }),
          ]),
        ),
        errors: v.optional(strings),
        problems: v.optional(stringRecord),
      }),
    ),
  ),
  expose: v.optional(
    v.record(
      v.string(),
      v.union([
        privileges,
        v.strictObject({
          anon: v.optional(privileges),
          authenticated: v.optional(privileges),
          serviceRole: v.optional(privileges),
        }),
        v.strictObject({
          execute: v.array(v.picklist(["anon", "authenticated"])),
          serviceRole: v.optional(v.boolean()),
        }),
      ]),
    ),
  ),
  readSets: v.optional(strings),
  generators: v.optional(v.array(generator)),
  frameworks: v.optional(v.array(framework)),
  organization: v.optional(
    v.strictObject({
      column: v.optional(v.string()),
      onMissing: v.optional(v.picklist(["error", "skip"])),
      header: v.optional(v.string()),
    }),
  ),
  claims: v.optional(
    v.strictObject({
      scope: v.optional(v.string()),
      features: v.optional(v.string()),
      memberships: v.optional(v.string()),
      permissions: v.optional(v.string()),
    }),
  ),
  buckets: v.optional(v.record(v.string(), bucketSchema)),
  topics: v.optional(stringRecord),
  realtime: v.optional(
    v.strictObject({
      tables: v.optional(strings),
      global: v.optional(strings),
      users: v.optional(stringRecord),
      policies: v.optional(v.strictObject({ from: strings, file: v.string() })),
      triggers: v.optional(
        v.array(
          v.strictObject({
            topic: v.string(),
            table: v.string(),
            values: v.optional(triggerValues),
            events: v.optional(
              v.array(v.picklist(["insert", "update", "delete"])),
            ),
            event: v.optional(
              v.union([
                v.string(),
                v.strictObject({
                  insert: v.optional(v.string()),
                  update: v.optional(v.string()),
                  delete: v.optional(v.string()),
                }),
              ]),
            ),
            payload: v.optional(
              v.union([
                v.picklist(["keys", "row"]),
                v.record(
                  v.string(),
                  v.union([triggerValue, v.strictObject({ sql: v.string() })]),
                ),
              ]),
            ),
            topics: v.optional(
              v.array(
                v.strictObject({
                  topic: v.string(),
                  values: v.optional(triggerValues),
                }),
              ),
            ),
            functionSchema: v.optional(v.string()),
            dedupe: v.optional(v.picklist(["transaction"])),
            dedupeKey: v.optional(v.pipe(v.array(v.string()), v.minLength(1))),
            when: v.optional(
              v.strictObject({
                changed: v.pipe(v.array(v.string()), v.minLength(1)),
              }),
            ),
          }),
        ),
      ),
    }),
  ),
  entitlements: v.optional(
    v.strictObject({
      customer: v.optional(v.string()),
      key: v.optional(v.string()),
      memberships: v.optional(v.picklist(["tenant", "provider"])),
      source: v.optional(
        v.union([
          v.picklist(["stripe-sync", "custom"]),
          v.strictObject({
            plans: v.strictObject({
              subscriptions: v.strictObject({
                table: v.string(),
                tenant: v.string(),
                plan: v.string(),
                status: v.optional(v.string()),
                activeStatuses: v.optional(strings),
              }),
              features: v.strictObject({
                table: v.string(),
                plan: v.string(),
                feature: v.string(),
                included: v.optional(v.string()),
                value: v.optional(v.string()),
              }),
            }),
          }),
        ]),
      ),
      claim: v.optional(
        v.union([
          v.literal(false),
          v.strictObject({
            maxTenants: v.optional(v.number()),
            keys: v.optional(stringRecord),
          }),
        ]),
      ),
    }),
  ),
  authorization: v.optional(checkedAuthorization),
  shares: v.optional(
    v.strictObject({
      tables: v.optional(
        v.record(
          v.string(),
          v.strictObject({
            share: v.picklist(["tenant", "row"]),
            permissions: strings,
          }),
        ),
      ),
      functions: v.optional(
        v.record(
          v.string(),
          v.strictObject({ tables: strings, permissions: strings }),
        ),
      ),
    }),
  ),
  vectorSearch: v.optional(
    v.record(
      v.string(),
      v.union([
        v.string(),
        v.strictObject({
          column: v.string(),
          distance: v.optional(v.picklist(["cosine", "l2", "inner_product"])),
          type: v.optional(v.picklist(["vector", "halfvec"])),
          index: v.optional(v.picklist(["full", "binary"])),
          dimensions: v.optional(v.number()),
          rescore: v.optional(v.number()),
          key: v.optional(v.string()),
          hybrid: v.optional(
            v.strictObject({
              tsvector: v.string(),
              config: v.optional(v.string()),
              k: v.optional(v.number()),
            }),
          ),
          boost: v.optional(v.string()),
          prefilter: v.optional(strings),
          predicate: v.optional(v.string()),
          boostMode: v.optional(v.picklist(["multiply", "add"])),
          order: v.optional(v.string()),
          modelColumn: v.optional(v.string()),
        }),
      ]),
    ),
  ),
  recordTypes: v.optional(
    v.record(
      v.pipe(
        v.string(),
        v.regex(
          /^[a-z][a-z0-9_-]{0,62}$/,
          "a subject type is lowercase letters, digits, hyphens and underscores",
        ),
      ),
      v.strictObject({
        table: v.string(),
        alias: v.optional(v.string()),
        id: v.optional(v.string()),
        idType: v.optional(v.string()),
        tenant: v.optional(v.union([v.string(), v.literal(false)])),
        title: v.optional(v.string()),
        url: v.optional(v.string()),
        permissions: v.optional(blockSchemas.subjectPermissionsSchema),
        scope: v.optional(v.string()),
        cascade: v.optional(v.boolean()),
        history: v.optional(v.array(v.string())),
        deletedAt: v.optional(v.string()),
        template: v.optional(
          v.union([
            v.string(),
            v.strictObject({
              column: v.string(),
              children: v.optional(
                v.array(
                  v.strictObject({ table: v.string(), column: v.string() }),
                ),
              ),
            }),
          ]),
        ),
        held: v.optional(v.string()),
        readAccess: v.optional(v.picklist(["tenant", "record"])),
        team: v.optional(v.strictObject({ actions: strings })),
        auditReads: v.optional(v.boolean()),
        search: v.optional(blockSchemas.subjectSearchSchema),
        rank: v.optional(
          v.strictObject({ column: v.string(), group: v.optional(v.string()) }),
        ),
        versions: v.optional(
          v.strictObject({ columns: strings, auto: v.boolean() }),
        ),
      }),
    ),
  ),
  appTables: v.optional(appTables),
  blocks: v.optional(blocksSchema),
  sql: v.optional(
    v.strictObject({
      workflow: v.optional(v.picklist(["pg-delta", "migra", "migrations"])),
      layout: v.optional(v.picklist(["flat", "structured"])),
      dir: v.optional(v.string()),
      prefix: v.optional(v.string()),
      testsDir: v.optional(v.string()),
      postgresMajor: v.optional(
        v.pipe(v.number(), v.integer(), v.minValue(15)),
      ),
      assumed: v.optional(
        v.strictObject({
          schemas: v.optional(
            v.array(
              v.pipe(
                v.string(),
                v.regex(
                  /^[^*]+$/,
                  "an assumed schema is an exact name, without *",
                ),
              ),
            ),
          ),
          queues: v.optional(v.array(v.pipe(v.string(), v.nonEmpty()))),
        }),
      ),
      schema: v.optional(v.string()),
      api: v.optional(v.string()),
      audit: v.optional(v.boolean()),
      owner: v.optional(v.picklist(["tenant", "user", "none"])),
      ownTablePolicies: v.optional(v.picklist(["block", "app"])),
      tenantScope: v.optional(blockSchemas.tenantScopeSchema),
      tenantColumn: v.optional(v.string()),
      brand: v.optional(
        v.strictObject({
          table: v.string(),
          column: v.string(),
          tenant: v.optional(v.string()),
        }),
      ),
    }),
  ),
  seed: v.optional(
    v.strictObject({
      entry: v.optional(v.string()),
      file: v.optional(v.string()),
      perTenant: v.optional(v.string()),
      defaults: v.optional(
        v.union([
          v.boolean(),
          v.strictObject({
            onCreate: v.optional(v.boolean()),
            locale: v.optional(v.string()),
            variants: v.optional(v.record(v.string(), v.string())),
          }),
        ]),
      ),
      sample: v.optional(
        v.strictObject({
          size: v.optional(v.picklist(["s", "m", "l"])),
          seed: v.optional(v.number()),
          locale: v.optional(v.string()),
          file: v.optional(v.string()),
        }),
      ),
    }),
  ),
  specs: v.optional(
    v.strictObject({
      entry: v.optional(v.string()),
      outputs: v.optional(
        v.array(
          v.strictObject({
            format: v.pipe(v.string(), v.minLength(1)),
            version: v.optional(v.string()),
            file: v.optional(v.string()),
            overlays: v.optional(strings),
            serialize: v.optional(v.picklist(["json", "yaml"])),
            ui: v.optional(
              v.picklist(["scalar", "swagger", "redoc", "elements", "rapidoc"]),
            ),
          }),
        ),
      ),
      failOn: v.optional(v.picklist(["error", "warning", "never"])),
      manifest: v.optional(v.string()),
    }),
  ),
  doctor: v.optional(
    v.strictObject({
      ignore: v.optional(strings),
      only: v.optional(strings),
      strict: v.optional(v.boolean()),
      format: v.optional(v.picklist(["text", "sarif", "github"])),
      file: v.optional(v.string()),
      sources: v.optional(strings),
      policyHelperLimit: v.optional(v.number()),
      probeBudgetMs: v.optional(v.pipe(v.number(), v.minValue(0))),
      policies: v.optional(v.strictObject({ max: v.optional(v.number()) })),
      parallelReads: v.optional(v.number()),
      sealTriggers: v.optional(strings),
      claimsLimit: v.optional(v.number()),
      migrationSafety: v.optional(
        v.strictObject({ since: v.optional(v.string()) }),
      ),
      baseline: v.optional(v.string()),
    }),
  ),
  env: v.optional(
    v.strictObject({
      file: v.optional(v.string()),
      prefix: v.optional(v.string()),
      map: v.optional(v.record(v.string(), v.string())),
    }),
  ),
  adapters: v.optional(v.array(v.picklist(INTEGRATIONS))),
  skills: v.optional(
    v.strictObject({ agents: v.optional(v.array(v.picklist(SKILLS_AGENTS))) }),
  ),
  keys: v.optional(v.strictObject({ file: v.optional(v.string()) })),
};

const pickEntries = <const K extends keyof typeof FLAT>(
  keys: readonly K[],
): Pick<typeof FLAT, K> =>
  // SAFETY: every key comes from FLAT, so the picked object has exactly K.
  Object.fromEntries(keys.map((key) => [key, FLAT[key]])) as Pick<
    typeof FLAT,
    K
  >;

const ENTRIES = {
  database: v.optional(
    v.strictObject(
      pickEntries([
        "source",
        "schemas",
        "sql",
        "seed",
        "expose",
        "buckets",
        "realtime",
        "topics",
        "vectorSearch",
      ]),
    ),
  ),
  auth: v.optional(
    v.strictObject({
      tenant: v.optional(
        v.strictObject({
          claim: v.optional(v.string()),
          column: v.optional(v.string()),
          onMissing: v.optional(v.picklist(["error", "skip"])),
          header: v.optional(v.string()),
        }),
      ),
      ...pickEntries(["claims", "authorization", "entitlements"]),
    }),
  ),
  recordTypes: FLAT.recordTypes,
  shares: FLAT.shares,
  blocks: FLAT.blocks,
  adapters: FLAT.adapters,
  gen: v.optional(
    v.strictObject({
      tasks: v.optional(v.array(v.picklist(GEN_TASKS))),
      watchInterval: v.optional(
        v.pipe(v.number(), v.minValue(1, "must be a positive number of ms")),
      ),
      contentMapper: v.optional(v.boolean()),
      tableModules: v.optional(v.boolean()),
      serverTables: v.optional(v.picklist(["lazy", "eager"])),
      descriptions: v.optional(v.boolean()),
      constants: v.optional(v.boolean()),
      types: v.optional(
        v.strictObject({
          tables: v.optional(
            v.strictObject({ only: v.optional(v.array(v.string())) }),
          ),
          defaultSchema: v.optional(v.string()),
          also: v.optional(v.array(v.string())),
        }),
      ),
      blockModules: v.optional(v.boolean()),
      functionWrappers: v.optional(v.boolean()),
      events: v.optional(v.boolean()),
      permissionCatalog: v.optional(v.boolean()),
      entityPages: v.optional(
        v.strictObject({
          pages: v.array(entityPageSchema),
          appDir: v.optional(v.string()),
          server: v.optional(
            v.strictObject({ module: v.string(), export: v.string() }),
          ),
          scaleDir: v.optional(v.string()),
        }),
      ),
      entityApi: v.optional(
        v.strictObject({
          entities: v.array(
            v.union([
              v.string(),
              v.strictObject({
                entity: v.string(),
                operations: v.optional(
                  v.array(
                    v.picklist(["list", "get", "create", "update", "delete"]),
                  ),
                ),
                path: v.optional(v.string()),
              }),
            ]),
          ),
          basePath: v.optional(v.string()),
          emitters: v.optional(v.array(v.string())),
          appDir: v.optional(v.string()),
          server: v.optional(
            v.strictObject({ module: v.string(), export: v.string() }),
          ),
          dir: v.optional(v.string()),
          info: v.optional(
            v.strictObject({ title: v.string(), version: v.string() }),
          ),
        }),
      ),
      clientBlocks: v.optional(v.array(v.string())),
      serverBlocks: v.optional(v.record(v.string(), v.array(v.string()))),
      powersync: v.optional(powersyncGenSchema),
      api: v.optional(
        v.strictObject({
          expose: v.optional(v.picklist(["all", "used"])),
          exposeAlso: v.optional(v.array(v.string())),
          types: v.optional(v.boolean()),
        }),
      ),
      ...pickEntries([
        "file",
        "casing",
        "postgrestVersion",
        "records",
        "hooks",
        "tables",
        "json",
        "codecs",
        "relations",
        "sensitive",
        "storagePaths",
        "functions",
        "generators",
        "frameworks",
        "readSets",
      ]),
    }),
  ),
  api: v.optional(v.strictObject(pickEntries(["specs"]))),
  tooling: v.optional(
    v.strictObject(pickEntries(["doctor", "env", "keys", "skills"])),
  ),
} satisfies { [K in keyof Required<EnvironmentConfig>]: v.GenericSchema };

const EnvironmentSchema = v.strictObject(ENTRIES);

/**
 * The shape of a `/create` design; `parseDesign` adds the rules a schema can't
 * state.
 */
/**
 * A preset name, or the conventions that differ from the defaults and the
 * blocks.
 */
const PresetSchema = v.union([
  v.pipe(v.string(), v.minLength(1)),
  v.strictObject({
    ...Object.fromEntries(
      CONVENTION_FIELDS.map((field) => [
        field.key,
        v.optional(
          field.multi === true
            ? v.array(v.picklist(field.values))
            : v.picklist(field.values),
        ),
      ]),
    ),
    blocks: v.optional(v.array(v.string())),
    instances: v.optional(v.record(v.string(), presetInstance)),
  }),
]);

const DesignSchema = v.strictObject({
  version: v.optional(v.pipe(v.number(), v.integer(), v.minValue(0))),
  preset: v.optional(PresetSchema),
  appTables: v.optional(designAppTables),
  positions: v.optional(
    v.record(v.string(), v.pipe(v.array(v.number()), v.length(2))),
  ),
  seeds: v.optional(
    v.strictObject({
      variants: v.optional(v.record(v.string(), v.string())),
      locale: v.optional(v.string()),
      sample: v.optional(
        v.strictObject({
          size: v.picklist(["s", "m", "l"]),
          seed: v.pipe(v.number(), v.integer(), v.minValue(0)),
        }),
      ),
    }),
  ),
});

const ConfigSchema = v.strictObject({
  $schema: v.optional(v.string()),
  preset: v.optional(PresetSchema),
  ...ENTRIES,
  $env: v.optional(v.record(v.string(), EnvironmentSchema)),
  $development: v.optional(EnvironmentSchema),
  $production: v.optional(EnvironmentSchema),
  $test: v.optional(EnvironmentSchema),
  $ci: v.optional(EnvironmentSchema),
} satisfies { [K in keyof Required<BetterSupabaseConfig>]: v.GenericSchema });

/** Each issue as `path: message`, the path in config keys. */
export function configIssues(value: unknown): string[] {
  const auth =
    typeof value === "object" && value !== null && "auth" in value
      ? value.auth
      : undefined;

  if (
    typeof value === "object" &&
    value !== null &&
    typeof auth === "object" &&
    auth !== null &&
    "authorization" in auth
  ) {
    const provider = auth.authorization;

    const problem =
      typeof provider === "object" && provider !== null
        ? providerApiProblem(provider)
        : undefined;

    if (problem !== undefined) {
      const { authorization: _, ...rest } = auth;

      return [
        `auth.authorization.apiVersion: ${problem}`,
        ...configIssues({ ...value, auth: rest }),
      ];
    }
  }

  const result = v.safeParse(ConfigSchema, value);

  if (result.success) {
    return [];
  }

  return result.issues.map((issue) => {
    const path = v.getDotPath(issue);

    return path ? `${path}: ${issue.message}` : issue.message;
  });
}

/** Every path where the schema and `BetterSupabaseConfig` disagree. */
type ConfigDrift = ParityPaths<
  v.InferOutput<typeof ConfigSchema>,
  BetterSupabaseConfig
>;

/**
 * Adds a `drift` key naming the paths, so `satisfies` fails while there are
 * any.
 */
type InStep<T, Drift> = [Drift] extends [never] ? T : T & { drift: Drift };

/**
 * The schemas `scripts/gen-config-schema.ts` renders into
 * `schemas/config-v1.json`.
 */
export interface ConfigSchemas {
  readonly config: v.GenericSchema;
  readonly environment: v.GenericSchema;
  readonly moduleConfig: v.GenericSchema;
  readonly permissionsBlock: v.GenericSchema;
  readonly privilege: v.GenericSchema;
  readonly triggerValue: v.GenericSchema;
  /** Checked by a function, so the renderer writes its JSON Schema. */
  readonly generator: v.GenericSchema;
  /** A framework binding, checked by a function as `generator` is. */
  readonly framework: v.GenericSchema;
  /** A `/create` design, rendered into `schemas/design-v1.json`. */
  readonly design: v.GenericSchema;
}

const SCHEMAS = {
  config: ConfigSchema,
  environment: EnvironmentSchema,
  moduleConfig: v.strictObject(blockEntries),
  permissionsBlock,
  privilege,
  triggerValue,
  generator,
  framework,
  design: DesignSchema,
} satisfies InStep<ConfigSchemas, ConfigDrift>;

export const configSchemas = (): ConfigSchemas => SCHEMAS;
