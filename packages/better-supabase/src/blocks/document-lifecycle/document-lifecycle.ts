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
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import {
  applyTemporal,
  blockCall,
  nullableText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { lifecycleDocumentListSurface } from "./lists.ts";

/** 0 draft, 1 submitted, 2 cancelled. */
export type Docstatus = 0 | 1 | 2;

export interface DocumentLifecycleOptions
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** Claims `amend({ type, id, idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<DocumentLifecycle>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/**
 * The lifecycle state of one record. A record with no row is a draft:
 * `docstatus` 0 with no `id`.
 */
export interface LifecycleDocument {
  /** The lifecycle row's id; absent on a draft that has no row yet. */
  readonly id?: string;
  readonly organizationId: string;
  readonly documentType: string;
  readonly documentId: string;
  readonly docstatus: Docstatus;
  /** The record's number, or the original's with `-1`, `-2` and so on. */
  readonly name?: string;
  /** The original's name; an amended copy keeps counting from it. */
  readonly rootName?: string;
  /** 0 for an original, 1 for its first amendment, and so on. */
  readonly amendment: number;
  /** The cancelled document this one amends. */
  readonly amendedFrom?: string;
  /** The live amendment of this cancelled document. */
  readonly amendedTo?: string;
  readonly submittedAt?: Temporal.Instant;
  readonly submittedBy?: string;
  readonly cancelledAt?: Temporal.Instant;
  readonly cancelledBy?: string;
  readonly cancelReason?: string;
  readonly createdAt?: Temporal.Instant;
  readonly updatedAt?: Temporal.Instant;
}

export interface DocumentRef {
  /** The record type, such as `invoice`. */
  readonly type: string;
  /** The record's id. */
  readonly id: string;
}

export interface LifecycleListOptions {
  readonly documentType?: string;
  readonly docstatus?: Docstatus;
  readonly amendedFrom?: string;
  readonly pageSize?: number;
}

export interface DocumentLifecycle {
  /**
   * Submits a draft: from then on it is read-only for every role. Needs
   * `document_lifecycle.submit`.
   */
  submit(document: DocumentRef): AsyncResult<LifecycleDocument>;
  /**
   * Cancels a submitted document, and returns what it consumed on its sources.
   * Fails with `DOCUMENT_LINKS_LIVE` while a live document was copied from it.
   * Needs `document_lifecycle.cancel`.
   */
  cancel(input: {
    readonly document: DocumentRef;
    readonly reason?: string;
  }): AsyncResult<LifecycleDocument>;
  /**
   * Copies a cancelled document into a new draft named after it with `-1`, `-2`
   * and so on, linked to the original. Needs `document_lifecycle.amend`. The
   * returned `documentId` is the new draft's id. An `idempotencyKey` makes a
   * retry return the first draft instead of failing (`idempotency` option).
   */
  amend(
    document: DocumentRef & { readonly idempotencyKey?: string | undefined },
  ): AsyncResult<LifecycleDocument>;
  /** The state of one record; a record with no row is a draft. */
  get(document: DocumentRef): AsyncResult<LifecycleDocument>;
  /** Records with a lifecycle row, latest first. A capped convenience. */
  list(
    options?: LifecycleListOptions,
  ): AsyncResult<readonly LifecycleDocument[]>;
  /** One keyset page of lifecycle rows. */
  lifecycleDocumentPage(
    options?: PageOptions,
  ): AsyncResult<ListPage<LifecycleDocument>>;
  /** The values of each facet and their counts. */
  lifecycleDocumentFacets(
    options?: FacetOptions,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many rows match the page's filters. */
  lifecycleDocumentCount(options?: CountOptions): AsyncResult<Count>;
}

function documentOf(value: unknown, fn: string): LifecycleDocument {
  const row = recordOf(value, fn);

  const text = (key: string): string | undefined =>
    nullableText(row[key]) ?? undefined;

  const instant = (key: string): Temporal.Instant | undefined =>
    row[key] === null || row[key] === undefined
      ? undefined
      : requiredInstant(row[key], key);

  const name = text("name");
  const rootName = text("rootName");
  const id = text("id");
  const amendedFrom = text("amendedFrom");
  const amendedTo = text("amendedTo");
  const submittedBy = text("submittedBy");
  const cancelledBy = text("cancelledBy");
  const cancelReason = text("cancelReason");
  const submittedAt = instant("submittedAt");
  const cancelledAt = instant("cancelledAt");
  const createdAt = instant("createdAt");
  const updatedAt = instant("updatedAt");
  const status = Number(row["docstatus"]);

  return {
    ...(id === undefined ? {} : { id }),
    organizationId: textOf(row["organizationId"]),
    documentType: textOf(row["documentType"]),
    documentId: textOf(row["documentId"]),
    // SAFETY: the SQL check constraint limits docstatus to 0, 1 and 2.
    docstatus: status as Docstatus,
    amendment: Number(row["amendment"] ?? 0),
    ...(name === undefined ? {} : { name }),
    ...(rootName === undefined ? {} : { rootName }),
    ...(amendedFrom === undefined ? {} : { amendedFrom }),
    ...(amendedTo === undefined ? {} : { amendedTo }),
    ...(submittedAt === undefined ? {} : { submittedAt }),
    ...(submittedBy === undefined ? {} : { submittedBy }),
    ...(cancelledAt === undefined ? {} : { cancelledAt }),
    ...(cancelledBy === undefined ? {} : { cancelledBy }),
    ...(cancelReason === undefined ? {} : { cancelReason }),
    ...(createdAt === undefined ? {} : { createdAt }),
    ...(updatedAt === undefined ? {} : { updatedAt }),
  };
}

/** The `document-lifecycle` SQL module as typed calls. */
export function createDocumentLifecycle(
  options: DocumentLifecycleOptions,
): DocumentLifecycle {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const row =
    (fn: string) =>
    (value: unknown): LifecycleDocument =>
      documentOf(value, fn);

  const states = entityList({
    entity: "lifecycle_document",
    surface: lifecycleDocumentListSurface,
    call,
    tenant,
    fn: "list_lifecycle_documents",
    rowOf: documentOf,
  });

  const client: DocumentLifecycle = {
    submit: (document) =>
      call(
        "submit_document",
        { doc_type: document.type, doc_id: document.id },
        row("submit_document"),
      ),
    cancel: ({ document, reason }) =>
      call(
        "cancel_document",
        {
          doc_type: document.type,
          doc_id: document.id,
          reason: reason ?? null,
        },
        row("cancel_document"),
      ),
    amend: (document) => {
      const sent = { doc_type: document.type, doc_id: document.id };

      return idempotentCall({
        claims: options.idempotency,
        key: document.idempotencyKey,
        scope: `${document.type}:${document.id}`,
        name: "amend_document",
        args: sent,
        run: () => call("amend_document", sent, (value) => value),
        decode: row("amend_document"),
      });
    },
    get: (document) =>
      call(
        "get_lifecycle_document",
        { doc_type: document.type, doc_id: document.id },
        row("get_lifecycle_document"),
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_lifecycle_documents",
          {
            tenant: organizationId,
            filters: {
              ...(list.documentType === undefined
                ? {}
                : { documentType: list.documentType }),
              ...(list.docstatus === undefined
                ? {}
                : { docstatus: String(list.docstatus) }),
              ...(list.amendedFrom === undefined
                ? {}
                : { amendedFrom: list.amendedFrom }),
              ...(list.pageSize === undefined ? {} : { limit: list.pageSize }),
            },
          },
          (value) =>
            recordsOf(value, "list_lifecycle_documents").map(
              row("list_lifecycle_documents"),
            ),
        ),
      ),
    lifecycleDocumentPage: states.page,
    lifecycleDocumentFacets: states.facets,
    lifecycleDocumentCount: states.count,
  };

  return withBlockHooks(client, options.hooks, {
    block: "document-lifecycle",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
