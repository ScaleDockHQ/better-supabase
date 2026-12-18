import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { AiFile, AiFiles } from "../ai-files/ai-files.ts";
import type { JobHandler } from "../queue/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { KnowledgeCollections } from "./collections.ts";
import type { KnowledgeQualityMethods } from "./quality.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { DbException, dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { vectorLiteral as pgVector } from "../../core/search.ts";
import { tenantOf } from "../../core/tenant-key.ts";
import {
  applyTemporal,
  blockCall,
  errorText,
  isRecord,
  optionalText,
  recordOf,
  recordOrEmpty,
  recordsOf,
  run,
  textOf,
  instantOf,
  injectableOf,
} from "../shared.ts";
import { knowledgeCollections } from "./collections.ts";
import { documentListSurface } from "./lists.ts";
import { qualityMethods } from "./quality.ts";

/** What a version 2 embedder returns: the vectors and what they cost. */
export interface EmbedResult {
  readonly embeddings: readonly (readonly number[])[];
  /** The tokens the provider counted, when it reports them. */
  readonly usage?: { readonly tokens: number };
}

interface EmbedderBase {
  /** The name stored with each document and embedding. */
  readonly model: string;
}

/** The first embedder contract: `embed` returns the vectors. */
export interface EmbedderV1 extends EmbedderBase {
  /** Omitted means 1. */
  readonly apiVersion?: 1;
  embed(
    values: readonly string[],
    options?: { readonly signal?: AbortSignal },
  ): Promise<readonly (readonly number[])[]>;
}

/** The second embedder contract: `embed` returns the vectors and the usage. */
export interface EmbedderV2 extends EmbedderBase {
  readonly apiVersion: 2;
  embed(
    values: readonly string[],
    options?: { readonly signal?: AbortSignal },
  ): Promise<EmbedResult>;
}

/**
 * Turns texts into vectors. `model` is stored with each document, so a document
 * embedded by another model can be found and embedded again. Version 1 returns
 * the vectors; version 2 returns `{ embeddings, usage }`, and the blocks accept
 * both.
 */
export type Embedder = EmbedderV1 | EmbedderV2;

/** Embeds `values` with either embedder version and returns the version 2 shape. */
export async function embedVectors(
  embedder: Embedder,
  values: readonly string[],
  options?: { readonly signal?: AbortSignal },
): Promise<EmbedResult> {
  if (embedder.apiVersion === 2) {
    return embedder.embed(values, options);
  }

  return { embeddings: await embedder.embed(values, options) };
}

export type KnowledgeScope =
  | "organization"
  | "agent"
  | "project"
  | "chat"
  | "user"
  | "subject";

/**
 * The record subject knowledge is about: a `config.recordTypes` type and its
 * id.
 */
export interface KnowledgeSubject {
  readonly type: string;
  readonly id: string;
}

export type KnowledgeStatus = "pending" | "ready" | "failed" | "stale";

/** Distinct embedded document count for one embedding model. */
export interface KnowledgeModelCount {
  readonly model: string | null;
  readonly documents: number;
}

/** Counts returned by `invalidateEmbeddings`. */
export interface KnowledgeInvalidated {
  readonly documents: number;
  readonly chunks: number;
}

