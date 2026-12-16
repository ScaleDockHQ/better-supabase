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
  bigintOf,
  blockCall,
  nullableText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { documentLinkListSurface } from "./lists.ts";

export interface DocumentLinksOptions
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * Claims the `idempotencyKey` of `copy`, `link` and `close`:
   * `createIdempotency(...)`.
   */
  readonly idempotency?: IdempotencyClaims | undefined;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<DocumentLinks>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** A document, by type and id. */
export interface DocumentRef {
  /** The document type, such as `order`. */
  readonly type: string;
  readonly id: string;
}

/** `open`: nothing copied. `partly`: some of it. `done`: all of it. */
export type LineStatus = "open" | "partly" | "done";

/** One source line with what was copied from it. */
export interface DocumentLine {
  readonly sourceLineId: string;
  readonly quantity: number;
  /** Quantity taken by live links. */
  readonly linked: number;
  /** What a link can still take, before the type's tolerance. */
  readonly open: number;
  readonly status: LineStatus;
}

/**
 * `copy`: the target took the source, or a part of its lines, so the source
 * can't be cancelled while the link is live. `lineage`: where the target came
 * from, and nothing else.
 */
export type DocumentLinkKind = "copy" | "lineage";

/** Which way `trace` walks from a document. */
export type TraceDirection = "sources" | "targets" | "both";

/** One document of a trace. */
export interface TracedDocument extends DocumentRef {
  /** How the link it was found through was made. */
  readonly kind: DocumentLinkKind;
  /** Links between it and the document the trace starts at. */
  readonly depth: number;
  /** `sources`: it came before. `targets`: it was made from it. */
  readonly direction: Exclude<TraceDirection, "both">;
  /** The document it was found from. */
  readonly via: DocumentRef;
  /** Set when that link was released: the target was cancelled or deleted. */
  readonly releasedAt?: Temporal.Instant;
}

/** The documents one document came from and became. */
export interface DocumentTrace {
  /** Nearest first. Only documents the caller can read. */
  readonly documents: readonly TracedDocument[];
  /**
   * There are more documents the caller can read, past `maxDepth` or past the
   * 500 a trace returns.
   */
  readonly truncated: boolean;
}

/** A link from a source document, or one of its lines, to a target. */
export interface DocumentLink {
  readonly id: string;
  readonly organizationId: string;
  readonly source: DocumentRef;
  readonly sourceLineId?: string;
  readonly target: DocumentRef;
  readonly targetLineId?: string;
  readonly kind: DocumentLinkKind;
  /** What the link takes from the source line; absent for a header link. */
  readonly quantity?: number;
  /** In minor units. */
  readonly amount?: bigint;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  /** Set once the target was cancelled or the link was released. */
  readonly releasedAt?: Temporal.Instant;
  readonly releaseReason?: string;
}

/** The quantity a copy takes from one source line. */
export interface LinkLineInput {
  readonly sourceLineId: string;
  readonly quantity: number | string;
  /** The line of the target that takes it. */
  readonly targetLineId?: string;
  /** In minor units, such as the share of a fee billed. */
  readonly amount?: bigint | number | string;
}

/** The close state of a document. */
export interface DocumentClosure {
  readonly organizationId: string;
  readonly document: DocumentRef;
  readonly closed: boolean;
  readonly closedAt?: Temporal.Instant;
  readonly closedBy?: string;
  readonly closeReason?: string;
  readonly reopenedAt?: Temporal.Instant;
}

export interface DocumentLinkListOptions {
  readonly source?: DocumentRef;
  readonly target?: DocumentRef;
  /** `true`: links that still take quantity. `false`: released ones. */
  readonly live?: boolean;
  readonly kind?: DocumentLinkKind;
  readonly pageSize?: number;
}

export interface CopiedDocument {
  readonly target: DocumentRef;
  readonly links: readonly DocumentLink[];
}

