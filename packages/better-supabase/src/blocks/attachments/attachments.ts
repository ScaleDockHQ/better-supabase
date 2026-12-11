import type { Author } from "../../core/block-authors.ts";
import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { ImageTransform, TransformOptions } from "../../storage/bucket.ts";
import type {
  FileStore,
  SupabaseFileBucket,
  SupabaseFileStorage,
} from "../../storage/file-store.ts";
import type { TtlPreset } from "../../storage/ttl.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { UploadClaimStorage } from "../upload-claim.ts";
import type { DocumentField, DocumentType } from "./document-types.ts";
import type { UploadTicket } from "./files.ts";

import { authorOf } from "../../core/block-authors.ts";
import {
  allWithFields,
  blockFields,
  extraOf,
  extraFieldsArg,
  withFields,
} from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { optionalRecordRefOf } from "../../core/block-subjects.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok, toDbError } from "../../core/result.ts";
import { storageReply } from "../../storage/file-store.ts";
import { ttlSeconds } from "../../storage/ttl.ts";
import { transformFor } from "../../storage/variants.ts";
import { normalizeFileName } from "../../text/file-name.ts";
import {
  blockCall,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  toInstant,
  applyTemporal,
} from "../shared.ts";
import { claimsUploads, claimUpload } from "../upload-claim.ts";
import { documentTypeOf } from "./document-types.ts";
import {
  blockFiles,
  confirmInStore,
  hinted,
  notUploaded,
  sendToSignedUrl,
  signUpload,
  supabaseOf,
  unsupported,
  uploadTicket,
} from "./files.ts";
import { attachmentListSurface } from "./lists.ts";
import { inlineSafe } from "./sniff.ts";

interface StorageReply<T> {
  readonly data: T | null;
  readonly error: unknown;
}

/** The `supabase.storage.from(bucket)` methods attachments use. */
export interface AttachmentBucket extends SupabaseFileBucket {
  createSignedUploadUrl(
    path: string,
  ): PromiseLike<
    StorageReply<{ readonly signedUrl: string; readonly token: string }>
  >;
  createSignedUrl(
    path: string,
    expiresIn: number,
    options?: { download?: string | boolean; transform?: TransformOptions },
  ): PromiseLike<StorageReply<{ readonly signedUrl: string }>>;
  download(path: string): PromiseLike<StorageReply<Blob>>;
  /** Used by `publicUrl`, for files in `options.publicBuckets`. */
  getPublicUrl?(
    path: string,
    options?: { download?: string | boolean; transform?: TransformOptions },
  ): { readonly data: { readonly publicUrl: string } };
  remove(paths: string[]): PromiseLike<StorageReply<unknown>>;
  /** Used by `uploadFile` to send the bytes to the signed URL. */
  uploadToSignedUrl?(
    path: string,
    token: string,
    body: Blob | ArrayBuffer | Uint8Array,
    options?: { readonly contentType?: string; readonly upsert?: boolean },
  ): PromiseLike<StorageReply<unknown>>;
  /** Used by `put`, which uploads from the server. */
  upload?(
    path: string,
    body: Blob | ArrayBuffer | Uint8Array,
    options?: { readonly contentType?: string; readonly upsert?: boolean },
  ): PromiseLike<StorageReply<unknown>>;
}

/** `supabase.storage`, typed structurally. */
export interface AttachmentStorage
  extends UploadClaimStorage, SupabaseFileStorage {
  from(bucket: string): AttachmentBucket;
}

export interface AttachmentsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  /**
   * The subject types configured with `tenant: false`. Their files have no
   * organization, so `upload`, `put` and `list` on such a subject send no
   * tenant and need none.
   */
  readonly tenantless?: readonly string[];
  /**
   * A Standard Schema for the attachment columns the app adds (columns the
   * app's schema files add to the table), keyed by column name. It types and
   * parses them on every read, and validates them on `upload` and `put`, which
   * return a `validation` error for a bad value.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Attachments<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /** The caller's transport (`rpcTransport(supabase)`). */
  readonly transport: BlockTransport;
  /**
   * The caller's `supabase.storage`, so the bucket policies apply. The file
   * store unless `files` names another; image transforms, `publicUrl` and the
   * upload claim need it.
   */
  readonly storage?: AttachmentStorage;
  /**
   * Where the bytes go: `vercelBlobStore(blob)` or another `FileStore`. Default
   * `supabaseFileStore(storage)`. The records, the upload rules and the scan
   * gate stay in Postgres.
   */
  readonly files?: FileStore;
  /**
   * A service-role transport, for `confirm` on a store Postgres can't see (any
   * `files` but Supabase): it reads the file's size and type with `files.head`
   * and only the service role may pass them. Default `transport`, which works
   * when it is a service-role transport.
   */
  readonly service?: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /**
   * `blocks.attachments.options.requireScan`, which `defineBlocks` passes from
   * `blocks.generated.ts`. Default `true`, or `false` with `offline`.
   */
  readonly requireScan?: boolean;
  /**
   * `blocks.attachments.options.offline`, which `defineBlocks` passes from
   * `blocks.generated.ts`. With it, `remove` deletes the record first, which
   * queues its files, and then the files. Default `false`.
   */
  readonly offline?: boolean;
  /**
   * `blocks.attachments.options.publicBuckets`, which `defineBlocks` passes
   * from `blocks.generated.ts`: the buckets `publicUrl` serves. Default none.
   */
  readonly publicBuckets?: readonly string[];
  /** Lifetime of a signed download URL in seconds. Default 300. */
  readonly downloadTtl?: number;
}