export interface KnowledgeDocument {
  readonly id: string;
  /** None for a system document, which every tenant reads. */
  readonly organizationId: string | undefined;
  /** None for a system document. */
  readonly ownerId: string | undefined;
  readonly scope: KnowledgeScope;
  /**
   * The agent, project, chat or user the document belongs to; none for
   * organization and subject scope.
   */
  readonly scopeId: string | undefined;
  /** The record of a subject-scoped document. */
  readonly subject: KnowledgeSubject | undefined;
  readonly fileId: string | undefined;
  readonly title: string;
  readonly source: string | undefined;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly status: KnowledgeStatus;
  readonly error: string | undefined;
  readonly chunkCount: number;
  readonly embeddingModel: string | undefined;
  readonly collectionId: string | undefined;
  /** The drive node the document was made from, with `options.driveNodes`. */
  readonly driveNodeId?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface NewKnowledgeDocument {
  readonly title: string;
  /** Default `user`, scoped to the caller. */
  readonly scope?: KnowledgeScope;
  readonly scopeId?: string;
  /**
   * The record for scope `subject`, which the caller must be able to read. Only
   * those who can read the record (`can_subject`) read the document.
   */
  readonly subject?: KnowledgeSubject;
  readonly fileId?: string;
  /** Where the text came from: a URL, a file name or a table. */
  readonly source?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** The service role only: the user the document belongs to. */
  readonly ownerId?: string;
  /** A collection of the tenant, or a system collection. */
  readonly collectionId?: string;
  /**
   * The drive node the document was made from. Needs `options.driveNodes`; with
   * the drive block the node must be the tenant's.
   */
  readonly driveNodeId?: string;
}

/** Where a chunk sits in its document, so a citation can point at it. */
export interface ChunkPosition {
  /**
   * Offset of the first character in the document text, after line endings are
   * normalized and the text is trimmed.
   */
  readonly start: number;
  /** Offset after the last character. */
  readonly end: number;
  /**
   * The 1-based page, when the text has form feeds between pages (the PDF
   * extractor adds them).
   */
  readonly page?: number;
  /** The nearest Markdown heading above the chunk. */
  readonly heading?: string;
}

export interface KnowledgeChunk {
  readonly content: string;
  /** An estimate of the tokens in `content`. */
  readonly tokens?: number;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** Stored in the chunk's metadata under `position`; `chunk()` sets it. */
  readonly position?: ChunkPosition;
}

export interface KnowledgeHit {
  readonly documentId: string;
  readonly index: number;
  readonly content: string;
  readonly metadata: Readonly<Record<string, unknown>>;
  /** Where the chunk sits in the document, when it was ingested with a position. */
  readonly position?: ChunkPosition | undefined;
  readonly title: string;
  /** The fused reciprocal rank score; higher is better. */
  readonly score: number;
  /** The chunk's id: `documentId#index` unless the database returns one. */
  readonly chunkId: string;
  /**
   * The document's tenant; none for a system document or when the database
   * omits it.
   */
  readonly organizationId: string | undefined;
}

export interface KnowledgeQuery {
  /** Searched as full text, and embedded when the block has an embedder. */
  readonly text?: string;
  /** An embedding of the query, used instead of embedding `text`. */
  readonly embedding?: readonly number[];
  /**
   * The model that made `embedding`. Defaults to the embedder's model. Only
   * chunks of documents that model embedded are compared, and an embedding
   * without either fails with `KNOWLEDGE_MODEL_REQUIRED`.
   */
  readonly model?: string;
}

export interface KnowledgeSearchOptions {
  /**
   * The scopes to search, each with an optional id (and a type for scope
   * `subject`); every scope when unset.
   */
  readonly scopes?: readonly {
    readonly scope: KnowledgeScope;
    readonly id?: string;
    readonly type?: string;
  }[];
  /** How many chunks to return. Default 8, at most 100. */
  readonly k?: number;
  /** Only the documents of these collections. */
  readonly collections?: readonly string[];
  /** Matches documents whose metadata contains this object. */
  readonly filter?: Readonly<Record<string, unknown>>;
  /**
   * `false` ranks the hits by score alone instead of by collection priority
   * first, in the database. Overrides the block's `priorityOrder` for this
   * search.
   */
  readonly priorityOrder?: boolean;
  /**
   * `hnsw.ef_search` for this search, 1 to 1000 (pgvector's default is 40). A
   * higher value finds more of the true neighbours and takes longer;
   * `recallProbe` measures what it buys.
   */
  readonly efSearch?: number;
  readonly signal?: AbortSignal;
}

/** What `recallProbe` measured over a sample of stored chunks. */
export interface KnowledgeRecall {
  /** The chunks used as queries; fewer than asked for when there are fewer. */
  readonly sampled: number;
  readonly k: number;
  /** The average share of the true `k` nearest chunks found, in basis points. */
  readonly recallBps: number | undefined;
  /** The lowest share of one query. */
  readonly worstBps: number | undefined;
  /**
   * `false` when Postgres chose an exact plan, so the recall is not the
   * index's.
   */
  readonly indexUsed: boolean;
  /** The average time of one query through the index, in milliseconds. */
  readonly indexMs: number | undefined;
  /** The average time of the exact search. */
  readonly exactMs: number | undefined;
}

export interface ChunkOptions {
  /** The most characters in a chunk. Default 2000. */
  readonly size?: number;
  /**
   * Characters repeated from the end of the previous chunk. Default 200, or a
   * tenth of a smaller `size`.
   */
  readonly overlap?: number;
}

export interface KnowledgeOptions extends BlockTemporalOptions {
  /** Calls as the user: `rpcTransport(supabase)`. */
  readonly transport: BlockTransport;
  /** Calls as the service role, for `process`, `drain` and `reembed`. */
  readonly service?: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** Embeds chunks and queries; without one, search is full text only. */
  readonly embedder?: Embedder;
  /**
   * The vector size of the embeddings column (the module's `dimensions`). An
   * embedder that returns another size fails with
   * `KNOWLEDGE_DIMENSION_MISMATCH` before anything is written.
   */
  readonly dimensions?: number;
  /**
   * Orders search hits by collection priority first (default `true`), or by
   * score alone when `false`. A search can override it.
   */
  readonly priorityOrder?: boolean;
  /** The ai-files block, for `ingest.file`. */
  readonly files?: AiFiles;
  /**
   * The text of a file. The default decodes `text/*`, JSON, XML and YAML as
   * UTF-8 and fails with `KNOWLEDGE_UNSUPPORTED` for anything else.
   */
  readonly extract?: (file: AiFile, data: Uint8Array) => Promise<string>;
  readonly chunking?: ChunkOptions;
  /** Chunks per embedding call. Default 64. */
  readonly batchSize?: number;
  /**
   * `withBlockHooks` hooks around the methods, and around each group's under
   * its name (ADR 0015).
   */
  readonly hooks?: KnowledgeHooks;
  /** Receives the errors `after` hooks throw. */
  readonly logger?: Logger;
}

/**
 * Hooks for `Knowledge`: the top-level methods, and `documents` and `ingest` by
 * group.
 */
export type KnowledgeHooks = BlockHooks<Knowledge> & {
  readonly collections?: BlockHooks<Knowledge["collections"]>;
  readonly documents?: BlockHooks<Knowledge["documents"]>;
  readonly ingest?: BlockHooks<Knowledge["ingest"]>;
};

export interface Knowledge extends KnowledgeQualityMethods {
  /** Collections of documents with a visibility, a priority and grants. */
  readonly collections: KnowledgeCollections;
  readonly documents: {
    /**
     * Creates a document. `organizationId` null creates a system document,
     * which every tenant reads (service role).
     */
    create(input: {
      organizationId: string | null;
      document: NewKnowledgeDocument;
    }): AsyncResult<KnowledgeDocument>;
    get(documentId: string): AsyncResult<KnowledgeDocument>;
    /**
     * One keyset page of documents, newest first. `filters` takes `scope` and
     * `status` as lists and `collectionId`, `scopeId`, `subjectType` and
     * `subjectId` as one value; `q` searches the title.
     */
    page(
      options: PageOptions & RequiredTenantOption,
    ): AsyncResult<ListPage<KnowledgeDocument>>;
    /**
     * The values of each facet (`scope`, `status`) and how many documents hold
     * each.
     */
    facets(
      options: FacetOptions & RequiredTenantOption,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many documents match the page's filters. */
    count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
    /**
     * By creation time.
     *
     * A capped convenience; `page` pages by keyset (ADR 1077).
     */
    list(
      input: { organizationId: string } & {
        readonly scope?: KnowledgeScope;
        readonly scopeId?: string;
        readonly limit?: number;
        /** The documents of a collection, system ones included. */
        readonly collectionId?: string;
        /** The subject knowledge about this record. */
        readonly subject?: KnowledgeSubject;
      },
    ): AsyncResult<readonly KnowledgeDocument[]>;
    /** Replaces the chunks; unchanged chunks keep their embedding. */
    write(input: {
      documentId: string;
      chunks: readonly KnowledgeChunk[];
    }): AsyncResult<KnowledgeDocument>;
    remove(documentId: string): AsyncResult<boolean>;
  };
  readonly ingest: {
    /**
     * Creates a document from text and writes its chunks; null creates a system
     * document (service role).
     */
    text(input: {
      organizationId: string | null;
      document: NewKnowledgeDocument & { readonly text: string };
    }): AsyncResult<KnowledgeDocument>;
    /** Creates a document from a ready ai-files file and writes its chunks. */
    file(input: {
      organizationId: string;
      fileId: string;
      document?: Partial<NewKnowledgeDocument> | undefined;
    }): AsyncResult<KnowledgeDocument>;
    /**
     * Creates a pending document for a ready ai-files file and enqueues its
     * ingestion on `options.ingestQueue` (`queue_knowledge_file`, with the
     * ai-files and jobs blocks). `ingestJob()` does the work.
     */
    queue(input: {
      organizationId: string;
      fileId: string;
      document?: Partial<NewKnowledgeDocument> | undefined;
    }): AsyncResult<KnowledgeDocument>;
  };
  /**
   * Embeds a document's pending chunks (service role). Returns how many still
   * wait, 0 once the document is ready.
   */
  process(input: {
    documentId: string;
    options?: { readonly signal?: AbortSignal | undefined };
  }): AsyncResult<number>;
  /**
   * The handler for the `knowledge_embed` queue. The last attempt marks the
   * document failed with the error.
   */
  embedJob(): JobHandler<{ readonly document_id: string }>;
  /**
   * The handler for the `knowledge_ingest` queue: reads the document's file
   * through `options.files`, extracts its text and writes the chunks, which
   * enqueues their embedding. Runs as the service role, so `files` needs a
   * service transport. The last attempt marks the document failed.
   */
  ingestJob(): JobHandler<{ readonly document_id: string }>;
  /**
   * Processes pending documents without a queue (service role). Returns how
   * many. A document is marked failed only after `attempts` (default 3) tries
   * fail, and never when the signal aborted it.
   */
  drain(options?: {
    readonly batch?: number;
    readonly attempts?: number;
    readonly signal?: AbortSignal;
  }): AsyncResult<number>;
  search(
    input: {
      organizationId: string;
      query: string | KnowledgeQuery;
    } & KnowledgeSearchOptions,
  ): AsyncResult<readonly KnowledgeHit[]>;
  /**
   * Runs the vector part of `search` with a random sample of stored chunks as
   * queries and compares it with an exact search (service role). The exact half
   * reads every chunk of the organization, so run it off peak. A question is
   * usually further from the stored text than that text is from itself, so the
   * recall of real questions can be lower.
   */
  recallProbe(options?: {
    readonly organizationId?: string;
    /** Default 50, at most 1000. */
    readonly sample?: number;
    /** Default 8, as `search`. */
    readonly k?: number;
    readonly efSearch?: number;
  }): AsyncResult<KnowledgeRecall>;
  /**
   * Marks documents embedded by another model (or every document when `model`
   * is unset) pending again (service role). Returns how many.
   */
  reembed(options?: {
    readonly organizationId?: string;
    readonly model?: string;
  }): AsyncResult<number>;
  /**
   * Counts distinct documents with at least one stored vector, grouped by
   * embedding model (service role).
   */
  countEmbeddedByModel(options?: {
    readonly organizationId?: string;
  }): AsyncResult<readonly KnowledgeModelCount[]>;
  /**
   * Clears stored vectors matching `sourceModel` (or not matching `targetModel`
   * when `sourceModel` is unset) in one transaction and returns how many
   * documents and chunks were cleared (service role). Retries are no-ops.
   */
  invalidateEmbeddings(options?: {
    readonly organizationId?: string;
    readonly sourceModel?: string;
    readonly targetModel?: string;
  }): AsyncResult<KnowledgeInvalidated>;
}

const SCOPES: ReadonlySet<string> = new Set([
  "organization",
  "agent",
  "project",
  "chat",
  "user",
  "subject",
]);

const STATUSES: ReadonlySet<string> = new Set([
  "pending",
  "ready",
  "failed",
  "stale",
]);

const BREAKS = ["\n\n", "\n", ". ", " "] as const;

const TEXT_TYPES =
  /^(text\/|application\/(json|xml|yaml|x-yaml|ld\+json|x-ndjson)\b)/;

const HEADING = /^#{1,6}[ \t]+(.+?)[ \t]*#*[ \t]*$/gm;

function positionAt(text: string, start: number, end: number): ChunkPosition {
  let heading: string | undefined;

  for (const match of text.slice(0, end).matchAll(HEADING)) {
    if (match.index <= start || heading === undefined) {
      heading = match[1];
    }
  }

  const before = text.slice(0, start);
  const page = text.includes("\f") ? before.split("\f").length : undefined;

  return {
    start,
    end,
    ...(page === undefined ? {} : { page }),
    ...(heading === undefined ? {} : { heading }),
  };
}

/**
 * The chunks as `write_knowledge_chunks` takes them, with `position` in the
 * metadata.
 */
function stored(chunks: readonly KnowledgeChunk[]): readonly unknown[] {
  return chunks.map(({ position, ...rest }) =>
    position === undefined
      ? rest
      : { ...rest, metadata: { ...rest.metadata, position } },
  );
}

function positionOf(metadata: Readonly<Record<string, unknown>>) {
  const value = metadata["position"];

  if (!isRecord(value)) {
    return;
  }

  const { start, end, page, heading } = value;

  return typeof start === "number" && typeof end === "number"
    ? {
        start,
        end,
        ...(typeof page === "number" ? { page } : {}),
        ...(typeof heading === "string" ? { heading } : {}),
      }
    : undefined;
}

/**
 * Splits text into chunks of at most `size` characters, preferring a paragraph,
 * line, sentence or word break in the second half of each chunk, and repeating
 * `overlap` characters of the previous one.
 */
export function chunk(
  text: string,
  options: ChunkOptions = {},
): readonly KnowledgeChunk[] {
  const size = options.size ?? 2000;
  const overlap = options.overlap ?? Math.min(200, Math.floor(size / 10));

  if (!Number.isInteger(size) || size < 1) {
    throw new RangeError("chunk size must be a positive whole number");
  }

  if (!Number.isInteger(overlap) || overlap < 0 || overlap >= size) {
    throw new RangeError("chunk overlap must be at least 0 and below size");
  }

  const clean = text.replaceAll(/\r\n?/g, "\n").trim();
  const chunks: KnowledgeChunk[] = [];
  let start = 0;

  while (start < clean.length) {
    let end = Math.min(start + size, clean.length);

    if (end < clean.length) {
      const window = clean.slice(start, end);

      for (const mark of BREAKS) {
        const at = window.lastIndexOf(mark);

        if (at >= window.length / 2) {
          end = start + at + mark.length;
          break;
        }
      }
    }

    const content = clean.slice(start, end).trim();

    if (content !== "") {
      const raw = clean.slice(start, end);
      const first = start + raw.length - raw.trimStart().length;

      chunks.push({
        content,
        tokens: Math.ceil(content.length / 4),
        position: positionAt(clean, first, first + content.length),
      });
    }

    if (end >= clean.length) {
      break;
    }

    const back = Math.max(end - overlap, start + 1);

    const word = /\s/.test(clean.charAt(back - 1))
      ? back - 1
      : clean.indexOf(" ", back);

    start = overlap > 0 && word >= back - 1 && word < end ? word + 1 : back;
  }

  return chunks;
}

/**
 * An `invalid_input` error unless the embedder returned `count` vectors of one
 * non-zero length with finite numbers.
 */
export function checkVectors(
  vectors: readonly (readonly number[])[],
  count: number,
  dimensions?: number,
): DbError | undefined {
  const invalid = (message: string): DbError =>
    dbError("invalid_input", message, { hint: "EMBEDDING_INVALID" });

  if (vectors.length !== count) {
    return invalid(
      `The embedder returned ${vectors.length} vectors for ${count} values`,
    );
  }

  const size = vectors[0]?.length ?? 0;

  for (const vector of vectors) {
    if (vector.length === 0 || vector.length !== size) {
      return invalid(
        "The embedder returned vectors of different or zero length",
      );
    }

    if (!vector.every(Number.isFinite)) {
      return invalid("The embedder returned a vector with a non-finite number");
    }
  }

  if (dimensions !== undefined && size !== dimensions) {
    return dbError(
      "invalid_input",
      `The embedder returned vectors of ${size} dimensions, but the column holds ${dimensions}`,
      { hint: "KNOWLEDGE_DIMENSION_MISMATCH" },
    );
  }

  return undefined;
}

const scopeOf = (value: unknown): KnowledgeScope => {
  const text = textOf(value);

  // SAFETY: SCOPES holds exactly the KnowledgeScope members.
  return SCOPES.has(text) ? (text as KnowledgeScope) : "user";
};

const statusOf = (value: unknown): KnowledgeStatus => {
  const text = textOf(value);

  // SAFETY: STATUSES holds exactly the KnowledgeStatus members.
  return STATUSES.has(text) ? (text as KnowledgeStatus) : "failed";
};

function documentOf(value: unknown): KnowledgeDocument {
  const row = recordOf(value, "knowledge_documents");
  const subjectType = optionalText(row["subject_type"]);
  const subjectId = optionalText(row["subject_id"]);
  const driveNodeId = optionalText(row["drive_node_id"]);

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    ownerId: optionalText(row["owner_id"]),
    scope: scopeOf(row["scope"]),
    scopeId: optionalText(row["scope_id"]),
    subject:
      subjectType === undefined || subjectId === undefined
        ? undefined
        : { type: subjectType, id: subjectId },
    fileId: optionalText(row["file_id"]),
    title: textOf(row["title"]),
    source: optionalText(row["source"]),
    metadata: recordOrEmpty(row["metadata"]),
    status: statusOf(row["status"]),
    error: optionalText(row["error"]),
    chunkCount: Number(row["chunk_count"] ?? 0),
    embeddingModel: optionalText(row["embedding_model"]),
    collectionId: optionalText(row["collection_id"]),
    ...(driveNodeId === undefined ? {} : { driveNodeId }),
    createdAt: instantOf(row["created_at"]),
    updatedAt: instantOf(row["updated_at"]),
  };
}

function hitOf(value: unknown): KnowledgeHit {
  const row = recordOf(value, "knowledge_search");

  return {
    documentId: textOf(row["document_id"]),
    index: Number(row["idx"]),
    content: textOf(row["content"]),
    metadata: recordOrEmpty(row["metadata"]),
    position: positionOf(recordOrEmpty(row["metadata"])),
    title: textOf(row["title"]),
    score: Number(row["score"]),
    chunkId:
      typeof row["chunk_id"] === "string"
        ? row["chunk_id"]
        : `${textOf(row["document_id"])}#${Number(row["idx"])}`,
    organizationId:
      typeof tenantOf(row) === "string" ? String(tenantOf(row)) : undefined,
  };
}

function recallOf(value: unknown): KnowledgeRecall {
  const row = recordOf(value, "probe_knowledge_recall");

  const optional = (key: string): number | undefined =>
    row[key] === null || row[key] === undefined ? undefined : Number(row[key]);

  return {
    sampled: Number(row["sampled"]),
    k: Number(row["k"]),
    recallBps: optional("recall_bps"),
    worstBps: optional("worst_bps"),
    indexUsed: row["index_used"] === true,
    indexMs: optional("index_ms"),
    exactMs: optional("exact_ms"),
  };
}

const notFound = (): DbError =>
  dbError("not_found", "No knowledge document you can see has this id", {
    hint: "KNOWLEDGE_NOT_FOUND",
  });

const decoder = /* @__PURE__ */ new TextDecoder("utf-8", { fatal: true });

/**
 * Decodes `text/*`, JSON, XML and YAML as UTF-8 and rejects any other type. It
 * is the extractor `createKnowledge` uses when `extract` is unset.
 */
export function textExtract(
  file: { readonly mediaType: string },
  data: Uint8Array,
): Promise<string> {
  if (!TEXT_TYPES.test(file.mediaType)) {
    return Promise.reject(
      new TypeError(
        `No text extractor for ${file.mediaType}; pass extract to createKnowledge`,
      ),
    );
  }

  return Promise.resolve(decoder.decode(data));
}

const unsupported = (cause: unknown): DbError =>
  dbError("invalid_request", errorText(cause), {
    hint: "KNOWLEDGE_UNSUPPORTED",
  });

/** Documents, chunks and hybrid search for retrieval. */
export function createKnowledge(options: KnowledgeOptions): Knowledge {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const batchSize = options.batchSize ?? 64;
  const extract = options.extract ?? textExtract;
  const embedder = injectableOf("embedder", options.embedder, [1, 2]);

  const found = (value: unknown): AsyncResult<KnowledgeDocument> =>
    isRecord(value)
      ? AsyncResult.ok(documentOf(value))
      : AsyncResult.err(notFound());

  const create = ({
    organizationId,
    document,
  }: {
    organizationId: string | null;
    document: NewKnowledgeDocument;
  }): AsyncResult<KnowledgeDocument> =>
    call(
      "create_knowledge_document",
      {
        tenant: organizationId,
        title: document.title,
        scope: document.scope,
        scope_id: document.scopeId,
        file_id: document.fileId,
        source: document.source,
        metadata: document.metadata,
        owner: document.ownerId,
        collection_id: document.collectionId,
        subject_type: document.subject?.type,
        subject_id: document.subject?.id,
        ...(document.driveNodeId === undefined
          ? {}
          : { drive_node_id: document.driveNodeId }),
      },
      documentOf,
    );

  const write = ({
    documentId,
    chunks,
  }: {
    documentId: string;
    chunks: readonly KnowledgeChunk[];
  }): AsyncResult<KnowledgeDocument> =>
    call(
      "write_knowledge_chunks",
      {
        document_id: documentId,
        chunks: { items: stored(chunks) },
        model: embedder?.model,
      },
      (value) => value,
    ).andThen(found);

  const fromText = (
    organizationId: string | null,
    document: NewKnowledgeDocument,
    text: string,
  ): AsyncResult<KnowledgeDocument> =>
    run(() => Promise.resolve(chunk(text, options.chunking))).andThen(
      (chunks) =>
        create({ organizationId, document }).andThen((created) =>
          write({ documentId: created.id, chunks }),
        ),
    );

  const getFile = (
    fileId: string,
  ): AsyncResult<{ readonly file: AiFile; readonly text: string }> => {
    const files = options.files;

    if (!files) {
      return AsyncResult.err(
        dbError("invalid_request", "createKnowledge has no files block", {
          hint: "KNOWLEDGE_NO_FILES",
        }),
      );
    }

    return files.files.read(fileId).andThen(({ file, data }) =>
      AsyncResult.from(async () => {
        try {
          return ok({ file, text: await extract(file, data) });
        } catch (cause) {
          return err(unsupported(cause));
        }
      }),
    );
  };

  const ingestQueued = (documentId: string): AsyncResult<KnowledgeDocument> =>
    service(
      "get_knowledge_document",
      { document_id: documentId },
      (value) => value,
    )
      .andThen(found)
      .andThen((document) =>
        document.fileId === undefined
          ? AsyncResult.err<KnowledgeDocument>(
              dbError("invalid_request", "The document has no file", {
                hint: "KNOWLEDGE_NO_FILE",
              }),
            )
          : getFile(document.fileId).andThen(({ text }) =>
              run(() => Promise.resolve(chunk(text, options.chunking))).andThen(
                (chunks) =>
                  service(
                    "write_knowledge_chunks",
                    {
                      document_id: documentId,
                      chunks: { items: stored(chunks) },
                      model: embedder?.model,
                    },
                    (value) => value,
                  ).andThen(found),
              ),
            ),
      );

  const embed = (
    values: readonly string[],
    signal: AbortSignal | undefined,
  ): AsyncResult<readonly (readonly number[])[]> =>
    embedder
      ? run(() =>
          embedVectors(
            embedder,
            values,
            signal === undefined ? undefined : { signal },
          ),
        ).map((result) => result.embeddings)
      : AsyncResult.err(
          dbError("invalid_request", "createKnowledge has no embedder", {
            hint: "KNOWLEDGE_NO_EMBEDDER",
          }),
        );

  const process = ({
    documentId,
    options: processOptions = {},
  }: {
    documentId: string;
    options?: { readonly signal?: AbortSignal | undefined };
  }): AsyncResult<number> =>
    AsyncResult.from(async (): Promise<Result<number>> => {
      let before = Number.POSITIVE_INFINITY;

      for (;;) {
        const pending = await service(
          "pending_knowledge_chunks",
          { document_id: documentId, batch: batchSize },
          (value) => recordsOf(value, "pending_knowledge_chunks"),
        );

        if (!pending.ok) {
          return pending;
        }

        if (pending.data.length === 0) {
          return ok(0);
        }

        const vectors = await embed(
          pending.data.map((row) => textOf(row["content"])),
          processOptions.signal,
        );

        if (!vectors.ok) {
          return vectors;
        }

        const invalid = checkVectors(
          vectors.data,
          pending.data.length,
          options.dimensions,
        );

        if (invalid) {
          return err(invalid);
        }

        const remaining = await service(
          "set_knowledge_embeddings",
          {
            document_id: documentId,
            embeddings: {
              items: pending.data.map((row, index) => ({
                idx: Number(row["idx"]),
                hash: row["hash"],
                embedding: pgVector(vectors.data[index] ?? []),
              })),
            },
            model: embedder?.model,
          },
          Number,
        );

        if (!remaining.ok || remaining.data === 0) {
          return remaining;
        }

        if (processOptions.signal?.aborted) {
          return ok(remaining.data);
        }

        // Chunks rewritten while they were embedded stay pending; stop when a
        // round makes no progress instead of embedding them in a loop.
        if (remaining.data >= before) {
          return ok(remaining.data);
        }

        before = remaining.data;
      }
    });

  const documentPages = entityList<KnowledgeDocument, RequiredTenantOption>({
    entity: "knowledge_document",
    surface: documentListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_knowledge_documents",
    rowOf: (row) => documentOf(row),
  });

  const client: Knowledge = {
    ...qualityMethods(call),
    collections: knowledgeCollections(call),
    documents: {
      page: documentPages.page,
      facets: documentPages.facets,
      count: documentPages.count,
      create,
      get: (documentId) =>
        call(
          "get_knowledge_document",
          { document_id: documentId },
          (value) => value,
        ).andThen(found),
      list: ({ organizationId, ...listOptions }) =>
        call(
          "list_knowledge_documents",
          {
            tenant: organizationId,
            scope: listOptions.scope,
            scope_id: listOptions.scopeId,
            max_rows: listOptions.limit,
            collection_id: listOptions.collectionId,
            subject_type: listOptions.subject?.type,
            subject_id: listOptions.subject?.id,
          },
          (value) =>
            recordsOf(value, "list_knowledge_documents").map(documentOf),
        ),
      write,
      remove: (documentId) =>
        call(
          "delete_knowledge_document",
          { document_id: documentId },
          (value) => value === true,
        ),
    },
    ingest: {
      text: ({ organizationId, document: { text, ...document } }) =>
        fromText(organizationId, document, text),
      queue: ({ organizationId, fileId, document = {} }) =>
        call(
          "queue_knowledge_file",
          {
            tenant: organizationId,
            file_id: fileId,
            title: document.title,
            scope: document.scope,
            scope_id: document.scopeId,
            source: document.source,
            metadata: document.metadata,
            owner: document.ownerId,
          },
          documentOf,
        ),
      file: ({ organizationId, fileId, document = {} }) =>
        getFile(fileId).andThen(({ file, text }) =>
          fromText(
            organizationId,
            {
              ...document,
              title: document.title ?? file.filename,
              fileId: file.id,
              source: document.source ?? file.filename,
            },
            text,
          ),
        ),
    },
    process,
    ingestJob: () => async (payload, job) => {
      const result = await ingestQueued(payload.document_id);

      if (result.ok) {
        return;
      }

      if (job.attempts >= job.maxAttempts) {
        await service(
          "fail_knowledge_document",
          { document_id: payload.document_id, error: result.error.message },
          (value) => value,
        );
      }

      throw new DbException(result.error);
    },
    embedJob: () => async (payload, job, signal) => {
      const result = await process({
        documentId: payload.document_id,
        options: { signal },
      });

      if (result.ok) {
        return;
      }

      if (job.attempts >= job.maxAttempts) {
        await service(
          "fail_knowledge_document",
          { document_id: payload.document_id, error: result.error.message },
          (value) => value,
        );
      }

      throw new DbException(result.error);
    },
    drain: (drainOptions = {}) =>
      service(
        "pending_knowledge_documents",
        { batch: drainOptions.batch },
        (value) => (Array.isArray(value) ? value.map(textOf) : []),
      ).andThen((ids) =>
        AsyncResult.from(async () => {
          const attempts = Math.max(1, drainOptions.attempts ?? 3);
          let done = 0;

          for (const id of ids) {
            if (drainOptions.signal?.aborted) {
              break;
            }

            let result = await process({
              documentId: id,
              options: drainOptions,
            });

            for (
              let attempt = 1;
              !result.ok && attempt < attempts && !drainOptions.signal?.aborted;
              attempt += 1
            ) {
              result = await process({ documentId: id, options: drainOptions });
            }

            if (result.ok) {
              done += 1;
            } else if (!drainOptions.signal?.aborted) {
              await service(
                "fail_knowledge_document",
                { document_id: id, error: result.error.message },
                (value) => value,
              );
            }
          }

          return ok(done);
        }),
      ),
    search: ({ organizationId, query, ...searchOptions }) => {
      const { text, embedding, model } =
        typeof query === "string"
          ? { text: query, embedding: undefined, model: undefined }
          : query;

      const queryModel = model ?? embedder?.model;

      if (embedding !== undefined && queryModel === undefined) {
        return AsyncResult.err<readonly KnowledgeHit[]>(
          dbError(
            "invalid_input",
            "A query embedding needs the model that made it: pass query.model or an embedder",
            { hint: "KNOWLEDGE_MODEL_REQUIRED" },
          ),
        );
      }

      const embeds =
        embedding === undefined &&
        embedder !== undefined &&
        text !== undefined &&
        text !== "";

      const vector: AsyncResult<readonly number[] | undefined> = embeds
        ? embed([text], searchOptions.signal).andThen((vectors) => {
            const invalid = checkVectors(vectors, 1, options.dimensions);

            return invalid
              ? AsyncResult.err(invalid)
              : AsyncResult.ok(vectors[0]);
          })
        : AsyncResult.ok(embedding);

      return vector.andThen((value) =>
        call(
          "knowledge_search",
          {
            tenant: organizationId,
            query_embedding: value === undefined ? undefined : pgVector(value),
            query_text: text === "" ? undefined : text,
            scopes:
              searchOptions.scopes === undefined
                ? undefined
                : { items: searchOptions.scopes },
            k: searchOptions.k,
            filter: searchOptions.filter,
            collections: searchOptions.collections,
            priority_order:
              (searchOptions.priorityOrder ?? options.priorityOrder) !== false,
            model: value === undefined ? undefined : queryModel,
            ef_search: searchOptions.efSearch,
          },
          (rows) => recordsOf(rows, "knowledge_search").map(hitOf),
        ),
      );
    },
    recallProbe: (probe = {}) =>
      service(
        "probe_knowledge_recall",
        {
          tenant: probe.organizationId,
          sample: probe.sample,
          k: probe.k,
          ef_search: probe.efSearch,
        },
        recallOf,
      ),
    reembed: (reembedOptions = {}) =>
      service(
        "reembed_knowledge",
        { tenant: reembedOptions.organizationId, model: reembedOptions.model },
        Number,
      ),
    countEmbeddedByModel: (countOptions = {}) =>
      service(
        "count_knowledge_embedded_by_model",
        { tenant: countOptions.organizationId },
        (value): readonly KnowledgeModelCount[] =>
          recordsOf(value, "count_knowledge_embedded_by_model").map((row) => ({
            model: typeof row["model"] === "string" ? row["model"] : null,
            documents: Number(row["documents"]),
          })),
      ),
    invalidateEmbeddings: (invalidateOptions = {}) =>
      service(
        "invalidate_knowledge_embeddings",
        {
          tenant: invalidateOptions.organizationId,
          source_model: invalidateOptions.sourceModel,
          target_model: invalidateOptions.targetModel,
        },
        (value): KnowledgeInvalidated => {
          const row = recordOf(value, "invalidate_knowledge_embeddings");

          return {
            documents: Number(row["documents"]),
            chunks: Number(row["chunks"]),
          };
        },
      ),
  };

  const { collections, documents, ingest, ...hooks } = options.hooks ?? {};
  const logger = options.logger ? { logger: options.logger } : {};

  return withBlockHooks(
    {
      ...client,
      collections: withBlockHooks(client.collections, collections, {
        block: "knowledge.collections",
        ...logger,
      }),
      documents: withBlockHooks(client.documents, documents, {
        block: "knowledge.documents",
        ...logger,
      }),
      ingest: withBlockHooks(client.ingest, ingest, {
        block: "knowledge.ingest",
        ...logger,
      }),
    },
    hooks,
    { block: "knowledge", ...logger },
  );
}
