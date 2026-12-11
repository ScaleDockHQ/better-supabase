import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";
import type { JsonPatchOperation, JsonValue } from "./json-patch.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { subjectRefOf } from "../../core/block-subjects.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { jcs } from "../../core/jcs.ts";
import { sha256Hex } from "../../core/sha256.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { createPatch } from "./json-patch.ts";
import { versionListSurface } from "./lists.ts";

export interface VersionsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the version's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on `list` and `get`, and validates them on `snapshot`. `getShared` leaves
   * them out.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Versions<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

export type VersionSource = "manual" | "auto" | "restore";

const SOURCES: readonly VersionSource[] = ["manual", "auto", "restore"];

/** One version of a subject. `content` is there when it was read with `get`. */
export interface Version<F extends object = Record<never, never>> {
  readonly id: string;
  readonly number: number;
  readonly subject: RecordRef;
  /** A named version is kept out of retention. */
  readonly label?: string;
  readonly source: VersionSource;
  /** Written by a state change (`freeze`); it can't be relabeled or deleted. */
  readonly frozen: boolean;
  readonly contentHash: string;
  /** A Storage path, for content kept outside the table. */
  readonly storagePath?: string;
  /**
   * The SHA-256 of the file's bytes (lowercase hex) when the snapshot was
   * written with one; the content hash then covers it.
   */
  readonly fileSha256?: string;
  /**
   * How `contentHash` was computed: 1 over the content's jsonb text and
   * `storagePath`, 2 over the content's jsonb text and `fileSha256`, 3 (every
   * new version) over the RFC 8785 canonical JSON of the content and
   * `fileSha256`, else `storagePath`. Recompute a 3 with `versionContentHash`.
   */
  readonly hashVersion: 1 | 2 | 3;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly content?: JsonValue;
  /** The extra columns, keyed by database name; empty from `getShared`. */
  readonly fields: ExtraFields<F>;
}