export type AttachmentStatus = "pending" | "clean" | "infected" | "failed";

export interface Attachment {
  readonly id: string;
  /** `undefined` for a file of a subject without a tenant (`tenant: false`). */
  readonly organizationId: string | undefined;
  /** `undefined` for a file uploaded without a subject. */
  readonly subject: RecordRef | undefined;
  readonly bucket: string;
  /**
   * The current version's object path in the bucket:
   * `{organizationId}/attachments/{id}` unless `options.path` says otherwise,
   * with `-v<version>` from version 2 on.
   */
  readonly path: string;
  readonly name: string;
  readonly mimeType: string;
  readonly size: number;
  /** Starts at 1; `replace` adds one, `restore` goes back to an earlier one. */
  readonly version: number;
  /** The image's width in pixels, as the uploader measured it. */
  readonly width: number | undefined;
  /** The image's height in pixels, as the uploader measured it. */
  readonly height: number | undefined;
  /** The document's page count, as the uploader counted it. */
  readonly pages: number | undefined;
  readonly status: AttachmentStatus;
  /** What the scanner reported, such as the signature it matched. */
  readonly scanDetail: string | undefined;
  /** What `upload` stored with the file; `{}` without any. */
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly uploadedBy: string | undefined;
  /**
   * The uploader's name and avatar from `profiles`, on `list()`; `undefined`
   * without the `profiles` module or once the account is deleted.
   */
  readonly author: Author | undefined;
  readonly createdAt: Temporal.Instant;
  /** Set by `confirm()` once the object exists. */
  readonly uploadedAt: Temporal.Instant | undefined;
  readonly scannedAt: Temporal.Instant | undefined;
  /**
   * The SHA-256 of the file's bytes (lowercase hex), recorded by the scan step
   * from the stored object. A client never supplies it.
   */
  readonly sha256: string | undefined;
  /** When the scan step computed `sha256`. */
  readonly hashVerifiedAt: Temporal.Instant | undefined;
  /**
   * The type the scan step read from the file's first bytes (WHATWG MIME
   * Sniffing), when they match a known pattern. A file whose bytes disagree
   * with `mimeType` fails the scan.
   */
  readonly detectedMimeType: string | undefined;
  /** The id of the file's document type, from `documentTypes`. */
  readonly documentTypeId: string | undefined;
  /** Where the record came from: an import source or one of `options.sources`. */
  readonly source: string | undefined;
  /** The id of the file in its source, unique per organization and source. */
  readonly externalId: string | undefined;
  /**
   * `stored` once the file is uploaded, `pending_upload` for a record an import
   * registered before the file existed, `missing` when the source has none.
   * `undefined` on a table without document types.
   */
  readonly storageStatus: AttachmentStorageStatus | undefined;
  /** The file's path in the source system. */
  readonly sourcePath: string | undefined;
}

/** Where a file's bytes are. */
export type AttachmentStorageStatus = "stored" | "pending_upload" | "missing";

/**
 * What `uploadFile` reports. supabase-js gives no byte progress, so it is
 * called twice: `loaded: 0` before the bytes go out and `loaded: total` once
 * Storage has them.
 */
export interface UploadProgress {
  readonly loaded: number;
  readonly total: number;
}

export interface NewAttachment {
  readonly name: string;
  readonly mimeType: string;
  /** Bytes; `confirm()` replaces it with the stored size. */
  readonly size: number;
  /**
   * App data about the file, such as a caption or its source, kept with the
   * record.
   */
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** The image's width in pixels, for previews and layout before loading. */
  readonly width?: number;
  /** The image's height in pixels. */
  readonly height?: number;
  /** The document's page count. */
  readonly pages?: number;
  /**
   * The key of one of the organization's document types; `metadata` is checked
   * against its fields.
   */
  readonly documentType?: string;
  /**
   * Where the record came from; with `externalId` it is unique per
   * organization.
   */
  readonly source?: string;
  readonly externalId?: string;
  /** The file's path in the source system. */
  readonly sourcePath?: string;
}

/** A new version of a file for `replace`: what changes with the bytes. */
export type AttachmentReplacement = Omit<NewAttachment, "metadata">;

/** An earlier version of a file, kept when it was replaced. */
export interface AttachmentVersion {
  readonly attachmentId: string;
  readonly version: number;
  readonly bucket: string;
  readonly path: string;
  readonly name: string;
  readonly mimeType: string;
  readonly size: number;
  readonly width: number | undefined;
  readonly height: number | undefined;
  readonly pages: number | undefined;
  readonly status: AttachmentStatus;
  readonly scanDetail: string | undefined;
  readonly uploadedBy: string | undefined;
  readonly uploadedAt: Temporal.Instant | undefined;
  readonly scannedAt: Temporal.Instant | undefined;
  readonly sha256: string | undefined;
  readonly hashVerifiedAt: Temporal.Instant | undefined;
  /** When the version stopped being the current one. */
  readonly archivedAt: Temporal.Instant;
}

