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
import type {
  ChunkOptions,
  ChunkPosition,
  KnowledgeChunk,
} from "./chunking.ts";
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
import { chunk } from "./chunking.ts";
import { knowledgeCollections } from "./collections.ts";
import { documentListSurface } from "./lists.ts";
import { qualityMethods } from "./quality.ts";

/** What a version 2 embedder returns: the vectors and what they cost. */
export interface EmbedResult {
  readonly embeddings: readonly (readonly number[])[];
  /** The tokens the provider counted, when it reports them. */
  readonly usage?: { readonly tokens: number };
}

/**
 * Turns texts into vectors. `model` is stored with each document, so a document
 * embedded by another model can be found and embedded again.
 */
export interface Embedder {
  readonly apiVersion: 2;
  /** The name stored with each document and embedding. */
  readonly model: string;
  embed(
    values: readonly string[],
    options?: { readonly signal?: AbortSignal },
  ): Promise<EmbedResult>;
}

/** Embeds `values` with `embedder` and returns `{ embeddings, usage }`. */
export async function embedVectors(
  embedder: Embedder,
  values: readonly string[],
  options?: { readonly signal?: AbortSignal },
): Promise<EmbedResult> {
  return embedder.embed(values, options);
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

/** A chunk next to a hit in its document. */
export interface KnowledgeNeighbour {
  readonly index: number;
  readonly chunkId: string;
  readonly content: string;
}

export interface KnowledgeHit {
  readonly documentId: string;
  readonly index: number;
  readonly content: string;
  /** The chunk's contextual prefix, when it was written with one. */
  readonly context: string | undefined;
  /** The text search configuration the chunk is indexed in. */
  readonly language: string | undefined;
  readonly metadata: Readonly<Record<string, unknown>>;
  /** Where the chunk sits in the document, when it was ingested with a position. */
  readonly position?: ChunkPosition | undefined;
  readonly title: string;
  /** The document's source, such as a filename or a URL. */
  readonly source: string | undefined;
  /** The document's collection; none for a document outside any. */
  readonly collectionId: string | undefined;
  /**
   * What the hits are ordered by; higher is better. The fused reciprocal rank,
   * or with `textWeight` the similarity plus the weighted share of the query's
   * terms the chunk holds.
   */
  readonly score: number;
  /**
   * The cosine similarity of the chunk to the query embedding, from -1 to 1.
   * None for a text-only search and for a chunk without a vector of the query's
   * model.
   */
  readonly similarity: number | undefined;
  /**
   * The chunks around the hit in its document, in order, when the search asked
   * for `neighbours`.
   */
  readonly neighbours?: readonly KnowledgeNeighbour[];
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
   * Who the answer is for: one audience or several, such as `"internal"` or
   * `["internal", "customer"]`. Only collections with one of these audiences
   * are read, for every caller, the service role included. A document outside
   * any collection counts as `internal`. A search without an audience fails
   * with `KNOWLEDGE_AUDIENCE_REQUIRED`.
   */
  readonly audience: string | readonly string[];
  /**
   * Drops the hits whose similarity to the query embedding is known and below
   * this value. The right floor depends on the embedding model, so measure it
   * on questions with and without an answer.
   */
  readonly minSimilarity?: number;
  /**
   * Adds to each hit the chunks up to this many places before and after it in
   * its document, at most 5 each way.
   */
  readonly neighbours?: number;
  /**
   * Fuses scores instead of ranks when the search has a query embedding: the
   * score is the similarity plus this weight (0 to 1) times the share of the
   * query's terms the chunk holds. Unset, the two rankings are fused by
   * reciprocal rank, where the best text hit can pass a closer vector hit.
   */
  readonly textWeight?: number;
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

export interface PrepareChunksInput {
  readonly document: KnowledgeDocument;
  /** The text the chunks were cut from. */
  readonly text: string;
  readonly chunks: readonly KnowledgeChunk[];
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
  /**
   * Runs over a document's chunks before `ingest.text`, `ingest.file` and
   * `ingestJob()` write them, and returns the chunks to store. Use it to give
   * each chunk a `context` (`headingContext` does) or a `language`.
   */
  readonly prepareChunks?: (
    input: PrepareChunksInput,
  ) => readonly KnowledgeChunk[] | Promise<readonly KnowledgeChunk[]>;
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

const TEXT_TYPES =
  /^(text\/|application\/(json|xml|yaml|x-yaml|ld\+json|x-ndjson)\b)/;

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
 * A `prepareChunks` function that gives each chunk the document's title and the
 * nearest heading above it as its `context`, such as `Handbook > Leave`. A
 * chunk that has a context keeps it.
 */
export function headingContext(
  input: PrepareChunksInput,
): readonly KnowledgeChunk[] {
  return input.chunks.map((item) => {
    if (item.context !== undefined) {
      return item;
    }

    const heading = item.position?.heading;
    const { title } = input.document;

    return {
      ...item,
      context:
        heading === undefined || heading === title
          ? title
          : `${title} > ${heading}`,
    };
  });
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
    context: optionalText(row["context"]),
    language: optionalText(row["language"]),
    metadata: recordOrEmpty(row["metadata"]),
    position: positionOf(recordOrEmpty(row["metadata"])),
    title: textOf(row["title"]),
    source: optionalText(row["source"]),
    collectionId: optionalText(row["collection_id"]),
    score: Number(row["score"]),
    similarity:
      typeof row["similarity"] === "number" ? row["similarity"] : undefined,
    ...(Array.isArray(row["neighbours"])
      ? {
          neighbours: recordsOf(row["neighbours"], "knowledge_search").map(
            (neighbour): KnowledgeNeighbour => ({
              index: Number(neighbour["idx"]),
              chunkId: textOf(neighbour["chunk_id"]),
              content: textOf(neighbour["content"]),
            }),
          ),
        }
      : {}),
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

// A caller outside TypeScript can leave the audience out, so the value is
// read as unknown and anything but a name or a list of names is no audience.
const audiencesOf = (value: unknown): readonly string[] => {
  if (typeof value === "string") {
    return [value];
  }

  return Array.isArray(value)
    ? value.filter((item: unknown): item is string => typeof item === "string")
    : [];
};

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
  const embedder = injectableOf("embedder", options.embedder, [2]);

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

  const prepared = (
    document: KnowledgeDocument,
    text: string,
    chunks: readonly KnowledgeChunk[],
  ): AsyncResult<readonly KnowledgeChunk[]> => {
    const prepare = options.prepareChunks;

    return prepare === undefined
      ? AsyncResult.ok(chunks)
      : run(() => Promise.resolve(prepare({ document, text, chunks })));
  };

  const fromText = (
    organizationId: string | null,
    document: NewKnowledgeDocument,
    text: string,
  ): AsyncResult<KnowledgeDocument> =>
    run(() => Promise.resolve(chunk(text, options.chunking))).andThen(
      (chunks) =>
        create({ organizationId, document }).andThen((created) =>
          prepared(created, text, chunks).andThen((ready) =>
            write({ documentId: created.id, chunks: ready }),
          ),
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
              run(() => Promise.resolve(chunk(text, options.chunking)))
                .andThen((chunks) => prepared(document, text, chunks))
                .andThen((chunks) =>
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

      const audiences = audiencesOf(searchOptions.audience);

      if (audiences.length === 0) {
        return AsyncResult.err<readonly KnowledgeHit[]>(
          dbError(
            "invalid_input",
            "A knowledge search names the audiences it answers for: pass audience",
            { hint: "KNOWLEDGE_AUDIENCE_REQUIRED" },
          ),
        );
      }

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
            audiences,
            min_similarity: searchOptions.minSimilarity,
            neighbours: searchOptions.neighbours,
            text_weight: searchOptions.textWeight,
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