export interface DocumentLinks {
  /**
   * Copies a document to a new draft of another type, taking the quantities
   * given (every open line quantity without `lines`), and links them in one
   * transaction. The target type needs a `build` function in
   * `blocks.document-links.on`. Needs `document_links.link`. Fails with
   * `DOCUMENT_LINKS_OVER_QUANTITY` when a line has less left, and with
   * `DOCUMENT_LINKS_APPROVAL_PENDING` or `DOCUMENT_LINKS_CLOSED` for a source
   * that is pending approval or closed.
   */
  copy(input: {
    readonly source: DocumentRef;
    readonly targetType: string;
    readonly lines?: readonly LinkLineInput[];
    /** Handed to the build function. */
    readonly params?: Readonly<Record<string, unknown>>;
    /** Makes a retry return the first result (`idempotency` option). */
    readonly idempotencyKey?: string | undefined;
  }): AsyncResult<CopiedDocument>;
  /**
   * Links documents that already exist: the lines given, or the two headers.
   * `kind: "lineage"` records where the target came from and takes no lines.
   * Needs `document_links.link`.
   */
  link(input: {
    readonly source: DocumentRef;
    readonly target: DocumentRef;
    readonly lines?: readonly LinkLineInput[];
    /** Default `copy`. */
    readonly kind?: DocumentLinkKind;
    /** Makes a retry return the first result (`idempotency` option). */
    readonly idempotencyKey?: string | undefined;
  }): AsyncResult<readonly DocumentLink[]>;
  /**
   * Releases the links that take quantity for a target, as when it is
   * cancelled: the source lines get the quantity back. Returns how many.
   */
  release(input: {
    readonly target: DocumentRef;
    readonly reason?: string;
  }): AsyncResult<number>;
  /**
   * A document's lines with what was copied and what is open. Each target type
   * takes from its own share of a line: an order line is shipped once and
   * invoiced once. `targetType` names the share; without it a line reports the
   * type that took most.
   */
  lines(
    document: DocumentRef & { readonly targetType?: string | undefined },
  ): AsyncResult<readonly DocumentLine[]>;
  /**
   * Where a document came from and what became of it, over every link: a
   * payment back to its invoice, order, quote and deal. It stops at a document
   * the caller can't read, so a trace never names one. Fails with
   * `DOCUMENT_LINKS_NOT_FOUND` when the caller can't read the document itself.
   */
  trace(input: {
    readonly document: DocumentRef;
    /** Default `sources`. */
    readonly direction?: TraceDirection;
    /** Links to follow, at most 50. Default 20. */
    readonly maxDepth?: number;
  }): AsyncResult<DocumentTrace>;
  /** Closes a document: no more copies, no ledger or stock effect. */
  close(input: {
    readonly document: DocumentRef;
    readonly reason?: string;
    /** Makes a retry return the first result (`idempotency` option). */
    readonly idempotencyKey?: string | undefined;
  }): AsyncResult<DocumentClosure>;
  reopen(document: DocumentRef): AsyncResult<DocumentClosure>;
  closure(document: DocumentRef): AsyncResult<DocumentClosure>;
  /** Latest first. A capped convenience; `documentLinkPage` pages. */
  list(options?: DocumentLinkListOptions): AsyncResult<readonly DocumentLink[]>;
  documentLinkPage(options?: PageOptions): AsyncResult<ListPage<DocumentLink>>;
  documentLinkFacets(
    options?: FacetOptions,
  ): AsyncResult<readonly FacetResult[]>;
  documentLinkCount(options?: CountOptions): AsyncResult<Count>;
}

const optionalText = (value: unknown): string | undefined =>
  nullableText(value) ?? undefined;

function quantityOf(value: unknown): number {
  const found = Number(value);

  if (!Number.isFinite(found)) {
    throw new TypeError("a document quantity is a finite number");
  }

  return found;
}

const kindOf = (value: unknown): DocumentLinkKind =>
  textOf(value) === "lineage" ? "lineage" : "copy";