/** What `images().signedUrl` takes: `useImage` passes its options here. */
export interface AttachmentImageUrlOptions<V extends string = never> {
  /** Seconds or a preset. Defaults to the client's `downloadTtl`. */
  readonly ttl?: number | TtlPreset;
  readonly transform?: ImageTransform<V>;
}

/**
 * Image previews of attachments, shaped for `useImage(source, attachment,
 * transform)` from `better-supabase/react`: a signed, resized URL per pixel
 * density, behind the same scan gate as `download`.
 */
export interface AttachmentImages<V extends string = never> {
  readonly bucket: {
    readonly id: string;
    readonly public: false;
    readonly variants: Readonly<Record<V, TransformOptions>>;
  };
  /**
   * The public URL of an image in one of `options.publicBuckets`, resized by
   * `transform`. Any other file, or a target given by id, is an
   * `invalid_request` error with hint `ATTACHMENT_PRIVATE`.
   */
  publicUrl(
    target: Attachment | string,
    options?: { readonly transform?: ImageTransform<V> },
  ): Result<string>;
  /**
   * A signed URL of the image resized by `transform`. `ATTACHMENT_NOT_SCANNED`
   * until the scan passes, `ATTACHMENT_NOT_IMAGE` for a file that is not
   * `image/*`. A target given by id is read first.
   */
  signedUrl(
    target: Attachment | string,
    options?: AttachmentImageUrlOptions<V>,
  ): AsyncResult<string>;
}

export interface AttachmentUpload<
  F extends object = Record<never, never>,
> extends UploadTicket {
  readonly attachment: Attachment & F;
  /**
   * PUT the file here, or pass `token` to `uploadToSignedUrl(path, token,
   * file)`. On a store other than Supabase, send it with `method` and
   * `headers`.
   */
  readonly signedUrl: string;
}

export interface AttachmentDownload<F extends object = Record<never, never>> {
  readonly attachment: Attachment & F;
  readonly signedUrl: string;
}

/**
 * `F` is the extra attachment fields `options.fields` describes. The methods
 * that create or list files act in the block's `tenant`, except on a subject
 * type in `options.tenantless`.
 */
