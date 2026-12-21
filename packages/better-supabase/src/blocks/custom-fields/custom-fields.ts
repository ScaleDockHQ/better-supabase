import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { BulkCallOptions, BulkReport } from "../../core/bulk.ts";
import type { CustomFieldType } from "../../core/contracts/field-formats.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { RankNeighbors } from "../../core/rank-result.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockTenantOptions } from "../shared.ts";
import type { FieldPack } from "./pack.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { bulkItems } from "../../core/bulk.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import {
  neighborsForIndex,
  rankBetweenResult,
} from "../../core/rank-result.ts";
import { AsyncResult } from "../../core/result.ts";
import {
  blockCall,
  isRecord,
  nullableText,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { fieldDefinitionListSurface } from "./lists.ts";

export interface CustomFieldsOptions extends BlockTenantOptions {
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<CustomFields>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** The packs `installPacks` installs: `blocks.custom-fields.options.packs`. */
  readonly packs?: readonly FieldPack[];
}

/** What `install_field_pack` reports. */
export interface FieldPackInstall {
  readonly pack: string;
  readonly version: number;
  readonly created: number;
  readonly updated: number;
  readonly unchanged: number;
}

/** Reads and writes values of one legal entity (the legal-entities block). */
export interface FieldEntityScope {
  /**
   * The legal entity. Reads return its value where it has one and the
   * organization's value where it doesn't; writes store the entity's value.
   */
  readonly legalEntity?: string;
}

/** A parent record a field is scoped to (ADR 1330). */
export interface FieldScope {
  /** The scope type the record type declares in `on.<type>.scopes`. */
  readonly type: string;
  /** The parent's id, such as a pipeline id. */
  readonly id: string;
}

export interface FieldDefinition {
  readonly id: string;
}

export interface FieldDefinitionDetail extends FieldDefinition {
  readonly entity: string;
  readonly key: string;
  readonly label: string;
  /** A `CustomFieldType`, or the value an adopted table stores. */
  readonly type: string;
  readonly required: boolean;
  readonly sensitive: boolean;
  /**
   * Whether values are stored as ciphertext under the tenant's Vault key
   * (`encryptDefinition`). Always `false` without the `field-encryption`
   * block.
   */
  readonly encrypted: boolean;
  /**
   * The rank key, for `reorderDefinition`; absent when definitions aren't
   * ranked.
   */
  readonly rank?: string;
  /** The field pack that installed the definition, if one did. */
  readonly pack?: string;
  readonly packVersion?: number;
  /**
   * The parent the field is scoped to, such as `{ type: "pipeline", id }`; the
   * field applies only to records of that parent. Absent for a tenant-wide
   * field.
   */
  readonly scope?: FieldScope;
  /**
   * When the field was archived; `page` leaves archived fields out unless the
   * `archived` filter is set.
   */
  readonly archivedAt?: string;
}

/** One field value row from `readValuesFor` in the inline layout. */
export interface InlineFieldValue {
  readonly id: string;
  readonly text: string | null;
}

/**
 * One field value row from `readValuesFor` in the normalized layout, carrying
 * its definition metadata. Sensitive and encrypted fields are never returned.
 */
export interface NormalizedFieldValue extends InlineFieldValue {
  readonly definitionId: string;
  readonly key: string;
  readonly label: string;
  /** A `CustomFieldType`, or the value an adopted table stores. */
  readonly type: string;
  readonly rank?: string;
}

/** One field value row from `readValuesFor` (normalized or inline layout). */
export type BatchFieldValue = NormalizedFieldValue | InlineFieldValue;

/**
 * One field value in the keyed layout, as `readFields` and `setField` return
 * it.
 */
export interface FieldValue {
  readonly id: string;
  readonly subject: RecordRef;
  readonly key: string;
  readonly label: string;
  /** A `CustomFieldType`, after `blocks.custom-fields.values`. */
  readonly type: string;
  /** The value from the column of its type: text, number, boolean or JSON. */
  readonly value: unknown;
  readonly rank?: string;
  readonly createdAt?: string;
  readonly updatedAt?: string;
}

/** The input of `setField` (keyed layout). */
export interface SetFieldInput {
  readonly key: string;
  readonly label: string;
  readonly type: CustomFieldType;
  /** A JSON value of the type: a string, number, boolean, or JSON for `json`. */
  readonly value: unknown;
  readonly rank?: string;
  /** Fail with `FIELD_EXISTS` when the record already has `key`. */
  readonly ifAbsent?: boolean;
}

/** Every method that takes no definition id acts in the block's `tenant`. */
export interface CustomFields {
  /**
   * One entity's definitions in the tenant, in display order. Needs
   * `custom_fields.read`.
   */
  /**
   * One keyset page of the tenant's definitions in display order. `filters`
   * takes `entity`, `type`, `sensitive` and `archived`; `q` matches the key and
   * label. It needs the normalized layout (ADR 1077).
   */
  page(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<FieldDefinitionDetail>>;
  /** Counts per `entity` or `type` for the page's `q` and filters. */
  facets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many definitions match the page's `q` and filters. */
  count(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** One definition, or a `not_found` error. */
  getDefinition(id: string): AsyncResult<FieldDefinitionDetail>;
  /** Adds or updates the definition of `key` on `entity`. */
  saveDefinition(input: {
    entity: string;
    key: string;
    label: string;
    type: CustomFieldType;
    sensitive?: boolean | undefined;
  }): AsyncResult<FieldDefinition>;
  /**
   * Archives a field: `page` leaves it out, and `saveDefinition` and `setValue`
   * refuse it with `CUSTOM_FIELD_ARCHIVED`. Its values stay and stay readable.
   * Needs `custom_fields.manage`.
   */
  archiveDefinition(id: string): AsyncResult<FieldDefinition>;
  /**
   * Scopes a field to one parent record, such as one pipeline or one project,
   * so it applies only to the records of that parent; `null` makes it
   * tenant-wide again. The record type must declare the scope type in
   * `blocks.custom-fields.on.<type>.scopes`, or this fails with
   * `CUSTOM_FIELD_SCOPE_INVALID`. Setting a scoped field on a record of another
   * parent fails with `CUSTOM_FIELD_SCOPE_MISMATCH`. Needs
   * `custom_fields.manage` and the normalized layout.
   */
  scopeDefinition(input: {
    id: string;
    scope: FieldScope | null;
  }): AsyncResult<FieldDefinition>;
  /**
   * The definitions that apply to `subject`: the tenant-wide fields of its type
   * and the fields scoped to a parent it belongs to. Archived fields stay out.
   * Needs `custom_fields.read` and the normalized layout.
   */
  definitionsFor(subject: RecordRef): AsyncResult<FieldDefinitionDetail[]>;
  /** Brings an archived field back. Needs `custom_fields.manage`. */
  restoreDefinition(id: string): AsyncResult<FieldDefinition>;
  /**
   * Deletes a field for good with every value stored under it. Needs the
   * `purge` permission, which falls back to `custom_fields.manage`.
   */
  purgeDefinition(id: string): AsyncResult<boolean>;
  /**
   * Stores a `text`, `email` or `url` field's values as ciphertext from now on
   * and encrypts the ones it has. Needs `custom_fields.manage` and the
   * `field-encryption` block; there is no way back.
   */
  encryptDefinition(id: string): AsyncResult<boolean>;
  /**
   * Moves a definition between the definitions with rank keys `previous` and
   * `next`. Resolves to its new key.
   */
  reorderDefinition(input: {
    id: string;
    neighbors: RankNeighbors;
  }): AsyncResult<string>;
  /**
   * Puts a definition at position `toIndex` (0 is first) among `entity`'s
   * definitions and resolves to its new key. It reads the entity's definitions
   * and calls `reorderDefinition` with the neighbours there.
   */
  moveDefinition(input: {
    id: string;
    entity: string;
    toIndex: number;
  }): AsyncResult<string>;
  /**
   * Installs a field pack in the tenant. A definition is matched by pack and
   * key, so installing a version again changes nothing. Fails with
   * `CUSTOM_FIELD_ENTITY_UNKNOWN` for a subject type that isn't registered and
   * with `CUSTOM_FIELD_PACK_CONFLICT` for a key a definition outside the pack
   * uses. Needs `custom_fields.manage`.
   */
  installPack(pack: FieldPack): AsyncResult<FieldPackInstall>;
  /** Installs each pack of `options.packs`, in order. */
  installPacks(): AsyncResult<FieldPackInstall[]>;
  /** The custom field values set on `subject`. */
  readValues(input: {
    subject: RecordRef;
    scope?: FieldEntityScope | undefined;
  }): AsyncResult<unknown>;
  /**
   * Plain custom field values for up to 200 distinct records of one type, keyed
   * by record id. Missing, unreadable or empty records map to `[]`. Normalized
   * rows include definition metadata in rank then key order and always exclude
   * sensitive and encrypted fields; inline rows keep `{ id, text }`.
   */
  readValuesFor(input: {
    type: string;
    ids: readonly string[];
    scope?: FieldEntityScope | undefined;
  }): AsyncResult<Readonly<Record<string, readonly BatchFieldValue[]>>>;
  /**
   * Sets one custom field value of `subject`. Setting a value again replaces
   * it, so a call never fails on the (subject, field) key.
   */
  setValue(input: {
    subject: RecordRef;
    definitionId: string;
    value: string;
    scope?: FieldEntityScope | undefined;
  }): AsyncResult<FieldDefinition>;
  /**
   * Keyed layout: every field of `subject` as typed rows, in rank order and
   * then by key.
   */
  readFields(subject: RecordRef): AsyncResult<FieldValue[]>;
  /**
   * Keyed layout: every field of up to 200 distinct records of one type, keyed
   * by record id, in rank order and then by key. Missing, unreadable or empty
   * records map to `[]`.
   */
  readFieldsFor(input: {
    type: string;
    ids: readonly string[];
  }): AsyncResult<Readonly<Record<string, readonly FieldValue[]>>>;
  /**
   * Keyed layout: sets the field `key` of `subject`, creating it or updating
   * its label, type and value.
   */
  setField(input: {
    subject: RecordRef;
    input: SetFieldInput;
  }): AsyncResult<FieldValue>;
  /**
   * Changes the value of one field value row, keeping its subject and field.
   * Needs `custom_fields.manage`. Fails with `CUSTOM_FIELD_VALUE_NOT_FOUND`
   * and, for a value the field's format refuses, `CUSTOM_FIELD_VALUE_INVALID`.
   */
  updateValue(input: {
    id: string;
    value: string;
  }): AsyncResult<{ id: string }>;
  /** Removes one field value. Needs `custom_fields.manage`. */
  deleteValue(id: string): AsyncResult<boolean>;
  /**
   * `setField` for each input, in order, reported per field key (ADR 1075): a
   * refused field lands in `failed` and the others still run. Takes at most 500
   * inputs, each key once.
   */
  bulkSet(
    input: { subject: RecordRef; inputs: readonly SetFieldInput[] },
    options?: BulkCallOptions,
  ): AsyncResult<BulkReport>;
}

const MAX_BATCH_SUBJECTS = 200;

function batchFieldValueOf(value: unknown): BatchFieldValue {
  const row = recordOf(value, "field value");
  const id = textOf(row["id"]);
  const text = nullableText(row["text"]);
  const definitionId = optionalText(row["definitionId"]);

  if (definitionId === undefined) {
    return { id, text };
  }

  const rank = optionalText(row["rank"]);

  return {
    id,
    text,
    definitionId,
    key: textOf(row["key"]),
    label: textOf(row["label"]),
    type: textOf(row["type"]),
    ...(rank === undefined ? {} : { rank }),
  };
}

function fieldValueOf(value: unknown): FieldValue {
  const row = recordOf(value, "field value");

  const optional = (key: "rank" | "createdAt" | "updatedAt") => {
    const found = optionalText(row[key]);

    return found === undefined ? {} : { [key]: found };
  };

  return {
    id: textOf(row["id"]),
    subject: { type: textOf(row["subjectType"]), id: textOf(row["subjectId"]) },
    key: textOf(row["key"]),
    label: textOf(row["label"]),
    type: textOf(row["type"]),
    value: row["value"] ?? null,
    ...optional("rank"),
    ...optional("createdAt"),
    ...optional("updatedAt"),
  };
}

function fieldPackInstallOf(value: unknown): FieldPackInstall {
  const row = recordOf(value, "install_field_pack");

  return {
    pack: textOf(row["pack"]),
    version: Number(row["version"]),
    created: Number(row["created"]),
    updated: Number(row["updated"]),
    unchanged: Number(row["unchanged"]),
  };
}

/** The argument only a database with the legal-entities block takes. */
function entityArg(scope: FieldEntityScope | undefined) {
  return scope?.legalEntity === undefined
    ? {}
    : { legal_entity: scope.legalEntity };
}

function definitionOf(row: Record<string, unknown>): FieldDefinitionDetail {
  const rank = optionalText(row["rank"]);
  const pack = optionalText(row["pack"]);
  const packVersion = row["packVersion"];
  const archivedAt = optionalText(row["archivedAt"]);
  const scopeType = optionalText(row["scopeType"]);
  const scopeId = optionalText(row["scopeId"]);

  return {
    id: textOf(row["id"]),
    entity: textOf(row["entity"]),
    key: textOf(row["key"]),
    label: textOf(row["label"]),
    type: textOf(row["type"]),
    required: row["required"] === true,
    sensitive: row["sensitive"] === true,
    encrypted: row["encrypted"] === true,
    ...(rank === undefined ? {} : { rank }),
    ...(pack === undefined ? {} : { pack }),
    ...(typeof packVersion === "number" ? { packVersion } : {}),
    ...(scopeType === undefined || scopeId === undefined
      ? {}
      : { scope: { type: scopeType, id: scopeId } }),
    ...(archivedAt === undefined ? {} : { archivedAt }),
  };
}

export function createCustomFields(options: CustomFieldsOptions): CustomFields {
  const call = blockCall(options.transport, options.schema, options.mappers);

  const idOf = (label: string) => (value: unknown) => ({
    id: textOf(recordOf(value, label)["id"]),
  });

  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const definitions = entityList<FieldDefinitionDetail, TenantOption>({
    entity: "field definition",
    surface: fieldDefinitionListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_field_definitions",
    rowOf: (row) => definitionOf(row),
  });

  // The full ranked list of an entity's live definitions, which a move
  // needs to find a position's neighbours.
  const liveDefinitions = (
    entity: string,
  ): AsyncResult<FieldDefinitionDetail[]> =>
    tenant().andThen((organizationId) =>
      call(
        "list_field_definitions",
        { tenant: organizationId, entity, include_archived: false },
        (value) => recordsOf(value, "list_field_definitions").map(definitionOf),
      ),
    );

  const client: CustomFields = {
    page: definitions.page,
    facets: definitions.facets,
    count: definitions.count,
    getDefinition: (id) =>
      call("get_field_definition", { id }, (value) =>
        isRecord(value) ? definitionOf(value) : undefined,
      ).andThen((definition) =>
        foundOrNotFound("field definition", definition, id),
      ),
    saveDefinition: ({ entity, key, label, type, sensitive }) =>
      tenant().andThen((organizationId) =>
        call(
          "upsert_field_definition",
          {
            tenant: organizationId,
            entity,
            key,
            label,
            type,
            sensitive: sensitive ?? false,
          },
          idOf("upsert_field_definition"),
        ),
      ),
    reorderDefinition: ({ id, neighbors }) => {
      const key = rankBetweenResult(neighbors);

      if (!key.ok) {
        return AsyncResult.err(key.error);
      }

      return call(
        "rank_field_definition",
        { definition: id, rank: key.data },
        () => key.data,
      );
    },
    moveDefinition: ({ id, entity, toIndex }) =>
      liveDefinitions(entity).andThen((definitions) => {
        const neighbors = neighborsForIndex(definitions, id, toIndex);

        return neighbors.ok
          ? hooked.reorderDefinition({ id, neighbors: neighbors.data })
          : AsyncResult.err(neighbors.error);
      }),
    archiveDefinition: (id) =>
      call(
        "archive_field_definition",
        { definition: id },
        idOf("archive_field_definition"),
      ),
    scopeDefinition: ({ id, scope }) =>
      call(
        "scope_field_definition",
        {
          definition: id,
          scope_type: scope?.type ?? null,
          scope_id: scope?.id ?? null,
        },
        idOf("scope_field_definition"),
      ),
    definitionsFor: (subject) =>
      tenant().andThen((organizationId) =>
        call(
          "list_subject_field_definitions",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
          },
          (value) =>
            recordsOf(value, "list_subject_field_definitions").map(
              definitionOf,
            ),
        ),
      ),
    restoreDefinition: (id) =>
      call(
        "restore_field_definition",
        { definition: id },
        idOf("restore_field_definition"),
      ),
    purgeDefinition: (id) =>
      call(
        "purge_field_definition",
        { definition: id },
        (value) => value === true,
      ),
    encryptDefinition: (id) =>
      call(
        "encrypt_field_definition",
        { definition: id },
        (value) => value === true,
      ),
    installPack: (pack) =>
      tenant().andThen((organizationId) =>
        call(
          "install_field_pack",
          { tenant: organizationId, pack },
          fieldPackInstallOf,
        ),
      ),
    installPacks: () => {
      const results: FieldPackInstall[] = [];
      let chain: AsyncResult<unknown> = AsyncResult.ok(undefined);

      for (const pack of options.packs ?? []) {
        chain = chain.andThen(() =>
          client.installPack(pack).map((installed) => {
            results.push(installed);

            return installed;
          }),
        );
      }

      return chain.map(() => results);
    },
    readValues: ({ subject, scope }) =>
      tenant().andThen((organizationId) =>
        call(
          "get_field_values",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            ...entityArg(scope),
          },
          (value) => value,
        ),
      ),
    readValuesFor: ({ type, ids, scope }) =>
      tenant().andThen((organizationId) => {
        const unique = [...new Set(ids)];

        if (unique.length > MAX_BATCH_SUBJECTS) {
          return AsyncResult.err(
            dbError(
              "invalid_input",
              `At most ${String(MAX_BATCH_SUBJECTS)} distinct subject ids per batch, got ${String(unique.length)}`,
              { hint: "CUSTOM_FIELD_INVALID" },
            ),
          );
        }

        if (unique.length === 0) {
          return AsyncResult.ok({});
        }

        return call(
          "get_field_values_for_subjects",
          {
            tenant: organizationId,
            subject_type: type,
            subject_ids: unique,
            ...entityArg(scope),
          },
          (value) => {
            const found = isRecord(value) ? value : {};

            return Object.fromEntries(
              unique.map((id) => [
                id,
                (Array.isArray(found[id]) ? found[id] : []).map(
                  batchFieldValueOf,
                ),
              ]),
            );
          },
        );
      }),
    setValue: ({ subject, definitionId, value, scope }) =>
      tenant().andThen((organizationId) =>
        call(
          "set_field_value",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            definition: definitionId,
            value,
            ...entityArg(scope),
          },
          idOf("set_field_value"),
        ),
      ),
    readFields: (subject) =>
      tenant().andThen((organizationId) =>
        call(
          "get_field_values",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
          },
          (value) => (Array.isArray(value) ? value : []).map(fieldValueOf),
        ),
      ),
    readFieldsFor: ({ type, ids }) =>
      tenant().andThen((organizationId) => {
        const unique = [...new Set(ids)];

        if (unique.length > MAX_BATCH_SUBJECTS) {
          return AsyncResult.err(
            dbError(
              "invalid_input",
              `At most ${String(MAX_BATCH_SUBJECTS)} distinct subject ids per batch, got ${String(unique.length)}`,
              { hint: "CUSTOM_FIELD_INVALID" },
            ),
          );
        }

        if (unique.length === 0) {
          return AsyncResult.ok({});
        }

        return call(
          "get_field_values_for_subjects",
          { tenant: organizationId, subject_type: type, subject_ids: unique },
          (value) => {
            const found = isRecord(value) ? value : {};

            return Object.fromEntries(
              unique.map((id) => [
                id,
                (Array.isArray(found[id]) ? found[id] : []).map(fieldValueOf),
              ]),
            );
          },
        );
      }),
    setField: ({ subject, input }) =>
      tenant().andThen((organizationId) =>
        call(
          "set_field_value",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            key: input.key,
            label: input.label,
            type: input.type,
            value: input.value ?? null,
            rank: input.rank ?? null,
            if_absent: input.ifAbsent ?? false,
          },
          fieldValueOf,
        ),
      ),
    updateValue: ({ id, value }) =>
      call(
        "update_field_value",
        { value_id: id, value },
        idOf("update_field_value"),
      ),
    deleteValue: (id) =>
      call("delete_field_value", { value_id: id }, (value) => value === true),
    bulkSet: ({ subject, inputs }, bulkOptions) =>
      bulkItems(
        inputs.map((input) => ({ id: input.key, input })),
        ({ input }) => hooked.setField({ subject, input }),
        bulkOptions,
      ),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: CustomFields = withBlockHooks(client, options.hooks, {
    block: "custom-fields",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