function traceOf(value: unknown): DocumentTrace {
  const row = recordOf(value, "trace_document");

  return {
    documents: recordsOf(row["documents"], "trace_document").map((each) => {
      const via = recordOf(each["via"], "trace_document");
      const releasedAt = optionalText(each["releasedAt"]);

      return {
        type: textOf(each["type"]),
        id: textOf(each["id"]),
        kind: kindOf(each["kind"]),
        depth: quantityOf(each["depth"]),
        direction:
          textOf(each["direction"]) === "targets" ? "targets" : "sources",
        via: { type: textOf(via["type"]), id: textOf(via["id"]) },
        ...(releasedAt === undefined
          ? {}
          : { releasedAt: requiredInstant(releasedAt, "releasedAt") }),
      };
    }),
    truncated: row["truncated"] === true,
  };
}

function linkOf(value: unknown, fn: string): DocumentLink {
  const row = recordOf(value, fn);
  const sourceLineId = optionalText(row["sourceLineId"]);
  const targetLineId = optionalText(row["targetLineId"]);
  const quantity = optionalText(row["quantity"]);
  const amount = optionalText(row["amount"]);
  const createdBy = optionalText(row["createdBy"]);
  const releaseReason = optionalText(row["releaseReason"]);

  const released =
    row["releasedAt"] === null || row["releasedAt"] === undefined
      ? undefined
      : requiredInstant(row["releasedAt"], "releasedAt");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    source: { type: textOf(row["sourceType"]), id: textOf(row["sourceId"]) },
    target: { type: textOf(row["targetType"]), id: textOf(row["targetId"]) },
    kind: kindOf(row["kind"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(sourceLineId === undefined ? {} : { sourceLineId }),
    ...(targetLineId === undefined ? {} : { targetLineId }),
    ...(quantity === undefined ? {} : { quantity: quantityOf(quantity) }),
    ...(amount === undefined ? {} : { amount: bigintOf(amount, "amount") }),
    ...(createdBy === undefined ? {} : { createdBy }),
    ...(released === undefined ? {} : { releasedAt: released }),
    ...(releaseReason === undefined ? {} : { releaseReason }),
  };
}

function lineOf(value: unknown, fn: string): DocumentLine {
  const row = recordOf(value, fn);

  return {
    sourceLineId: textOf(row["sourceLineId"]),
    quantity: quantityOf(row["quantity"]),
    linked: quantityOf(row["linked"]),
    open: quantityOf(row["open"]),
    // SAFETY: the SQL case expression yields only these three values.
    status: textOf(row["status"]) as LineStatus,
  };
}

function closureOf(value: unknown, fn: string): DocumentClosure {
  const row = recordOf(value, fn);
  const closedAt = optionalText(row["closedAt"]);
  const reopenedAt = optionalText(row["reopenedAt"]);
  const closedBy = optionalText(row["closedBy"]);
  const closeReason = optionalText(row["closeReason"]);

  return {
    organizationId: textOf(row["organizationId"]),
    document: {
      type: textOf(row["documentType"]),
      id: textOf(row["documentId"]),
    },
    closed: row["closed"] === true,
    ...(closedAt === undefined
      ? {}
      : { closedAt: requiredInstant(closedAt, "closedAt") }),
    ...(closedBy === undefined ? {} : { closedBy }),
    ...(closeReason === undefined ? {} : { closeReason }),
    ...(reopenedAt === undefined
      ? {}
      : { reopenedAt: requiredInstant(reopenedAt, "reopenedAt") }),
  };
}

function linesArg(
  lines: readonly LinkLineInput[] | undefined,
): readonly Record<string, unknown>[] | null {
  return lines === undefined
    ? null
    : lines.map((line) => ({
        sourceLineId: line.sourceLineId,
        quantity: String(line.quantity),
        ...(line.targetLineId === undefined
          ? {}
          : { targetLineId: line.targetLineId }),
        ...(line.amount === undefined ? {} : { amount: String(line.amount) }),
      }));
}

/** The `document-links` SQL module as typed calls. */
export function createDocumentLinks(
  options: DocumentLinksOptions,
): DocumentLinks {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const link =
    (fn: string) =>
    (value: unknown): DocumentLink =>
      linkOf(value, fn);

  const links = entityList({
    entity: "document_link",
    surface: documentLinkListSurface,
    call,
    tenant,
    fn: "list_document_links",
    rowOf: linkOf,
  });

  const client: DocumentLinks = {
    copy: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          source_type: input.source.type,
          source_id: input.source.id,
          target_type: input.targetType,
          lines: linesArg(input.lines),
          params: input.params ?? {},
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "copy_document",
          args: sent,
          run: () => call("copy_document", sent, (value) => value),
          decode: (value) => {
            const row = recordOf(value, "copy_document");

            return {
              target: {
                type: textOf(row["targetType"]),
                id: textOf(row["targetId"]),
              },
              links: recordsOf(row["links"], "copy_document").map(
                link("copy_document"),
              ),
            };
          },
        });
      }),
    link: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          source_type: input.source.type,
          source_id: input.source.id,
          target_type: input.target.type,
          target_id: input.target.id,
          lines: linesArg(input.lines),
          ...(input.kind === undefined ? {} : { kind: input.kind }),
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "link_documents",
          args: sent,
          run: () => call("link_documents", sent, (value) => value),
          decode: (value) =>
            recordsOf(value, "link_documents").map(link("link_documents")),
        });
      }),
    release: ({ target, reason }) =>
      tenant().andThen((organizationId) =>
        call(
          "release_document_links",
          {
            tenant: organizationId,
            target_type: target.type,
            target_id: target.id,
            reason: reason ?? null,
          },
          Number,
        ),
      ),
    lines: (document) =>
      tenant().andThen((organizationId) =>
        call(
          "get_document_lines",
          {
            tenant: organizationId,
            doc_type: document.type,
            doc_id: document.id,
            target_type: document.targetType ?? null,
          },
          (value) =>
            recordsOf(value, "get_document_lines").map((row) =>
              lineOf(row, "get_document_lines"),
            ),
        ),
      ),
    trace: ({ document, direction, maxDepth }) =>
      tenant().andThen((organizationId) =>
        call(
          "trace_document",
          {
            tenant: organizationId,
            doc_type: document.type,
            doc_id: document.id,
            direction: direction ?? "sources",
            max_depth: maxDepth ?? 20,
          },
          traceOf,
        ),
      ),
    close: ({ document, reason, idempotencyKey }) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          doc_type: document.type,
          doc_id: document.id,
          reason: reason ?? null,
        };

        return idempotentCall({
          claims: options.idempotency,
          key: idempotencyKey,
          scope: organizationId,
          name: "close_document",
          args: sent,
          run: () => call("close_document", sent, (value) => value),
          decode: (value) => closureOf(value, "close_document"),
        });
      }),
    reopen: (document) =>
      tenant().andThen((organizationId) =>
        call(
          "reopen_document",
          {
            tenant: organizationId,
            doc_type: document.type,
            doc_id: document.id,
          },
          (value) => closureOf(value, "reopen_document"),
        ),
      ),
    closure: (document) =>
      tenant().andThen((organizationId) =>
        call(
          "get_document_closure",
          {
            tenant: organizationId,
            doc_type: document.type,
            doc_id: document.id,
          },
          (value) => closureOf(value, "get_document_closure"),
        ),
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_document_links",
          {
            tenant: organizationId,
            filters: {
              ...(list.source === undefined
                ? {}
                : { sourceType: list.source.type, sourceId: list.source.id }),
              ...(list.target === undefined
                ? {}
                : { targetType: list.target.type, targetId: list.target.id }),
              ...(list.live === undefined ? {} : { live: list.live }),
              ...(list.kind === undefined ? {} : { kind: list.kind }),
              ...(list.pageSize === undefined ? {} : { limit: list.pageSize }),
            },
          },
          (value) =>
            recordsOf(value, "list_document_links").map(
              link("list_document_links"),
            ),
        ),
      ),
    documentLinkPage: links.page,
    documentLinkFacets: links.facets,
    documentLinkCount: links.count,
  };

  return withBlockHooks(client, options.hooks, {
    block: "document-links",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