export interface Attachments<F extends object = Record<never, never>> {
  /**
   * Creates the pending record on `subject` (`null` for a file without one) and
   * a signed upload URL for its path. When Storage refuses the URL, the record
   * is deleted again.
   */
  upload(input: {
    subject: RecordRef | null;
    attachment: NewAttachment & Partial<F>;
  }): AsyncResult<AttachmentUpload<F>>;
  /**
   * Marks the upload done after the file is stored; emits
   * `attachment.uploaded`.
   */
  confirm(id: string): AsyncResult<Attachment & F>;
  get(id: string): AsyncResult<Attachment & F>;
  /**
   * The files of `subject`, or every file of the tenant without one.
   *
   * A capped convenience; `attachmentPage` pages by keyset (ADR 1077).
   */
  list(subject?: RecordRef | null): AsyncResult<readonly (Attachment & F)[]>;
  /**
   * How many files each record of one type has, keyed by record id. A record
   * with no files is 0.
   */
  counts(input: {
    type: string;
    ids: readonly string[];
  }): AsyncResult<Readonly<Record<string, number>>>;
  /**
   * One keyset page of the tenant's files, newest first. `filters` takes
   * `subjectType`, `subjectId`, `status` and `documentTypeId` as lists; `q`
   * searches the file name. Row security decides what the caller sees. The
   * organization is `options.tenant`.
   */
  attachmentPage(options?: PageOptions): AsyncResult<ListPage<Attachment & F>>;
  /**
   * The values of each facet (`status`, `subjectType`) under the page's
   * filters.
   */
  attachmentFacets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many files match the page's filters. */
  attachmentCount(options?: CountOptions): AsyncResult<Count>;
  /**
   * A signed URL for a file the scanner passed. `invalid_request` with hint
   * `ATTACHMENT_NOT_SCANNED` until then, and for an infected file. The URL
   * saves the file under its name (`Content-Disposition: attachment`) unless
   * `inline` is set, which only images other than SVG, PDF, audio and video
   * allow (hint `ATTACHMENT_INLINE_REFUSED` otherwise), so an uploaded page
   * never runs on the storage origin.
   */
  download(input: {
    id: string;
    options?:
      | {
          /** The name to save the file under; default the attachment's name. */
          readonly as?: string;
          /** Shows the file in the browser instead of saving it. */
          readonly inline?: boolean;
          /** An earlier version from `versions(id)`; default the current one. */
          readonly version?: number;
        }
      | undefined;
  }): AsyncResult<AttachmentDownload<F>>;
  /**
   * The public URL of a file in one of `options.publicBuckets`, which Storage
   * serves without a signed URL. A file in a private bucket is an
   * `invalid_request` error with hint `ATTACHMENT_PRIVATE`.
   */
  publicUrl(input: {
    attachment: Attachment;
    options?: { readonly as?: string | boolean } | undefined;
  }): Result<string>;
  /**
   * Deletes every version's file, then the record (the uploader, or
   * `attachments.manage`). With `offline`, the record goes first and queues the
   * files; a file the delete misses stays queued for `sweepQueued`.
   */
  remove(id: string): AsyncResult<boolean>;
  /**
   * Starts a new version of the file (its uploader with `attachments.upload`,
   * or `attachments.manage`): the current one becomes an earlier version, and
   * the new one waits for its upload to the signed URL, `confirm` and the scan.
   * Emits `attachment.replaced`.
   */
  replace(input: {
    id: string;
    file: AttachmentReplacement;
  }): AsyncResult<AttachmentUpload<F>>;
  /** The file's earlier versions, newest first. */
  versions(id: string): AsyncResult<readonly AttachmentVersion[]>;
  /**
   * Makes an earlier version current again; the current one becomes an earlier
   * version. Emits `attachment.restored`.
   */
  restore(input: { id: string; version: number }): AsyncResult<Attachment & F>;
  /**
   * Image previews for `useImage`, with the app's named variants (`{ thumb: {
   * width: 160, height: 160, resize: "cover" } }`).
   */
  images<V extends string = never>(
    variants?: Readonly<Record<V, TransformOptions>>,
  ): AttachmentImages<V>;
  /**
   * Creates the record on `subject` (`null` for none), uploads `file` from the
   * server and confirms it, for files the server makes or fetches (an export, a
   * generated PDF, an import). Returns the confirmed attachment, which still
   * waits for the scan when the module requires one. When Storage refuses the
   * upload, the record is deleted again, so no pending record is left behind.
   */
  put(input: {
    subject: RecordRef | null;
    attachment: NewAttachment & Partial<F>;
    file: Blob | ArrayBuffer | Uint8Array;
  }): AsyncResult<Attachment & F>;
  /**
   * Creates the record on `subject`, sends `file` to its signed upload URL and
   * confirms it, for a browser or app that holds a `File`. The name, type and
   * size come from `file` unless `attachment` sets them. When Storage refuses
   * the file, the record is deleted again. `onProgress` reports the start and
   * the end only, because supabase-js has no byte progress.
   */
  uploadFile(input: {
    subject: RecordRef | null;
    file: Blob & { readonly name?: string };
    attachment?: (Partial<NewAttachment> & Partial<F>) | undefined;
    onProgress?: ((progress: UploadProgress) => void) | undefined;
  }): AsyncResult<Attachment & F>;
  /**
   * The file's bytes, for server-side processing, behind the same scan gate as
   * `download`: `ATTACHMENT_NOT_SCANNED` until the scan passes.
   */
  read(
    id: string,
  ): AsyncResult<{ readonly attachment: Attachment & F; readonly file: Blob }>;
  /**
   * Takes over the upload of a record an import registered before its file
   * existed (`pending_upload` or `missing`): the caller becomes the uploader,
   * uploads to the record's path and calls `confirm`. Hint
   * `ATTACHMENT_NOT_CLAIMABLE` for a file that is already stored.
   */
  claim(id: string): AsyncResult<Attachment & F>;
  /**
   * Marks a registered record whose file the source doesn't have (`missing`).
   * Hint `ATTACHMENT_NOT_CLAIMABLE` for a stored file.
   */
  markMissing(id: string): AsyncResult<Attachment & F>;
  /** The organization's document types, with the metadata fields each declares. */
  readonly documentTypes: {
    /** Creates or changes the type with `key`; the fields are validated. */
    define(type: {
      readonly key: string;
      readonly name: string;
      readonly fields?: Readonly<Record<string, DocumentField>>;
    }): AsyncResult<DocumentType>;
    list(): AsyncResult<readonly DocumentType[]>;
    /** Hint `ATTACHMENT_DOCUMENT_TYPE_IN_USE` while a file uses the type. */
    remove(key: string): AsyncResult<boolean>;
  };
}

const STATUSES: readonly AttachmentStatus[] = [
  "pending",
  "clean",
  "infected",
  "failed",
];

function statusOf(value: unknown): AttachmentStatus {
  const status = STATUSES.find((candidate) => candidate === value);

  if (status === undefined) {
    throw new TypeError(`Unknown attachment status ${JSON.stringify(value)}`);
  }

  return status;
}

const optionalCount = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : Number(value);