export interface SnapshotInput<F extends object = Record<never, never>> {
  /**
   * The content to keep. Leave it out to copy the subject's `columns`
   * (`blocks.versions.on.<type>.columns`).
   */
  readonly content?: JsonValue;
  readonly label?: string;
  readonly storagePath?: string;
  /**
   * The SHA-256 of the file at `storagePath`, from the attachment's scan step.
   * Only the service role may set it; the version then hashes the file's bytes
   * instead of its path.
   */
  readonly fileSha256?: string;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export interface SnapshotResult {
  readonly id: string;
  readonly number: number;
  readonly contentHash: string;
  /**
   * `true` when the content matched the latest version, which is returned
   * instead.
   */
  readonly unchanged: boolean;
}

export interface RestoreResult extends SnapshotResult {
  /** The number of the version that was restored. */
  readonly restoredFrom: number;
  readonly content: JsonValue;
}

export interface VersionListOptions {
  readonly pageSize?: number;
  /** Versions numbered below this one, for the next page. */
  readonly before?: number;
}

/**
 * `F` is the extra fields `options.fields` describes. `snapshot` and `list` act
 * in the block's `tenant`.
 */
export interface Versions<F extends object = Record<never, never>> {
  /** Records a version of `subject`. */
  snapshot(input: {
    subject: RecordRef;
    input?: SnapshotInput<F> | undefined;
  }): AsyncResult<SnapshotResult>;
  /**
   * A subject's versions, newest first, without content.
   *
   * A capped convenience; `versionPage` pages by keyset (ADR 1077).
   */
  list(
    input: { subject: RecordRef } & VersionListOptions,
  ): AsyncResult<readonly Version<F>[]>;
  /**
   * One keyset page of versions without content, newest first. `filters` takes
   * `subjectType`, `subjectId` and `source` as lists; `q` searches the label
   * and the subject id. The organization comes from `organizationId` or
   * `options.tenant`.
   */
  versionPage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<Version<F>>>;
  /**
   * The values of each facet (`source`, `subjectType`) under the page's
   * filters.
   */
  versionFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many versions match the page's filters. */
  versionCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  get(id: string): AsyncResult<Version<F>>;
  /**
   * Many versions with their content in one read, in the order requested. A
   * version that is missing or that the caller cannot read has no entry.
   */
  getMany(ids: readonly string[]): AsyncResult<readonly Version<F>[]>;
  /**
   * The version a share link is pinned to, with its content, read with the
   * token alone (anon). `null` for an unknown, revoked or expired token, or a
   * link without a version. Needs the share-links module.
   */
  getShared(token: string): AsyncResult<Version | null>;
  /** Writes the version back to its subject and records that as a new version. */
  restore(id: string): AsyncResult<RestoreResult>;
  /**
   * Writes only `fields` of the version back; the subject's other columns keep
   * their current values. Needs a subject type with `columns`.
   */
  restoreFields(input: {
    id: string;
    fields: readonly string[];
  }): AsyncResult<RestoreResult>;
  /** Names a version, which keeps it; `null` removes the name. */
  label(input: { id: string; label: string | null }): AsyncResult<boolean>;
  delete(id: string): AsyncResult<boolean>;
  /** The RFC 6902 patch from version `fromId` to version `toId`. */
  diff(input: {
    fromId: string;
    toId: string;
  }): AsyncResult<JsonPatchOperation[]>;
  /**
   * Snapshots the subject as it is, labeled `before restore`, then restores the
   * version. Nothing is restored when the snapshot fails.
   */
  restoreSafely(id: string): AsyncResult<RestoreResult>;
}

function versionOf(value: unknown, fn: string): Version {
  const row = recordOf(value, fn);
  const label = optionalText(row["label"]);
  const storagePath = optionalText(row["storagePath"]);
  const fileSha256 = optionalText(row["fileSha256"]);
  const createdBy = optionalText(row["createdBy"]);

  return {
    id: textOf(row["id"]),
    number: Number(row["number"]),
    subject: subjectRefOf(row["subjectType"], row["subjectId"]),
    source: enumOrThrow(row["source"], SOURCES, "version source"),
    frozen: row["frozen"] === true,
    contentHash: textOf(row["contentHash"]),
    hashVersion: hashVersionOf(row["hashVersion"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(label === undefined ? {} : { label }),
    ...(storagePath === undefined ? {} : { storagePath }),
    ...(fileSha256 === undefined ? {} : { fileSha256 }),
    ...(createdBy === undefined ? {} : { createdBy }),
    ...("content" in row ? { content: jsonOf(row["content"]) } : {}),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function hashVersionOf(value: unknown): 1 | 2 | 3 {
  const version = Number(value);

  return version === 3 ? 3 : version === 2 ? 2 : 1;
}

/**
 * The `contentHash` of a `hashVersion` 3 version, computed as the database
 * does: the hex SHA-256 of the RFC 8785 canonical JSON of `content` (empty
 * without content) followed by `fileSha256`, else `storagePath`. Compare it
 * with a version's `contentHash` to prove the content was not changed. An
 * erased version keeps its hash but no longer has the content to recompute it.
 */
export function versionContentHash(input: {
  readonly content?: JsonValue | null;
  readonly fileSha256?: string;
  readonly storagePath?: string;
}): Promise<string> {
  const content =
    input.content === undefined || input.content === null
      ? ""
      : jcs(input.content);

  return sha256Hex(content + (input.fileSha256 ?? input.storagePath ?? ""));
}

// SAFETY: jsonb arrives parsed, so it is a JSON value.
const jsonOf = (value: unknown): JsonValue => (value ?? null) as JsonValue;

function snapshotOf(value: unknown, fn: string): SnapshotResult {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    number: Number(row["number"]),
    contentHash: textOf(row["contentHash"]),
    unchanged: row["unchanged"] === true,
  };
}

/** The `versions` SQL module as typed calls. */

function restoreOf(value: unknown): RestoreResult {
  const row = recordOf(value, "restore_version");

  return {
    ...snapshotOf(row, "restore_version"),
    restoredFrom: Number(row["restoredFrom"]),
    content: jsonOf(row["content"]),
  };
}

export function createVersions<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: VersionsOptions<S>): Versions<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "version fields");
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const get = (id: string): AsyncResult<Version<F>> =>
    call("get_version", { version_id: id }, (value) =>
      versionOf(value, "get_version"),
    ).andThen(fields.row);

  // SAFETY: `versionOf` reads the extra columns as a record; `fields.rows` types them next.
  const versionList = entityList<Version<F>, TenantOption>({
    entity: "version",
    surface: versionListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_versions",
    rowOf: (row, fn) => versionOf(row, fn) as Version<F>,
  });

  const client: Versions<F> = {
    getShared: (token) =>
      call("get_shared_version", { token }, (value) =>
        value === null || value === undefined
          ? null
          : versionOf(value, "get_shared_version"),
      ),
    snapshot: ({ subject, input = {} }) =>
      tenant().andThen((organizationId) =>
        fields
          .args(input.fields)
          .andThen((checked) =>
            call(
              "snapshot_version",
              {
                tenant: organizationId,
                subject_type: subject.type,
                subject_id: subject.id,
                content: input.content ?? null,
                label: input.label ?? null,
                storage_path: input.storagePath ?? null,
                file_sha256: input.fileSha256 ?? null,
                fields: checked,
              },
              (value) => snapshotOf(value, "snapshot_version"),
            ),
          ),
      ),
    list: ({ subject, ...page }) =>
      tenant().andThen((organizationId) =>
        call(
          "list_versions",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            page_size: page.pageSize ?? null,
            before: page.before ?? null,
          },
          (value) =>
            recordsOf(value, "list_versions").map((row) =>
              versionOf(row, "list_versions"),
            ),
        ).andThen(fields.rows),
      ),
    versionPage: (page = {}) =>
      versionList
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    versionFacets: versionList.facets,
    versionCount: versionList.count,
    get,
    getMany: (ids) =>
      call("get_versions", { version_ids: ids }, (value) =>
        recordsOf(value, "get_versions").map((row) =>
          versionOf(row, "get_versions"),
        ),
      ).andThen(fields.rows),
    restore: (id) => call("restore_version", { version_id: id }, restoreOf),
    restoreFields: ({ id, fields }) =>
      call(
        "restore_version",
        { version_id: id, fields: [...fields] },
        restoreOf,
      ),
    label: ({ id, label }) =>
      call(
        "label_version",
        { version_id: id, label },
        (value) => value === true,
      ),
    delete: (id) =>
      call("delete_version", { version_id: id }, (value) => value === true),
    diff: ({ fromId, toId }) =>
      get(fromId).andThen((from) =>
        get(toId).map((to) =>
          createPatch(from.content ?? null, to.content ?? null),
        ),
      ),
    restoreSafely: (id) =>
      hooked
        .get(id)
        .andThen((version) =>
          hooked
            .snapshot({
              subject: version.subject,
              input: { label: "before restore" },
            })
            .andThen(() => hooked.restore(id)),
        ),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Versions<F> = withBlockHooks(client, options.hooks, {
    block: "versions",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
