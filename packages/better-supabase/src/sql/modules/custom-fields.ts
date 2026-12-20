import type { CustomFieldsEvents } from "../../blocks/custom-fields/events.ts";
import type { CustomFieldType } from "../../core/contracts/field-formats.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { FieldCipherContribution } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { CUSTOM_FIELD_TYPES } from "../../core/contracts/field-formats.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import {
  CUSTOM_FIELD_VALIDATORS,
  customFieldValueCheck,
  formatValidatorSql,
} from "../format-checks.ts";
import { RANK_KEY_PATTERN, rankAfter } from "../rank-sql.ts";
import { loadRecord } from "../record-guard.ts";
import {
  ensureCheck,
  fail,
  lockTable,
  schemaPreamble,
  userGrant,
} from "../shared.ts";
import { subjectActionCheck, subjectReadable } from "../subjects.ts";
import { archiveFunctions } from "./custom-fields-archive.ts";
import {
  FIELD_LIST_FUNCTIONS,
  fieldListFunctions,
  fieldListsOn,
} from "./custom-fields-filter.ts";
import {
  hideDefinition,
  hideValue,
  sensitiveFlagGuard,
} from "./custom-fields-guard.ts";
import {
  checkSubjectColumns,
  FIELD_ACTIONS,
  fieldReadGate,
  fieldSubjects,
  keyedContract,
  keyedFields,
  keyedOptions,
  recordReadSubjects,
} from "./custom-fields-keyed.ts";
import { listDefinitions } from "./custom-fields-list.ts";
import {
  FIELD_VALUE_ENTITY_COLUMN,
  entityCheck,
  fieldValueImportTargets,
  importFieldValue,
  importsOn,
  installFieldPack,
  packsOn,
  perEntityValues,
  scopesOn,
} from "./custom-fields-packs.ts";
import {
  scopeColumns,
  scopeFunctions,
  scopeMatch,
} from "./custom-fields-scope.ts";
import { FIELD_CIPHER_PREFIX } from "./field-encryption.ts";
import { OPERATIONS } from "./permissions-model.ts";

/** The custom field types whose values `encrypt_field_definition` encrypts. */
const ENCRYPTABLE_TYPES: readonly CustomFieldType[] = [
  "text",
  "email",
  "url",
  "bsn",
  "iban",
  "phone_e164",
];