/** An attachments row, as `get_attachment` and `create_attachment` return it. */
export function attachmentOf(value: unknown): Attachment {
  const row = recordOf(value, "attachments");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    subject: optionalRecordRefOf(row["subject_type"], row["subject_id"]),
    bucket: textOf(row["bucket"]),
    path: textOf(row["object_path"]),
    name: textOf(row["name"]),
    mimeType: textOf(row["mime_type"]),
    size: Number(row["size"]),
    version: Number(row["version"] ?? 1),
    width: optionalCount(row["width"]),
    height: optionalCount(row["height"]),
    pages: optionalCount(row["pages"]),
    status: statusOf(row["status"]),
    scanDetail: optionalText(row["scan_detail"]),
    metadata: isRecord(row["metadata"]) ? row["metadata"] : {},
    uploadedBy: optionalText(row["uploaded_by"]),
    author: authorOf(row["author"]),
    createdAt: toInstant(textOf(row["created_at"])),
    uploadedAt: optionalInstant(row["uploaded_at"]),
    scannedAt: optionalInstant(row["scanned_at"]),
    sha256: optionalText(row["sha256"]),
    hashVerifiedAt: optionalInstant(row["hash_verified_at"]),
    detectedMimeType: optionalText(row["detected_mime_type"]),
    documentTypeId: optionalText(row["document_type_id"]),
    source: optionalText(row["source"]),
    externalId: optionalText(row["external_id"]),
    storageStatus: storageStatusOf(row["storage_status"]),
    sourcePath: optionalText(row["source_path"]),
  };
}

const STORAGE_STATUSES: readonly AttachmentStorageStatus[] = [
  "stored",
  "pending_upload",
  "missing",
];

function storageStatusOf(value: unknown): AttachmentStorageStatus | undefined {
  return STORAGE_STATUSES.find((status) => status === value);
}

/** An `attachment_versions` row, as `list_attachment_versions` returns it. */
export function attachmentVersionOf(value: unknown): AttachmentVersion {
  const row = recordOf(value, "attachment_versions");

  return {
    attachmentId: textOf(row["attachment_id"]),
    version: Number(row["version"]),
    bucket: textOf(row["bucket"]),
    path: textOf(row["object_path"]),
    name: textOf(row["name"]),
    mimeType: textOf(row["mime_type"]),
    size: Number(row["size"]),
    width: optionalCount(row["width"]),
    height: optionalCount(row["height"]),
    pages: optionalCount(row["pages"]),
    status: statusOf(row["status"]),
    scanDetail: optionalText(row["scan_detail"]),
    uploadedBy: optionalText(row["uploaded_by"]),
    uploadedAt: optionalInstant(row["uploaded_at"]),
    scannedAt: optionalInstant(row["scanned_at"]),
    sha256: optionalText(row["sha256"]),
    hashVerifiedAt: optionalInstant(row["hash_verified_at"]),
    archivedAt: toInstant(textOf(row["archived_at"])),
  };
}

/** The parts of a file version `download` reads. */
type FileVersion = Pick<
  Attachment,
  "bucket" | "path" | "status" | "uploadedAt" | "mimeType"
>;

const CLAIM_HINTS = {
  notUploaded: "ATTACHMENT_NOT_UPLOADED",
  forbidden: "ATTACHMENT_FORBIDDEN",
} as const;

export const notFound = (): DbError =>
  dbError("not_found", "No attachment you can see has this id", {
    hint: "ATTACHMENT_NOT_FOUND",
  });

/** A Storage reply as a result, its error mapped to a `DbError`. */
export function stored<T>(
  reply: PromiseLike<StorageReply<T>>,
): AsyncResult<NonNullable<T>> {
  return storageReply(reply);
}

export function lookup(
  call: ReturnType<typeof blockCall>,
  id: string,
): AsyncResult<Attachment> {
  return call("get_attachment", { id }, (value) => value).andThen((value) =>
    Promise.resolve(
      isRecord(value) ? ok(attachmentOf(value)) : err(notFound()),
    ),
  );
}

/** Attachments as the caller: the table's and the bucket's policies apply. */
const NEW_ATTACHMENT: ReadonlySet<string> = new Set([
  "name",
  "mimeType",
  "size",
  "metadata",
  "width",
  "height",
  "pages",
  "documentType",
  "source",
  "externalId",
  "sourcePath",
]);

