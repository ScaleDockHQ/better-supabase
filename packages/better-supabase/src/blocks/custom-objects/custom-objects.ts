import type { BlockHooks } from "../../core/block-hooks.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockOptions } from "../shared.ts";
import type {
  CustomObjectFieldType,
  CustomObjectFilterOp,
} from "./field-types.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { encodePageCursor, pageCursorKeys } from "../../core/cursor.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import { validate } from "../../core/standard.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  stringsOf,
  textOf,
} from "../shared.ts";
import { CUSTOM_OBJECT_FIELD_TYPES } from "./field-types.ts";

/** One choice of a `select` or `multi_select` field. */
export interface CustomObjectOption {
  readonly value: string;
  readonly label?: string;
}

/**
 * The settings a field type takes: `options` for `select` and `multi_select`,
 * `scale` (decimals) for `number`, `currency` (ISO 4217) for `money`.
 */
export interface CustomObjectFieldConfig {
  readonly options?: readonly CustomObjectOption[];
  readonly scale?: number;
  readonly currency?: string;
}

/** A field of a custom object as stored. */
export interface CustomObjectField {
  readonly id: string;
  /** Names the field in the record's `data`; never changes. */
  readonly key: string;
  readonly label: string;
  readonly type: CustomObjectFieldType;
  readonly settings: CustomObjectFieldConfig;
  /** For a `relation`: a record type, or `object:<key>` for a custom object. */
  readonly target: string | undefined;
  readonly required: boolean;
  readonly unique: boolean;
  readonly indexed: boolean;
  readonly position: number;
  readonly archivedAt: Temporal.Instant | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** A field to add. Only `key`, `label` and `type` are required. */
export interface CustomObjectFieldInput {
  readonly key: string;
  readonly label: string;
  readonly type: CustomObjectFieldType;
  readonly settings?: CustomObjectFieldConfig;
  readonly target?: string;
  readonly required?: boolean;
  readonly unique?: boolean;
  readonly indexed?: boolean;
  readonly position?: number;
}

/**
 * A change to a field. A new `type` is refused unless every stored value fits
 * it; `text` to `long_text` and `email` or `url` to text always fit.
 */
export type CustomObjectFieldChanges = Partial<
  Omit<CustomObjectFieldInput, "key" | "target">
> & { readonly target?: string | null };

/** An entity type a tenant defined at runtime. */
export interface CustomObject {
  readonly id: string;
  readonly organizationId: string;
  /** Names the object in URLs, relations (`object:<key>`) and code. */
  readonly key: string;
  readonly singularLabel: string;
  readonly pluralLabel: string;
  readonly icon: string | undefined;
  /** The field whose value is each record's title. */
  readonly titleField: string | undefined;
  /** Raised by every change to the definition or its fields. */
  readonly version: number;
  readonly archivedAt: Temporal.Instant | undefined;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  /** Pass it back as `expectedVersion` to refuse a stale change (ADR 0809). */
  readonly updatedAt: Temporal.Instant;
  /** Every field, archived ones included, by position. */
  readonly fields: readonly CustomObjectField[];
}

/** What `createObject` defines. */
export interface CustomObjectInput {
  readonly organizationId: string;
  readonly key: string;
  readonly singularLabel: string;
  readonly pluralLabel: string;
  readonly icon?: string;
  /** A `text`, `email`, `url`, `number`, `date` or `select` field. */
  readonly titleField?: string;
  readonly fields?: readonly CustomObjectFieldInput[];
  /** Runs a retried create once; needs the `idempotency` option. */
  readonly idempotencyKey?: string;
}

/** A change to an object; `null` clears `icon` or `titleField`. */
export interface CustomObjectChanges {
  readonly singularLabel?: string;
  readonly pluralLabel?: string;
  readonly icon?: string | null;
  readonly titleField?: string | null;
}

/** The data of a record when no schema types it. */
export type CustomObjectData = Readonly<Record<string, unknown>>;

/** Standard Schemas that type the data of some objects, by object key. */
export type CustomObjectSchemas = Readonly<Record<string, StandardSchemaV1>>;

/** The data of a record of object `K`. */
export type CustomObjectDataOf<
  M extends CustomObjectSchemas,
  K extends string,
> = K extends keyof M ? StandardSchemaV1.InferOutput<M[K]> : CustomObjectData;

/** A record of a custom object. */
export interface CustomObjectRecord<D = CustomObjectData> {
  readonly id: string;
  readonly organizationId: string;
  readonly objectId: string;
  readonly objectKey: string;
  /** The title field's value, or the singular label and a short id. */
  readonly title: string;
  readonly data: D;
  readonly createdBy: string | undefined;
  readonly updatedBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  /** Pass it back as `expectedVersion` to refuse a stale change (ADR 0809). */
  readonly updatedAt: Temporal.Instant;
}

/**
 * A condition on a field value. `eq` and `in` work on any field, `empty`
 * matches a field without a value (`value: false` the opposite), and `gt`,
 * `gte`, `lt` and `lte` need an indexed field.
 */
export interface CustomObjectFilter {
  readonly field: string;
  readonly op?: CustomObjectFilterOp;
  readonly value?: unknown;
}

/** One keyset page of records. */
export interface CustomObjectRecordPage<D = CustomObjectData> {
  readonly items: readonly CustomObjectRecord<D>[];
  readonly hasMore: boolean;
  /** Pass it as `after` for the next page; `undefined` on the last one. */
  readonly nextCursor: string | undefined;
}

/** What `listRecords` reads. */
export interface CustomObjectRecordsQuery<K extends string = string> {
  readonly organizationId: string;
  readonly object: K;
  /** At most 20, all of which must match. */
  readonly filters?: readonly CustomObjectFilter[];
  /** `createdAt` (the default, newest first), `title` or an indexed field. */
  readonly sort?: string;
  readonly direction?: "asc" | "desc";
  /** A title search. */
  readonly q?: string;
  /** Default 50, at most 200. */
  readonly limit?: number;
  readonly after?: string;
}

/** The custom objects client. */
export interface CustomObjects<
  M extends CustomObjectSchemas = Record<never, never>,
> {
  createObject(input: CustomObjectInput): AsyncResult<CustomObject>;
  updateObject(input: {
    readonly objectId: string;
    readonly changes: CustomObjectChanges;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObject>;
  /** Hides the object; its records stay and refuse changes until restored. */
  archiveObject(input: {
    readonly objectId: string;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObject>;
  restoreObject(input: {
    readonly objectId: string;
  }): AsyncResult<CustomObject>;
  getObject(input: {
    readonly organizationId: string;
    readonly key: string;
  }): AsyncResult<CustomObject | undefined>;
  listObjects(input: {
    readonly organizationId: string;
    readonly includeArchived?: boolean;
  }): AsyncResult<readonly CustomObject[]>;
  addField(input: {
    readonly objectId: string;
    readonly field: CustomObjectFieldInput;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObject>;
  updateField(input: {
    readonly objectId: string;
    readonly key: string;
    readonly changes: CustomObjectFieldChanges;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObject>;
  /** Hides a field; stored values stay and come back on restore. */
  archiveField(input: {
    readonly objectId: string;
    readonly key: string;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObject>;
  restoreField(input: {
    readonly objectId: string;
    readonly key: string;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObject>;
  createRecord<K extends string>(input: {
    readonly organizationId: string;
    readonly object: K;
    readonly data: CustomObjectDataOf<M, K>;
    /** Runs a retried create once; needs the `idempotency` option. */
    readonly idempotencyKey?: string;
  }): AsyncResult<CustomObjectRecord<CustomObjectDataOf<M, K>>>;
  /** Merges `data` into the record's; a `null` value clears a field. */
  updateRecord(input: {
    readonly recordId: string;
    readonly data: CustomObjectData;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<CustomObjectRecord>;
  /** Soft deletes the record; `false` when there was none. */
  deleteRecord(input: {
    readonly recordId: string;
    readonly expectedVersion?: Temporal.Instant;
  }): AsyncResult<boolean>;
  getRecord(recordId: string): AsyncResult<CustomObjectRecord | undefined>;
  listRecords<K extends string>(
    input: CustomObjectRecordsQuery<K>,
  ): AsyncResult<CustomObjectRecordPage<CustomObjectDataOf<M, K>>>;
}

/** Options of `createCustomObjects`. */
export interface CustomObjectsOptions<
  M extends CustomObjectSchemas = Record<never, never>,
> extends BlockOptions {
  /**
   * Standard Schemas for the data of some objects, by key. Records of those
   * objects are typed by them and checked against them when read.
   */
  readonly schemas?: M;
  /** Claims `idempotencyKey`s: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly hooks?: NoInfer<BlockHooks<CustomObjects<M>>>;
  readonly logger?: Logger;
}

const isFieldType = (value: unknown): value is CustomObjectFieldType =>
  CUSTOM_OBJECT_FIELD_TYPES.some((type) => type === value);

function settingsOf(value: unknown): CustomObjectFieldConfig {
  if (!isRecord(value)) {
    return {};
  }

  const options = Array.isArray(value["options"])
    ? value["options"].filter(isRecord).map((option) => {
        const label = optionalText(option["label"]);

        return {
          value: textOf(option["value"]),
          ...(label === undefined ? {} : { label }),
        };
      })
    : undefined;

  return {
    ...(options === undefined ? {} : { options }),
    ...(typeof value["scale"] === "number" ? { scale: value["scale"] } : {}),
    ...(typeof value["currency"] === "string"
      ? { currency: value["currency"] }
      : {}),
  };
}

function fieldOf(value: unknown, fn: string): CustomObjectField {
  const row = recordOf(value, fn);
  const type = row["type"];

  return {
    id: textOf(row["id"]),
    key: textOf(row["key"]),
    label: textOf(row["label"]),
    type: isFieldType(type) ? type : "text",
    settings: settingsOf(row["settings"]),
    target: optionalText(row["target"]),
    required: row["required"] === true,
    unique: row["unique"] === true,
    indexed: row["indexed"] === true,
    position: Number(row["position"]),
    archivedAt: optionalInstant(row["archivedAt"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function objectOf(value: unknown, fn: string): CustomObject {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    key: textOf(row["key"]),
    singularLabel: textOf(row["singularLabel"]),
    pluralLabel: textOf(row["pluralLabel"]),
    icon: optionalText(row["icon"]),
    titleField: optionalText(row["titleField"]),
    version: Number(row["version"]),
    archivedAt: optionalInstant(row["archivedAt"]),
    createdBy: optionalText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    fields: recordsOf(row["fields"], fn).map((field) => fieldOf(field, fn)),
  };
}

function recordRowOf(value: unknown, fn: string): CustomObjectRecord {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    objectId: textOf(row["objectId"]),
    objectKey: textOf(row["objectKey"]),
    title: textOf(row["title"]),
    data: isRecord(row["data"]) ? row["data"] : {},
    createdBy: optionalText(row["createdBy"]),
    updatedBy: optionalText(row["updatedBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

const optionalObject = (value: unknown, fn: string): CustomObject | undefined =>
  value === null || value === undefined ? undefined : objectOf(value, fn);

const versionArg = (expected: Temporal.Instant | undefined): string | null =>
  instantArg(expected) ?? null;

/**
 * The custom objects client: tenants define entity types at runtime, then
 * store, list and search their records. The database checks every write against
 * the object's fields.
 */
export function createCustomObjects<
  M extends CustomObjectSchemas = Record<never, never>,
>(options: CustomObjectsOptions<M>): CustomObjects<M> {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const schemas: CustomObjectSchemas = options.schemas ?? {};

  // Checks a record's data against the schema of its object, when one is set.
  const typed = <D>(
    record: CustomObjectRecord,
  ): AsyncResult<CustomObjectRecord<D>> => {
    const schema = schemas[record.objectKey];

    if (schema === undefined) {
      // SAFETY: without a schema for the object, D is CustomObjectData.
      return AsyncResult.ok(record as CustomObjectRecord<D>);
    }

    return AsyncResult.from(async () => {
      const checked = await validate(
        schema,
        record.data,
        `${record.objectKey} data`,
      );

      // SAFETY: D is the output type of this object's schema.
      return checked.ok ? ok({ ...record, data: checked.data as D }) : checked;
    });
  };

  const objectCall = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<CustomObject> =>
    call(fn, args, (value) => objectOf(value, fn));

  const client: CustomObjects<M> = {
    createObject: (input) => {
      const sent = {
        tenant: input.organizationId,
        key: input.key,
        singular_label: input.singularLabel,
        plural_label: input.pluralLabel,
        icon: input.icon ?? null,
        title_field: input.titleField ?? null,
        fields: input.fields ?? [],
      };

      return idempotentCall({
        claims: options.idempotency,
        key: input.idempotencyKey,
        scope: input.organizationId,
        name: "create_custom_object",
        args: sent,
        run: () => call("create_custom_object", sent, (value) => value),
        decode: (value) => objectOf(value, "create_custom_object"),
      });
    },
    updateObject: ({ objectId, changes, expectedVersion }) =>
      objectCall("update_custom_object", {
        object: objectId,
        changes,
        expected_version: versionArg(expectedVersion),
      }),
    archiveObject: ({ objectId, expectedVersion }) =>
      objectCall("archive_custom_object", {
        object: objectId,
        expected_version: versionArg(expectedVersion),
      }),
    restoreObject: ({ objectId }) =>
      objectCall("restore_custom_object", { object: objectId }),
    getObject: ({ organizationId, key }) =>
      call("get_custom_object", { tenant: organizationId, key }, (value) =>
        optionalObject(value, "get_custom_object"),
      ),
    listObjects: ({ organizationId, includeArchived }) =>
      call(
        "list_custom_objects",
        { tenant: organizationId, include_archived: includeArchived === true },
        (value) =>
          recordsOf(value, "list_custom_objects").map((row) =>
            objectOf(row, "list_custom_objects"),
          ),
      ),
    addField: ({ objectId, field, expectedVersion }) =>
      objectCall("create_custom_object_field", {
        object: objectId,
        field,
        expected_version: versionArg(expectedVersion),
      }),
    updateField: ({ objectId, key, changes, expectedVersion }) =>
      objectCall("update_custom_object_field", {
        object: objectId,
        key,
        changes,
        expected_version: versionArg(expectedVersion),
      }),
    archiveField: ({ objectId, key, expectedVersion }) =>
      objectCall("archive_custom_object_field", {
        object: objectId,
        key,
        expected_version: versionArg(expectedVersion),
      }),
    restoreField: ({ objectId, key, expectedVersion }) =>
      objectCall("restore_custom_object_field", {
        object: objectId,
        key,
        expected_version: versionArg(expectedVersion),
      }),
    createRecord: <K extends string>(input: {
      readonly organizationId: string;
      readonly object: K;
      readonly data: CustomObjectDataOf<M, K>;
      readonly idempotencyKey?: string;
    }) => {
      const sent = {
        tenant: input.organizationId,
        object: input.object,
        data: input.data,
      };

      return idempotentCall({
        claims: options.idempotency,
        key: input.idempotencyKey,
        scope: input.organizationId,
        name: "create_custom_object_record",
        args: sent,
        run: () => call("create_custom_object_record", sent, (value) => value),
        decode: (value) => recordRowOf(value, "create_custom_object_record"),
      }).andThen((record) => typed<CustomObjectDataOf<M, K>>(record));
    },
    updateRecord: ({ recordId, data, expectedVersion }) =>
      call(
        "update_custom_object_record",
        {
          record: recordId,
          data,
          expected_version: versionArg(expectedVersion),
        },
        (value) => recordRowOf(value, "update_custom_object_record"),
      ).andThen((record) => typed<CustomObjectData>(record)),
    deleteRecord: ({ recordId, expectedVersion }) =>
      call(
        "delete_custom_object_record",
        { record: recordId, expected_version: versionArg(expectedVersion) },
        (value) => value === true,
      ),
    getRecord: (recordId) =>
      call("get_custom_object_record", { record: recordId }, (value) =>
        value === null || value === undefined
          ? undefined
          : recordRowOf(value, "get_custom_object_record"),
      ).andThen((record) =>
        record === undefined
          ? AsyncResult.ok(undefined)
          : typed<CustomObjectData>(record),
      ),
    listRecords: <K extends string>(query: CustomObjectRecordsQuery<K>) => {
      const after = pageCursorKeys(query.after);

      if (!after.ok) {
        return AsyncResult.err(after.error);
      }

      return call(
        "list_custom_object_records",
        {
          tenant: query.organizationId,
          object: query.object,
          filters: query.filters ?? [],
          sort: query.sort ?? null,
          direction: query.direction ?? null,
          after: after.data ?? null,
          page_size: query.limit ?? null,
          q: query.q ?? null,
        },
        (value) => {
          const page = recordOf(value, "list_custom_object_records");
          const cursor = page["nextCursor"];

          return {
            items: recordsOf(page["items"], "list_custom_object_records").map(
              (row) => recordRowOf(row, "list_custom_object_records"),
            ),
            hasMore: page["hasMore"] === true,
            nextCursor: Array.isArray(cursor)
              ? encodePageCursor(stringsOf(cursor))
              : undefined,
          };
        },
      ).andThen((page) =>
        AsyncResult.from(async () => {
          const items: CustomObjectRecord<CustomObjectDataOf<M, K>>[] = [];

          for (const record of page.items) {
            const checked = await typed<CustomObjectDataOf<M, K>>(record);

            if (!checked.ok) {
              return checked;
            }

            items.push(checked.data);
          }

          return ok({ ...page, items });
        }),
      );
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "custom-objects",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