const EVENTS: BlockSqlEvents<CustomFieldsEvents> = {
  "field_definition.created": {
    subject: "custom-fields",
    payload: ["organizationId", "id", "entity"],
  },
  "field_definition.updated": {
    subject: "custom-fields",
    payload: ["organizationId", "id", "entity"],
  },
  "field_definition.archived": {
    subject: "custom-fields",
    payload: ["organizationId", "id"],
  },
  "field_definition.restored": {
    subject: "custom-fields",
    payload: ["organizationId", "id"],
  },
  "field_definition.purged": {
    subject: "custom-fields",
    payload: ["organizationId", "id"],
  },
  "field_value.set": {
    subject: "field-values",
    payload: ["organizationId", "id", "subjectType", "subjectId"],
  },
  "field_value.deleted": {
    subject: "field-values",
    payload: ["organizationId", "id", "subjectType", "subjectId"],
  },
  "field_value.viewed": {
    subject: "field-values",
    payload: ["organizationId", "subjectType", "subjectId", "ids"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    field_definition: {
      table: "definitions",
      singular: "field_definition",
      keyed: true,
      primary: true,
    },
  },
  events: EVENTS,
  options: [
    "layout",
    "auditReads",
    "rankType",
    "readAccess",
    "packs",
    "scopes",
  ],
  tables: {
    definitions: {
      name: "field_definitions",
      app: { unused: () => ["encrypted"] },
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        entity: "entity",
        key: "key",
        label: "label",
        type: "type",
        required: "required",
        sensitive: "sensitive",
        permission: "permission",
        rank: "rank",
        encrypted: "encrypted",
        pack: "pack",
        packVersion: "pack_version",
        scopeType: "scope_type",
        scopeId: "scope_id",
        archivedAt: "archived_at",
      },
      optional: [
        "rank",
        "encrypted",
        "pack",
        "packVersion",
        "scopeType",
        "scopeId",
        "archivedAt",
      ],
    },
    options: {
      name: "field_options",
      app: {},
      optionalTable: true,
      columns: {
        id: "id",
        definition: "definition_id",
        value: "value",
        label: "label",
        rank: "rank",
      },
      optional: ["rank"],
    },
    values: {
      name: "field_values",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        definition: "definition_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        valueText: "value_text",
        valueNumber: "value_number",
        valueDate: "value_date",
        valueBool: "value_bool",
        optionId: "option_id",
        valueJson: "value_json",
        valueUrl: "value_url",
        valueEmail: "value_email",
        key: "key",
        label: "label",
        type: "type",
        rank: "rank",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: [
        "definition",
        "valueJson",
        "subjectType",
        "subjectId",
        "optionId",
        "valueUrl",
        "valueEmail",
        "key",
        "label",
        "type",
        "rank",
        "createdAt",
        "updatedAt",
      ],
      typed: ["type", "subjectType"],
    },
  },
};

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const layout = ctx.text("layout", "normalized");
  const inline = layout === "inline";

  if (layout !== "inline" && layout !== "normalized" && layout !== "keyed") {
    throw new TypeError(
      'blocks.custom-fields.options.layout must be "normalized", "inline" or "keyed"',
    );
  }

  if (layout !== "normalized" && ctx.option("scopes") !== undefined) {
    throw new TypeError(
      'blocks.custom-fields.options.scopes applies only to layout "normalized"',
    );
  }

  const manageKey = ctx.permission(
    "manage",
    OPERATIONS["custom-fields.manage"],
  );

  const { rankType, readAccess } = keyedOptions(ctx);

  if (layout === "keyed") {
    return `${schemaPreamble(ctx)}
${formatValidatorSql(ctx.schemaName, CUSTOM_FIELD_VALIDATORS)}
${keyedFields(
  ctx,
  {
    manage: manageKey,
    read: ctx.permission("read", OPERATIONS["custom-fields.read"]),
  },
  { rankType, readAccess },
)}`;
  }

  if (rankType !== "text") {
    throw new TypeError(
      'blocks.custom-fields.options.rankType applies only to layout "keyed"',
    );
  }

  checkSubjectColumns(ctx, false);

  const subjects = fieldSubjects(ctx);
  const recordSubjects = recordReadSubjects(subjects, readAccess);

  const keyed = subjects.find(
    ([, subject]) => subject.extra["keys"] !== undefined,
  );

  if (keyed !== undefined) {
    throw new TypeError(
      `blocks.custom-fields.on.${keyed[0]}.keys applies only to layout "keyed"`,
    );
  }

  if (readAccess === "record" && subjects.length === 0) {
    throw new TypeError(
      'blocks.custom-fields.options.readAccess "record" needs record types in config.recordTypes or blocks.custom-fields.on',
    );
  }

  const subjectWrite = subjectActionCheck(
    ctx,
    subjects,
    { type: "set_field_value.subject_type", id: "set_field_value.subject_id" },
    FIELD_ACTIONS,
  );

  const definitions = ctx.table("definitions");
  const ranked = !inline && ctx.has("definitions", "rank");
  const rank = ranked ? ctx.col("definitions", "rank") : "";
  const values = ctx.table("values");
  const manage = manageKey;

  const purge =
    ctx.namedKey("purge") === undefined
      ? manage
      : ctx.permission("purge", OPERATIONS["custom-fields.manage"]);

  const read = ctx.permission("read", OPERATIONS["custom-fields.read"]);

  const sensitive = ctx.permission(
    "sensitive",
    OPERATIONS["custom-fields.sensitive"],
  );

  const encryption = encrypts(ctx) ? ctx.of("field-encryption") : undefined;

  const encrypted =
    encryption === undefined
      ? ""
      : `coalesce(d.${ctx.col("definitions", "encrypted")}, false)`;

  const audited = ctx.flag("auditReads", false);

  const logRead = ctx.read(
    "get_field_values.subject_type",
    "get_field_values.subject_id",
    "get_field_values",
  );

  if (audited && !ctx.installed("audit")) {
    throw new TypeError(
      "blocks.custom-fields.options.auditReads needs the audit block; add it to blocks",
    );
  }

  const archivable = !inline && ctx.has("definitions", "archivedAt");
  const archivedAt = archivable ? ctx.col("definitions", "archivedAt") : "";

  const archivedError = fail(
    "CUSTOM_FIELD_ARCHIVED",
    "field is archived; restore it first",
    "55000",
  );

  const baseTables = ctx.manages
    ? `${
        inline
          ? ""
          : `create table if not exists ${definitions} (
  ${ctx.col("definitions", "id")} uuid primary key default gen_random_uuid(),
  ${ctx.col("definitions", "tenant")} ${ctx.idType} not null,
  ${ctx.col("definitions", "entity")} text not null,
  ${ctx.col("definitions", "key")} text not null,
  ${ctx.col("definitions", "label")} text not null,
  ${ctx.col("definitions", "type")} text not null,
  ${ctx.col("definitions", "required")} boolean not null default false,
  ${ctx.col("definitions", "sensitive")} boolean not null default false,
  ${ctx.col("definitions", "permission")} text,
${ctx.has("definitions", "encrypted") ? `  ${ctx.col("definitions", "encrypted")} boolean not null default false,\n` : ""}${packsOn(ctx) ? `  ${ctx.col("definitions", "pack")} text,\n  ${ctx.col("definitions", "packVersion")} integer,\n` : ""}${scopesOn(ctx) ? `  ${ctx.col("definitions", "scopeType")} text,\n  ${ctx.col("definitions", "scopeId")} text,\n` : ""}${ranked ? `  ${rank} text collate "C" not null default 'V',\n` : ""}  unique (${ctx.col("definitions", "tenant")}, ${ctx.col("definitions", "entity")}, ${ctx.col("definitions", "key")})
);
${typeCheck(ctx, definitions)}
${lockTable(definitions, { read: true })}
`
      }create table if not exists ${values} (
  ${ctx.col("values", "id")} uuid primary key default gen_random_uuid(),
  ${ctx.col("values", "tenant")} ${ctx.idType} not null,
  ${inline || !ctx.has("values", "definition") ? "" : `${ctx.col("values", "definition")} uuid references ${definitions} (${ctx.col("definitions", "id")}) on delete cascade,`}
  ${ctx.col("values", "subjectType")} text not null,
  ${ctx.col("values", "subjectId")} text not null,
  ${ctx.col("values", "valueText")} text,
  ${ctx.col("values", "valueNumber")} numeric,
  ${ctx.col("values", "valueDate")} date,
  ${ctx.col("values", "valueBool")} boolean,
  ${ctx.col("values", "optionId")} uuid${ctx.has("values", "valueJson") ? `,` : ""}
  ${ctx.has("values", "valueJson") ? `${ctx.col("values", "valueJson")} jsonb` : ""}
  ${inline || !ctx.has("values", "definition") || perEntityValues(ctx) ? "" : `, unique (${ctx.col("values", "tenant")}, ${ctx.col("values", "subjectType")}, ${ctx.col("values", "subjectId")}, ${ctx.col("values", "definition")})`}
);
${lockTable(values, { read: true })}
${inline || !ctx.has("values", "definition") ? "" : `create index if not exists ${ctx.naming.rename("field_values_definition_idx")} on ${values} (${ctx.col("values", "definition")});`}
`
    : !inline && ctx.has("definitions", "encrypted")
      ? `alter table ${definitions} add column if not exists ${ctx.col("definitions", "encrypted")} boolean not null default false;
${packColumns(ctx, definitions)}${scopeColumns(ctx, definitions)}`
      : inline
        ? ""
        : `${packColumns(ctx, definitions)}${scopeColumns(ctx, definitions)}`;

  const tables = `${baseTables}${archivable ? `alter table ${definitions} add column if not exists ${archivedAt} timestamptz;\n` : ""}`;

  const perEntity = perEntityValues(ctx);

  // The organization's values, or with a legal entity the entity's value where
  // it has one and the organization's value where it doesn't.
  const readableValues = perEntity
    ? `(select distinct on (x.${ctx.col("values", "definition")}) x.* from ${values} x
    where x.${ctx.col("values", "tenant")} = get_field_values.tenant
      and x.${ctx.col("values", "subjectType")} = get_field_values.subject_type
      and x.${ctx.col("values", "subjectId")} = get_field_values.subject_id
      and (x.${FIELD_VALUE_ENTITY_COLUMN} is null or x.${FIELD_VALUE_ENTITY_COLUMN} = get_field_values.legal_entity)
    order by x.${ctx.col("values", "definition")}, x.${FIELD_VALUE_ENTITY_COLUMN} nulls last)`
    : values;

  const entityChecked = entityCheck(ctx, "upsert_field_definition.entity");
  const entityGuard = entityChecked === "" ? "" : `${entityChecked}\n  `;

  const visible = inline
    ? "true"
    : `not coalesce(d.${ctx.col("definitions", "sensitive")}, false)
        or ${ctx.scope.can(`v.${ctx.col("values", "tenant")}`, `coalesce(d.${ctx.col("definitions", "permission")}, ${sensitive})`)}`;

  // The check get_field_values applies to a value's subject, for a value
  // loaded by id into v_type and v_subject: a caller who fails it gets the
  // missing answer.
  const valueReadable = (tenant: string): string =>
    fieldReadGate(
      "v_type",
      recordSubjects,
      readAccess === "record" && recordSubjects.length === subjects.length,
      {
        record: subjectReadable(ctx, recordSubjects, {
          type: "v_type",
          id: "v_subject",
          tenant,
        }),
        tenant: ctx.scope.can(tenant, read),
      },
    );

  // Setting a value again replaces it (and seals it once, in the insert)
  // instead of failing on the unique key of tenant, record and field, which
  // gains the legal entity with per-entity values.
  const definitionOn = !inline && ctx.has("values", "definition");
  const upserts = definitionOn;

  // A scoped field is set only on records of its parent.
  const scopeGuard = (definition: string, type: string, id: string): string =>
    definitionOn && scopesOn(ctx)
      ? `
  if exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = ${definition} and not (${scopeMatch(ctx, subjects, "d", type, id)})) then
    ${fail("CUSTOM_FIELD_SCOPE_MISMATCH", "the field is scoped to another parent than this record's", "22023")}
  end if;`
      : "";

  const valueWrite = subjectActionCheck(
    ctx,
    subjects,
    { type: "v_type", id: "v_subject" },
    FIELD_ACTIONS,
  );

  const sealed = (value: string, tenant: string, definition: string): string =>
    encrypted === ""
      ? value
      : `case when exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = ${definition} and d.${ctx.col("definitions", "encrypted")}) then ${encryption?.fn("field_encrypt")}('tenant:' || ${tenant}::text, ${value}) else ${value} end`;

  return `${schemaPreamble(ctx)}
${inline ? "" : `${formatValidatorSql(ctx.schemaName, CUSTOM_FIELD_VALIDATORS)}\n`}-- A sensitive value is returned only when the caller holds the field's
-- permission, or custom_fields.sensitive.read when the field names none.
${tables}
create or replace function ${ctx.fn("upsert_field_definition")}(tenant ${ctx.idType}, entity text, key text, label text, type text, sensitive boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_inserted boolean;
  v_last text;
  v_rank text;
begin
  if not (auth.role() = 'service_role' or ${ctx.scope.can("upsert_field_definition.tenant", manage)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to manage custom fields")}
  end if;
  ${
    inline
      ? fail("FIELD_INLINE", "inline fields have no definition row", "0A000")
      : `${entityGuard}${
          ranked
            ? `select max(d.${rank} collate "C") into v_last from ${definitions} d
    where d.${ctx.col("definitions", "tenant")} = upsert_field_definition.tenant and d.${ctx.col("definitions", "entity")} = upsert_field_definition.entity;
  v_rank := ${rankAfter("v_last")};
  `
            : ""
        }${
          archivable
            ? `if exists (select 1 from ${definitions} d
    where d.${ctx.col("definitions", "tenant")} = upsert_field_definition.tenant and d.${ctx.col("definitions", "entity")} = upsert_field_definition.entity
      and d.${ctx.col("definitions", "key")} = upsert_field_definition.key and d.${archivedAt} is not null) then
    ${archivedError}
  end if;
  `
            : ""
        }${sensitiveFlagGuard(ctx, sensitive)}insert into ${definitions} (${ctx.col("definitions", "tenant")}, ${ctx.col("definitions", "entity")}, ${ctx.col("definitions", "key")}, ${ctx.col("definitions", "label")}, ${ctx.col("definitions", "type")}, ${ctx.col("definitions", "sensitive")}${ranked ? `, ${rank}` : ""})
  values (upsert_field_definition.tenant, upsert_field_definition.entity, upsert_field_definition.key, upsert_field_definition.label, upsert_field_definition.type, coalesce(upsert_field_definition.sensitive, false)${ranked ? ", v_rank" : ""})
  on conflict (${ctx.col("definitions", "tenant")}, ${ctx.col("definitions", "entity")}, ${ctx.col("definitions", "key")})
  do update set ${ctx.col("definitions", "label")} = excluded.${ctx.col("definitions", "label")}, ${ctx.col("definitions", "sensitive")} = excluded.${ctx.col("definitions", "sensitive")}
  returning ${ctx.col("definitions", "id")}, xmax = 0 into v_id, v_inserted;`
  }
  ${createdOrUpdated("v_inserted", (verb) =>
    ctx.record({
      type: `field_definition.${verb}`,
      payload: `jsonb_build_object('organizationId', upsert_field_definition.tenant, 'id', v_id, 'entity', upsert_field_definition.entity)`,
      subject: `'custom-fields/' || coalesce(v_id::text, upsert_field_definition.key)`,
      tenant: "upsert_field_definition.tenant",
      audit: false,
    }),
  )}
  return jsonb_build_object('id', v_id);
end;
$$;
${userGrant(`${ctx.fn("upsert_field_definition")}(${ctx.idType}, text, text, text, text, boolean)`)}

drop function if exists ${ctx.fn("get_field_values")}(${ctx.idType}, text, text${perEntity ? "" : ", uuid"});\ncreate or replace function ${ctx.fn("get_field_values")}(tenant ${ctx.idType}, subject_type text, subject_id text${perEntity ? ", legal_entity uuid default null" : ""})
returns jsonb
language plpgsql
${audited ? "volatile" : ctx.readVolatility()}
security definer
set search_path = ''
as $$
declare
  v_values jsonb;${encrypted === "" ? "" : `\n  v_key text;`}${audited ? `\n  v_read jsonb;` : ""}
begin${encrypted === "" ? "" : `\n  v_key := ${encryption?.fn("field_key")}('tenant:' || get_field_values.tenant::text, false);`}
  select coalesce(jsonb_agg(jsonb_build_object('id', v.${ctx.col("values", "id")}, 'text', ${encrypted === "" ? `v.${ctx.col("values", "valueText")}` : `case when ${encrypted} then ${encryption?.fn("field_open")}(v_key, v.${ctx.col("values", "valueText")}) else v.${ctx.col("values", "valueText")} end`})), '[]'::jsonb)${
    audited
      ? `,
    jsonb_agg(v.${ctx.col("values", "id")}) filter (where ${inline ? "true" : [encrypted, `coalesce(d.${ctx.col("definitions", "sensitive")}, false)`].filter((part) => part !== "").join(" or ")})`
      : ""
  }
  into v_values${audited ? ", v_read" : ""}
  from ${readableValues} v
  ${inline ? "" : `left join ${definitions} d on d.${ctx.col("definitions", "id")} = v.${ctx.col("values", "definition")}`}
  where v.${ctx.col("values", "tenant")} = get_field_values.tenant
    and v.${ctx.col("values", "subjectType")} = get_field_values.subject_type
    and v.${ctx.col("values", "subjectId")} = get_field_values.subject_id${
      inline || !scopesOn(ctx)
        ? ""
        : `
    and ${scopeMatch(ctx, subjects, "d", `v.${ctx.col("values", "subjectType")}`, `v.${ctx.col("values", "subjectId")}`)}`
    }
    and (auth.role() = 'service_role' or ${fieldReadGate(
      "get_field_values.subject_type",
      recordSubjects,
      readAccess === "record" && recordSubjects.length === subjects.length,
      {
        record: subjectReadable(ctx, recordSubjects, {
          type: "get_field_values.subject_type",
          id: "get_field_values.subject_id",
          tenant: "get_field_values.tenant",
        }),
        tenant: ctx.scope.can("get_field_values.tenant", read),
      },
    )})
    and (${visible});${
      audited
        ? `
  if v_read is not null then
    ${ctx.audit({
      type: "field_value.viewed",
      payload: `jsonb_build_object('organizationId', get_field_values.tenant, 'subjectType', get_field_values.subject_type, 'subjectId', get_field_values.subject_id, 'ids', v_read)`,
      subject: `'field-values/' || get_field_values.subject_id`,
      tenant: "get_field_values.tenant",
      audit: {
        category: "read",
        targetType: "field_value",
        recordId: "get_field_values.subject_id",
        summary: `'Read ' || jsonb_array_length(v_read)::text || ' protected field value(s) of ' || get_field_values.subject_type`,
      },
    })}
  end if;`
        : ""
    }${
      logRead === ""
        ? ""
        : `
  if jsonb_array_length(v_values) > 0 then
    ${logRead}
  end if;`
    }
  return v_values;
end;
$$;
${userGrant(`${ctx.fn("get_field_values")}(${ctx.idType}, text, text${perEntity ? ", uuid" : ""})`)}

drop function if exists ${ctx.fn("set_field_value")}(${ctx.idType}, text, text, uuid, text${perEntity ? "" : ", uuid"});\ncreate or replace function ${ctx.fn("set_field_value")}(tenant ${ctx.idType}, subject_type text, subject_id text, definition uuid, value text${perEntity ? ", legal_entity uuid default null" : ""})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$${upserts ? "\n#variable_conflict use_column" : ""}
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or ${ctx.scope.can("set_field_value.tenant", manage)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to set custom fields")}
  end if;${
    subjectWrite === undefined
      ? ""
      : `
  if not ${subjectWrite} then
    ${fail("FIELD_SUBJECT_FORBIDDEN", "not allowed to set fields on this record")}
  end if;`
  }${
    inline
      ? ""
      : `