export function createAttachments<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: AttachmentsOptions<S>): Attachments<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const files = blockFiles(options);
  const supabase = supabaseOf(files);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "attachment fields",
  );

  const tenantless: ReadonlySet<string> = new Set(options.tenantless);

  const tenantOf = (
    subject: RecordRef | null | undefined,
  ): AsyncResult<string | null> =>
    subject !== null && subject !== undefined && tenantless.has(subject.type)
      ? AsyncResult.ok(null)
      : requireTenant(options.tenant).map((tenant): string | null => tenant);

  const typed = (value: unknown): AsyncResult<Attachment & F> =>
    AsyncResult.from(() => withFields(fields, value, attachmentOf(value)));

  const attachmentRows = entityList<readonly [unknown, Attachment]>({
    entity: "attachment",
    surface: attachmentListSurface,
    call,
    tenant: () => requireTenant(options.tenant),
    fn: "page_attachments",
    rowOf: (row) => [row, attachmentOf(row)] as const,
  });

  const find = (id: string): AsyncResult<Attachment & F> =>
    call("get_attachment", { id }, (value) => value).andThen((value) =>
      isRecord(value) ? typed(value) : AsyncResult.err(notFound()),
    );

  const confirmed = (id: string): AsyncResult<Attachment & F> =>
    call("confirm_attachment", { id }, (value) => value).andThen(typed);

  /**
   * The caller's own `confirm_attachment` keeps the uploader rule; when it
   * fails only because Storage has no object, the file is in another store.
   */
  const confirmStored = (id: string): AsyncResult<Attachment & F> =>
    AsyncResult.from(async () => {
      const own = await call("confirm_attachment", { id }, (value) => value);

      if (own.ok) {
        return typed(own.data);
      }

      if (files === undefined || !notUploaded(own.error)) {
        return own;
      }

      const found = await lookup(service, id);

      if (!found.ok) {
        return found;
      }

      const done = await confirmInStore(
        files,
        service,
        found.data,
        "ATTACHMENT_STORAGE_CLIENT",
      );

      return done.ok ? typed(done.data) : done;
    });

  const confirm = (id: string): AsyncResult<Attachment & F> => {
    if (supabase === undefined) {
      return confirmStored(id);
    }

    return claimsUploads(supabase)
      ? lookup(call, id).andThen((attachment) =>
          attachment.uploadedAt === undefined
            ? claimUpload(supabase, attachment, CLAIM_HINTS).andThen(() =>
                confirmed(id),
              )
            : confirmed(id),
        )
      : confirmed(id);
  };

  const requireScan = options.requireScan ?? options.offline !== true;
  const ttl = options.downloadTtl ?? 300;

  const noFiles = (): DbError =>
    dbError(
      "invalid_request",
      "createAttachments needs storage or files for the bytes",
      { hint: "ATTACHMENT_STORAGE_CLIENT" },
    );

  const withFiles = <T>(
    run: (store: FileStore) => AsyncResult<T>,
  ): AsyncResult<T> =>
    files === undefined
      ? AsyncResult.err(noFiles())
      : run(files).mapError(hinted("ATTACHMENT_STORAGE_CLIENT"));

  /** Why a file can't be read yet, or `undefined` once it can. */
  const gate = (
    attachment: Pick<Attachment, "status" | "uploadedAt">,
  ): DbError | undefined => {
    const readable =
      attachment.status === "clean" ||
      (!requireScan &&
        attachment.status !== "infected" &&
        attachment.uploadedAt !== undefined);

    return readable
      ? undefined
      : dbError(
          "invalid_request",
          attachment.status === "infected"
            ? "The file failed the malware scan"
            : "The file is not scanned yet",
          { hint: "ATTACHMENT_NOT_SCANNED" },
        );
  };

  const publicBuckets: ReadonlySet<string> = new Set(options.publicBuckets);

  const publicUrl = (
    attachment: Attachment,
    url: { download?: string | boolean; transform?: TransformOptions } = {},
  ): Result<string> => {
    if (files !== undefined && supabase === undefined) {
      return err(unsupported(files, "Public URLs"));
    }

    const target = supabase?.from(attachment.bucket);

    if (!publicBuckets.has(attachment.bucket) || !target?.getPublicUrl) {
      return err(
        dbError("invalid_request", "The file's bucket is not public", {
          hint: "ATTACHMENT_PRIVATE",
        }),
      );
    }

    const blocked = gate(attachment);

    if (blocked !== undefined) {
      return err(blocked);
    }

    return ok(target.getPublicUrl(attachment.path, url).data.publicUrl);
  };

  const listVersions = (
    id: string,
  ): AsyncResult<readonly AttachmentVersion[]> =>
    call("list_attachment_versions", { id }, (value) =>
      recordsOf(value, "list_attachment_versions").map(attachmentVersionOf),
    );

  const removeRowFirst = (id: string): AsyncResult<boolean> =>
    find(id)
      .andThen((attachment) =>
        listVersions(id).map((earlier) => ({ attachment, earlier })),
      )
      .andThen(({ attachment, earlier }) =>
        call("delete_attachment", { id }, (value) => value === true).andThen(
          async (deleted) => {
            if (deleted) {
              // A failed delete leaves the files queued for sweepQueued.
              await withFiles((store) =>
                store.delete(attachment.bucket, [
                  attachment.path,
                  ...earlier.map((version) => version.path),
                ]),
              );
            }

            return ok(deleted);
          },
        ),
      );

  const versionOf = (id: string, version: number): AsyncResult<FileVersion> =>
    listVersions(id).andThen((earlier) => {
      const found = earlier.find((each) => each.version === version);

      return Promise.resolve(
        found === undefined
          ? err(
              dbError("not_found", "The file has no version with this number", {
                hint: "ATTACHMENT_VERSION_NOT_FOUND",
              }),
            )
          : ok(found),
      );
    });

  const discard = async (
    created: Attachment,
    error: DbError,
  ): Promise<Result<never>> => {
    await call("delete_attachment", { id: created.id }, (value) => value);

    return err(error);
  };

  const signedUpload = (created: Attachment): AsyncResult<UploadTicket> =>
    files === undefined
      ? AsyncResult.err(noFiles())
      : signUpload(files, created, "ATTACHMENT_STORAGE_CLIENT").map((url) =>
          uploadTicket(files, url),
        );

  const create = (
    subject: RecordRef | null,
    attachment: NewAttachment,
  ): AsyncResult<Attachment & F> =>
    AsyncResult.from(() => Promise.resolve(normalizeFileName(attachment.name)))
      .andThen(() => tenantOf(subject))
      .andThen((organizationId) =>
        AsyncResult.from(() =>
          extraFieldsArg(fields, extraOf(attachment, NEW_ATTACHMENT)),
        ).andThen((more) =>
          call(
            "create_attachment",
            {
              tenant: organizationId,
              name: attachment.name,
              mime_type: attachment.mimeType,
              size: attachment.size,
              subject_type: subject?.type,
              subject_id: subject?.id,
              metadata: attachment.metadata,
              width: attachment.width,
              height: attachment.height,
              pages: attachment.pages,
              document_type: attachment.documentType,
              source: attachment.source,
              external_id: attachment.externalId,
              source_path: attachment.sourcePath,
              ...more,
            },
            (value) => value,
          ),
        ),
      )
      .andThen(typed);

  const upload = ({
    subject,
    attachment,
  }: {
    subject: RecordRef | null;
    attachment: NewAttachment;
  }): AsyncResult<AttachmentUpload<F>> =>
    create(subject, attachment).andThen(async (created) => {
      const url = await signedUpload(created);

      if (!url.ok) {
        return discard(created, url.error);
      }

      return ok({ attachment: created, ...url.data });
    });

  const client: Attachments<F> = {
    upload,
    confirm,
    get: find,
    list: (subject) =>
      tenantOf(subject).andThen((organizationId) =>
        call(
          "list_attachments",
          {
            tenant: organizationId,
            subject_type: subject?.type,
            subject_id: subject?.id,
          },
          (value) =>
            recordsOf(value, "list_attachments").map(
              (raw) => [raw, attachmentOf(raw)] as const,
            ),
        ).andThen((rows) => allWithFields(fields, rows)),
      ),
    counts: ({ type, ids }) =>
      requireTenant(options.tenant).andThen((organizationId) =>
        call(
          "attachment_counts",
          { tenant: organizationId, subject_type: type, subject_ids: ids },
          (value) => {
            const found = isRecord(value) ? value : {};

            return Object.fromEntries(
              ids.map((id) => [id, Number(found[id] ?? 0)]),
            );
          },
        ),
      ),
    attachmentPage: (page = {}) =>
      attachmentRows
        .page(page)
        .andThen((read) =>
          allWithFields(fields, read.items).then((typed) =>
            typed.ok ? ok({ ...read, items: typed.data }) : typed,
          ),
        ),
    attachmentFacets: attachmentRows.facets,
    attachmentCount: attachmentRows.count,
    download: ({ id, options: download = {} }) =>
      find(id).andThen((attachment) => {
        const { version } = download;

        const file =
          version === undefined || version === attachment.version
            ? AsyncResult.ok<FileVersion>(attachment)
            : versionOf(id, version);

        return file.andThen((chosen) => {
          const blocked = gate(chosen);

          if (blocked) {
            return Promise.resolve(err(blocked));
          }

          const inline = download.inline === true;

          if (
            inline &&
            !inlineSafe(
              (chosen === attachment
                ? attachment.detectedMimeType
                : undefined) ?? chosen.mimeType,
            )
          ) {
            return Promise.resolve(
              err(
                dbError(
                  "invalid_request",
                  "This type of file can only be downloaded, not shown inline",
                  { hint: "ATTACHMENT_INLINE_REFUSED" },
                ),
              ),
            );
          }

          return withFiles((store) =>
            store.signedUrl(chosen.bucket, chosen.path, {
              expiresIn: ttl,
              ...(inline
                ? {}
                : {
                    download:
                      typeof download.as === "string"
                        ? download.as
                        : attachment.name,
                  }),
            }),
          ).map((signedUrl) => ({ attachment, signedUrl }));
        });
      }),
    replace: ({ id, file }) =>
      call(
        "replace_attachment",
        {
          id,
          name: file.name,
          mime_type: file.mimeType,
          size: file.size,
          width: file.width,
          height: file.height,
          pages: file.pages,
        },
        (value) => value,
      )
        .andThen(typed)
        .andThen((replaced) =>
          signedUpload(replaced).map((url) => ({
            attachment: replaced,
            ...url,
          })),
        ),
    versions: listVersions,
    publicUrl: ({ attachment, options: url = {} }) =>
      publicUrl(attachment, url.as === undefined ? {} : { download: url.as }),
    restore: ({ id, version }) =>
      call(
        "restore_attachment_version",
        { id, version },
        (value) => value,
      ).andThen(typed),
    images: <V extends string = never>(
      // SAFETY: without variants V is never, so the empty record has every key.
      variants = {} as Readonly<Record<V, TransformOptions>>,
    ): AttachmentImages<V> => ({
      bucket: { id: "attachments", public: false, variants },
      publicUrl: (target, url = {}) => {
        if (typeof target === "string") {
          return err(
            dbError("invalid_request", "A public URL needs the attachment", {
              hint: "ATTACHMENT_PRIVATE",
            }),
          );
        }

        let transform: TransformOptions | undefined;

        try {
          transform = transformFor("attachments", variants, url.transform);
        } catch (cause) {
          return err(toDbError(cause));
        }

        return publicUrl(target, transform === undefined ? {} : { transform });
      },
      signedUrl: (target, url = {}) =>
        (typeof target === "string"
          ? find(target)
          : AsyncResult.ok<Attachment>(target)
        ).andThen((attachment) => {
          const blocked =
            gate(attachment) ??
            (attachment.mimeType.startsWith("image/")
              ? undefined
              : dbError("invalid_request", "The file is not an image", {
                  hint: "ATTACHMENT_NOT_IMAGE",
                }));

          if (blocked) {
            return Promise.resolve(err(blocked));
          }

          let transform: TransformOptions | undefined;

          try {
            transform = transformFor("attachments", variants, url.transform);
          } catch (cause) {
            return Promise.resolve(err(toDbError(cause)));
          }

          const expiresIn = url.ttl === undefined ? ttl : ttlSeconds(url.ttl);

          if (transform === undefined) {
            return withFiles((store) =>
              store.signedUrl(attachment.bucket, attachment.path, {
                expiresIn,
              }),
            );
          }

          if (supabase === undefined) {
            return Promise.resolve(
              err(
                files === undefined
                  ? noFiles()
                  : unsupported(files, "Image transforms"),
              ),
            );
          }

          const target = supabase.from(attachment.bucket);

          return target.createSignedUrl
            ? stored(
                target.createSignedUrl(attachment.path, expiresIn, {
                  transform,
                }),
              ).map((signed) => signed.signedUrl)
            : Promise.resolve(
                err(
                  dbError(
                    "invalid_request",
                    "The storage client has no createSignedUrl",
                    { hint: "ATTACHMENT_STORAGE_CLIENT" },
                  ),
                ),
              );
        }),
    }),
    put: ({ subject, attachment, file }) =>
      create(subject, attachment).andThen(async (created) => {
        const sent = await withFiles((store) =>
          store.put(created.bucket, created.path, file, {
            contentType: created.mimeType,
            upsert: false,
          }),
        );

        if (!sent.ok) {
          return discard(created, sent.error);
        }

        return supabase === undefined
          ? confirmStored(created.id)
          : confirmed(created.id);
      }),
    uploadFile: ({ subject, file, attachment, onProgress }) =>
      hooked
        .upload({
          subject,
          // SAFETY: the file's own name, type and size fill the required fields.
          attachment: {
            name: file.name ?? "file",
            mimeType: file.type === "" ? "application/octet-stream" : file.type,
            size: file.size,
            ...attachment,
          } as NewAttachment & Partial<F>,
        })
        .andThen(async (created) => {
          const target = supabase?.from(created.attachment.bucket);
          const total = file.size;
          const contentType = created.attachment.mimeType;

          if (supabase !== undefined && !target?.uploadToSignedUrl) {
            return discard(
              created.attachment,
              dbError(
                "invalid_request",
                "The storage client has no uploadToSignedUrl",
                { hint: "ATTACHMENT_STORAGE_CLIENT" },
              ),
            );
          }

          onProgress?.({ loaded: 0, total });

          const sent = await (target?.uploadToSignedUrl
            ? stored(
                target.uploadToSignedUrl(
                  created.attachment.path,
                  created.token,
                  file,
                  { contentType },
                ),
              )
            : sendToSignedUrl(created, file));

          if (!sent.ok) {
            return discard(created.attachment, sent.error);
          }

          onProgress?.({ loaded: total, total });

          return hooked.confirm(created.attachment.id);
        }),
    read: (id) =>
      find(id).andThen((attachment) => {
        const blocked = gate(attachment);

        if (blocked) {
          return Promise.resolve(err(blocked));
        }

        return withFiles((store) =>
          store.get(attachment.bucket, attachment.path),
        ).map((file) => ({ attachment, file }));
      }),
    claim: (id) =>
      call("claim_attachment_upload", { id }, (value) => value).andThen(typed),
    markMissing: (id) =>
      call("mark_attachment_missing", { id }, (value) => value).andThen(typed),
    documentTypes: {
      define: (type) =>
        requireTenant(options.tenant).andThen((organizationId) =>
          call(
            "define_attachment_document_type",
            {
              tenant: organizationId,
              key: type.key,
              name: type.name,
              fields: type.fields ?? {},
            },
            documentTypeOf,
          ),
        ),
      list: () =>
        requireTenant(options.tenant).andThen((organizationId) =>
          call(
            "list_attachment_document_types",
            { tenant: organizationId },
            (value) =>
              recordsOf(value, "list_attachment_document_types").map(
                documentTypeOf,
              ),
          ),
        ),
      remove: (key) =>
        requireTenant(options.tenant).andThen((organizationId) =>
          call(
            "delete_attachment_document_type",
            { tenant: organizationId, key },
            (value) => value === true,
          ),
        ),
    },
    remove: (id) =>
      options.offline === true
        ? removeRowFirst(id)
        : find(id)
            .andThen((attachment) =>
              listVersions(id).andThen((earlier) =>
                withFiles((store) =>
                  store.delete(attachment.bucket, [
                    attachment.path,
                    ...earlier.map((version) => version.path),
                  ]),
                ),
              ),
            )
            .andThen(() =>
              call("delete_attachment", { id }, (value) => value === true),
            ),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Attachments<F> = withBlockHooks(client, options.hooks, {
    block: "attachments",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