${
  archivable
    ? `  if exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = set_field_value.definition and d.${archivedAt} is not null) then
    ${archivedError}
  end if;
`
    : ""
}  if exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = set_field_value.definition and not (${customFieldValueCheck(`d.${ctx.col("definitions", "type")}`, "set_field_value.value", ctx.schemaName)})) then
    ${fail("CUSTOM_FIELD_VALUE_INVALID", "the value doesn't match the field's format", "22023")}
  end if;${scopeGuard("set_field_value.definition", "set_field_value.subject_type", "set_field_value.subject_id")}`
  }
  insert into ${values} (${ctx.col("values", "tenant")}, ${ctx.has("values", "definition") && !inline ? `${ctx.col("values", "definition")}, ` : ""}${ctx.col("values", "subjectType")}, ${ctx.col("values", "subjectId")}, ${ctx.col("values", "valueText")}${perEntity ? `, ${FIELD_VALUE_ENTITY_COLUMN}` : ""})
  values (set_field_value.tenant, ${ctx.has("values", "definition") && !inline ? "set_field_value.definition, " : ""}set_field_value.subject_type, set_field_value.subject_id, ${
    encrypted === ""
      ? "set_field_value.value"
      : `case when exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = set_field_value.definition and d.${ctx.col("definitions", "encrypted")}) then ${encryption?.fn("field_encrypt")}('tenant:' || set_field_value.tenant::text, set_field_value.value) else set_field_value.value end`
  }${perEntity ? ", set_field_value.legal_entity" : ""})${
    upserts
      ? `
  on conflict (${ctx.col("values", "tenant")}, ${ctx.col("values", "subjectType")}, ${ctx.col("values", "subjectId")}, ${ctx.col("values", "definition")}${perEntity ? `, (coalesce(${FIELD_VALUE_ENTITY_COLUMN}, '00000000-0000-0000-0000-000000000000'::uuid))` : ""})
  do update set ${ctx.col("values", "valueText")} = excluded.${ctx.col("values", "valueText")}`
      : ""
  }
  returning ${ctx.col("values", "id")} into v_id;
  ${ctx.record({
    type: "field_value.set",
    payload: `jsonb_build_object('organizationId', set_field_value.tenant, 'id', v_id, 'subjectType', set_field_value.subject_type, 'subjectId', set_field_value.subject_id)`,
    subject: `'field-values/' || v_id::text`,
    tenant: "set_field_value.tenant",
    audit: false,
  })}
  return jsonb_build_object('id', v_id);
end;
$$;
${userGrant(`${ctx.fn("set_field_value")}(${ctx.idType}, text, text, uuid, text${perEntity ? ", uuid" : ""})`)}

-- Changes the value of one field value row. The row's subject and field stay.
create or replace function ${ctx.fn("update_field_value")}(value_id uuid, value text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_type text;
  v_subject text;${definitionOn ? "\n  v_definition uuid;" : ""}
begin
  ${loadRecord(
    `select v.${ctx.col("values", "tenant")}, v.${ctx.col("values", "subjectType")}, v.${ctx.col("values", "subjectId")}${definitionOn ? `, v.${ctx.col("values", "definition")}` : ""}
  into v_tenant, v_type, v_subject${definitionOn ? ", v_definition" : ""}
  from ${values} v where v.${ctx.col("values", "id")} = update_field_value.value_id;`,
    fail("CUSTOM_FIELD_VALUE_NOT_FOUND", "field value not found", "P0002"),
    hideValue(
      ctx,
      "v_tenant",
      valueReadable,
      fail("CUSTOM_FIELD_VALUE_NOT_FOUND", "field value not found", "P0002"),
    ),
  )}
  if not (auth.role() = 'service_role' or ${ctx.scope.can("v_tenant", manage)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to set custom fields")}
  end if;${
    valueWrite === undefined
      ? ""
      : `
  if not ${valueWrite} then
    ${fail("FIELD_SUBJECT_FORBIDDEN", "not allowed to set fields on this record")}
  end if;`
  }${
    definitionOn
      ? `
  if exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = v_definition and not (${customFieldValueCheck(`d.${ctx.col("definitions", "type")}`, "update_field_value.value", ctx.schemaName)})) then
    ${fail("CUSTOM_FIELD_VALUE_INVALID", "the value doesn't match the field's format", "22023")}
  end if;${scopeGuard("v_definition", "v_type", "v_subject")}`
      : ""
  }
  update ${values} set ${ctx.col("values", "valueText")} = ${sealed("update_field_value.value", "v_tenant", definitionOn ? "v_definition" : "null::uuid")}
  where ${ctx.col("values", "id")} = update_field_value.value_id;
  ${ctx.record({
    type: "field_value.set",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', update_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject)`,
    subject: `'field-values/' || update_field_value.value_id::text`,
    tenant: "v_tenant",
    audit: false,
  })}
  return jsonb_build_object('id', update_field_value.value_id);
end;
$$;
${userGrant(`${ctx.fn("update_field_value")}(uuid, text)`)}

-- Removes one field value.
create or replace function ${ctx.fn("delete_field_value")}(value_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_type text;
  v_subject text;
begin
  ${loadRecord(
    `select v.${ctx.col("values", "tenant")}, v.${ctx.col("values", "subjectType")}, v.${ctx.col("values", "subjectId")}
  into v_tenant, v_type, v_subject
  from ${values} v where v.${ctx.col("values", "id")} = delete_field_value.value_id;`,
    fail("CUSTOM_FIELD_VALUE_NOT_FOUND", "field value not found", "P0002"),
    hideValue(
      ctx,
      "v_tenant",
      valueReadable,
      fail("CUSTOM_FIELD_VALUE_NOT_FOUND", "field value not found", "P0002"),
    ),
  )}
  if not (auth.role() = 'service_role' or ${ctx.scope.can("v_tenant", manage)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to delete this field value")}
  end if;${
    valueWrite === undefined
      ? ""
      : `
  if not ${valueWrite} then
    ${fail("FIELD_SUBJECT_FORBIDDEN", "not allowed to delete fields on this record")}
  end if;`
  }
  delete from ${values} where ${ctx.col("values", "id")} = delete_field_value.value_id;
  ${ctx.record({
    type: "field_value.deleted",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', delete_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject)`,
    subject: `'field-values/' || delete_field_value.value_id::text`,
    tenant: "v_tenant",
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${ctx.fn("delete_field_value")}(uuid)`)}

${archiveFunctions(ctx, { archivable, archivedAt, definitions, inline, manage, purge })}
${inline ? "" : listDefinitions(ctx, definitions, rank, read)}${inline ? "" : scopeFunctions(ctx, subjects, { definitions, manage, read, rank })}${inline ? "" : fieldListFunctions(ctx, subjects, read)}${ranked ? rankDefinition(ctx, definitions, rank, manage) : ""}${encrypted === "" ? "" : encryptDefinition(ctx, definitions, values, manage)}${packsOn(ctx) ? installFieldPack(ctx, manage) : ""}${
    importsOn(ctx)
      ? importFieldValue(ctx, {
          seal: (value) =>
            encrypted === ""
              ? value
              : `case when exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = v_definition and d.${ctx.col("definitions", "encrypted")}) then ${encryption?.fn("field_encrypt")}('tenant:' || v_tenant::text, ${value}) else ${value} end`,
          scope: (definition, type, id) =>
            scopesOn(ctx)
              ? `if exists (select 1 from ${definitions} d where d.${ctx.col("definitions", "id")} = ${definition} and not (${scopeMatch(ctx, subjects, "d", type, id)})) then
    ${fail("IMPORT_ITEM_INVALID", "the field is scoped to another parent than this record's", "22023")}
  end if;`
              : "",
          record: ctx.record({
            type: "field_value.set",
            payload: `jsonb_build_object('organizationId', v_tenant, 'id', v_row, 'subjectType', v_type, 'subjectId', v_subject)`,
            subject: `'field-values/' || v_row::text`,
            tenant: "v_tenant",
            audit: false,
          }),
        })
      : ""
  }`;
}

/**
 * The pack columns of a definitions table the module doesn't create, added when
 * the table has them mapped.
 */
function packColumns(ctx: BlockSqlContext, definitions: string): string {
  return packsOn(ctx)
    ? `alter table ${definitions} add column if not exists ${ctx.col("definitions", "pack")} text;
alter table ${definitions} add column if not exists ${ctx.col("definitions", "packVersion")} integer;
`
    : "";
}

/**
 * Whether definitions can be encrypted: a definition table with the column, and
 * the field-encryption block.
 */
function encrypts(ctx: BlockSqlContext): boolean {
  return (
    ctx.text("layout", "normalized") !== "inline" &&
    ctx.has("definitions", "encrypted") &&
    ctx.installed("field-encryption")
  );
}

/**
 * The encrypted text values, so `rotate_field_key` seals them again under a
 * tenant's new key and `field_key_status` counts the encrypted fields.
 */
function encryptedValues(
  own: BlockSqlContext,
): readonly FieldCipherContribution[] {
  if (own.mode === "custom" || !encrypts(own)) {
    return [];
  }

  const definitions = own.table("definitions");
  const d = (logical: string): string => own.col("definitions", logical);

  return [
    {
      table: own.table("values"),
      column: own.col("values", "valueText"),
      owner: `'tenant:' || (x.${own.col("values", "tenant")})::text`,
      fields: (owner) =>
        `select count(*) from ${definitions} d where d.${d("encrypted")} and 'tenant:' || (d.${d("tenant")})::text = ${owner}`,
    },
  ];
}

/**
 * `encrypt_field_definition(definition)`: turns encryption on for a text field
 * and encrypts the values it already has with the tenant's data key. There is
 * no way back: a field that holds ciphertext stays encrypted.
 */
function encryptDefinition(
  ctx: BlockSqlContext,
  definitions: string,
  values: string,
  manage: string,
): string {
  const encryption = ctx.of("field-encryption");
  const id = ctx.col("definitions", "id");
  const encrypted = ctx.col("definitions", "encrypted");
  const valueText = ctx.col("values", "valueText");

  return `
-- Encrypts a text field and the values it already has. It can't be undone.
create or replace function ${ctx.fn("encrypt_field_definition")}(definition uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_type text;
  v_key text;
begin
  ${loadRecord(`select ${ctx.col("definitions", "tenant")}, ${ctx.col("definitions", "type")} into v_tenant, v_type from ${definitions} where ${id} = encrypt_field_definition.definition;`, fail("CUSTOM_FIELD_NOT_FOUND", "field not found", "P0002"), hideDefinition(ctx, "v_tenant", fail("CUSTOM_FIELD_NOT_FOUND", "field not found", "P0002")))}
  if not (auth.role() = 'service_role' or ${ctx.scope.can("v_tenant", manage)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to manage custom fields")}
  end if;
  if v_type not in (${ENCRYPTABLE_TYPES.map((type) => sqlString(type)).join(", ")}) then
    ${fail("FIELD_NOT_ENCRYPTABLE", "only text fields can be encrypted", "22023")}
  end if;
  v_key := ${encryption.fn("field_key")}('tenant:' || v_tenant::text, true);
  update ${definitions} set ${encrypted} = true where ${id} = encrypt_field_definition.definition;
  update ${values} set ${valueText} = ${encryption.fn("field_seal")}(v_key, ${valueText})
  where ${ctx.col("values", "definition")} = encrypt_field_definition.definition
    and ${valueText} is not null
    and left(${valueText}, ${String(FIELD_CIPHER_PREFIX.length)}) <> ${sqlString(FIELD_CIPHER_PREFIX)};
  return true;
end;
$$;
${userGrant(`${ctx.fn("encrypt_field_definition")}(uuid)`)}
`;
}

/** The type check, named so a later release can widen it. */
function typeCheck(ctx: BlockSqlContext, definitions: string): string {
  const column = ctx.colName("definitions", "type");

  return ensureCheck(
    definitions,
    ctx.naming.rename("bsb_field_definitions_type"),
    `${sqlIdent(column)} in (${CUSTOM_FIELD_TYPES.map(sqlString).join(", ")})`,
  );
}

function rankDefinition(
  ctx: BlockSqlContext,
  definitions: string,
  rank: string,
  manage: string,
): string {
  return `
-- Sets a field's rank key, from rankBetween over its neighbours' keys.
create or replace function ${ctx.fn("rank_field_definition")}(definition uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
begin
  if rank_field_definition.rank is null or rank_field_definition.rank !~ ${RANK_KEY_PATTERN} then
    ${fail("CUSTOM_FIELD_RANK_INVALID", "not a rank key", "22023")}
  end if;
  ${loadRecord(`select ${ctx.col("definitions", "tenant")} into v_tenant from ${definitions} where ${ctx.col("definitions", "id")} = rank_field_definition.definition;`, fail("CUSTOM_FIELD_NOT_FOUND", "field not found", "P0002"), hideDefinition(ctx, "v_tenant", fail("CUSTOM_FIELD_NOT_FOUND", "field not found", "P0002")))}
  if not (auth.role() = 'service_role' or ${ctx.scope.can("v_tenant", manage)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to manage custom fields")}
  end if;
  update ${definitions} set ${rank} = rank_field_definition.rank where ${ctx.col("definitions", "id")} = rank_field_definition.definition;
  return true;
end;
$$;
${userGrant(`${ctx.fn("rank_field_definition")}(uuid, text)`)}
`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  if (ctx.text("layout", "normalized") === "keyed") {
    return keyedContract();
  }

  return [
    {
      name: "upsert_field_definition",
      args: ["{id}", "text", "text", "text", "text", "boolean"],
      returns: "jsonb",
    },
    {
      name: "get_field_values",
      args: [
        "{id}",
        "text",
        "text",
        ...(perEntityValues(ctx) ? (["uuid"] as const) : []),
      ],
      returns: "jsonb",
    },
    {
      name: "set_field_value",
      args: [
        "{id}",
        "text",
        "text",
        "uuid",
        "text",
        ...(perEntityValues(ctx) ? (["uuid"] as const) : []),
      ],
      returns: "jsonb",
    },
    { name: "update_field_value", args: ["uuid", "text"], returns: "jsonb" },
    { name: "delete_field_value", args: ["uuid"], returns: "boolean" },
    { name: "purge_field_definition", args: ["uuid"], returns: "boolean" },
    ...(ctx.text("layout", "normalized") !== "inline" &&
    ctx.has("definitions", "archivedAt")
      ? (["archive_field_definition", "restore_field_definition"] as const).map(
          (name) => ({ name, args: ["uuid"], returns: "jsonb" }) as const,
        )
      : []),
    ...(ctx.text("layout", "normalized") === "inline"
      ? []
      : [
          {
            name: "list_field_definitions",
            args: [
              "{id}",
              "text",
              ...(ctx.has("definitions", "archivedAt")
                ? (["boolean"] as const)
                : []),
            ],
            returns: "jsonb",
          },
          {
            name: "page_field_definitions",
            args: ["{id}", "jsonb"],
            returns: "jsonb",
          },
          { name: "get_field_definition", args: ["uuid"], returns: "jsonb" },
        ]),
    ...(encrypts(ctx)
      ? [
          {
            name: "encrypt_field_definition",
            args: ["uuid"],
            returns: "boolean",
          },
        ]
      : []),
    ...(packsOn(ctx)
      ? [
          {
            name: "install_field_pack",
            args: ["{id}", "jsonb"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(fieldListsOn(ctx)
      ? FIELD_LIST_FUNCTIONS.map(
          ({ name, args }) =>
            ({
              name,
              args: [...args],
              returns:
                name === "field_filter_subjects"
                  ? "text"
                  : name === "field_sort_definition"
                    ? "uuid"
                    : "text",
            }) as const,
        )
      : []),
    ...(scopesOn(ctx)
      ? [
          {
            name: "scope_field_definition",
            args: ["uuid", "text", "text"],
            returns: "jsonb",
          },
          {
            name: "list_subject_field_definitions",
            args: ["{id}", "text", "text"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.text("layout", "normalized") !== "inline" &&
    ctx.has("definitions", "rank")
      ? [
          {
            name: "rank_field_definition",
            args: ["uuid", "text"],
            returns: "boolean",
          },
        ]
      : []),
  ];
}

export const CUSTOM_FIELDS: BlockSqlDefinition = {
  name: "custom-fields",
  scopes: ["tenant"],
  title: "Custom fields",
  description:
    "Field definitions, options and typed values. A sensitive value is readable only with the field's permission. Inline layout stores the definition on the value row.",
  requires: ["memberships", "permissions"],
  integrates: [
    "outbox",
    "field-encryption",
    "audit",
    "subjects",
    "legal-entities",
    "imports",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 5,
  contributes: {
    imports: fieldValueImportTargets,
    "field-encryption": encryptedValues,
  },
  names: NAMES,
  contract,
  upgrades: [
    {
      from: 4,
      description:
        "field_definitions gains the nullable scope_type and scope_id columns: a definition scoped to a parent record (one pipeline, one project) applies only to that parent's records. scope_field_definition sets the scope and list_subject_field_definitions reads the definitions of one record. A tenant-wide definition keeps both columns null.",
      sql: () => "",
    },
  ],
  build,
  unusedPermissions: (ctx) => {
    if (ctx.text("layout", "normalized") !== "keyed") {
      return [];
    }

    const { readAccess } = keyedOptions(ctx);
    const subjects = fieldSubjects(ctx);

    return [
      "sensitive",
      ...(readAccess === "record" &&
      recordReadSubjects(subjects, readAccess).length === subjects.length
        ? ["read"]
        : []),
    ];
  },
};
