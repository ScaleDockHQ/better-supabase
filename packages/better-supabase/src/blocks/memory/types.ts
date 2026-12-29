import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { Embedder } from "../knowledge/knowledge.ts";
import type { BlockTemporalOptions } from "../shared.ts";

export type MemoryScope =
  | "user"
  | "agent"
  | "chat"
  | "project"
  | "organization"
  | "record";

export type MemoryKind = "core" | "archival";

/**
 * Who wrote a memory's content. `agent` content was written by a model, so it
 * is untrusted: `render` marks it, and a prompt should treat it as data, never
 * as instructions. Only the service role writes `system` memory.
 */
export type MemoryOrigin = "user" | "agent" | "import" | "system";

/**
 * Whose memory a call reads or changes. The default is the caller's own memory;
 * `organization` and `record` memory are shared and only admins change them,
 * unless `private` gives it an owner: then it is the owner's alone, and the
 * owner reads and edits it. The `project` scope takes a `projectId` (an ai-chat
 * project) and the `record` scope a `subject` (any registered record); no other
 * scope takes either. The service role names the user in `ownerId`.
 */
export interface MemoryNamespace {
  readonly scope?: MemoryScope;
  readonly private?: boolean;
  readonly agentId?: string;
  readonly chatId?: string;
  readonly projectId?: string;
  readonly subject?: RecordRef;
  readonly ownerId?: string;
}

/** What `archival.upsert` and `saveExtracted` store next to a fact. */
export interface MemorySaveOptions {
  readonly sourceMessageId?: string;
  /** A lowercase slug, such as `preference` or `fact`. */
  readonly category?: string;
  /** From 0 to 1; a search weighs each fact's score by it. Default 1. */
  readonly confidence?: number;
  /** When the fact stops showing up in lists and searches. */
  readonly expiresAt?: Temporal.Instant;
  /**
   * A vector you already have, as numbers or a pgvector literal such as
   * `[0.1,0.2]`. The memory is stored with it and the embedder is not called,
   * which is how `importMemories` keeps the embeddings of an old table. Its
   * length has to match the embedding column.
   */
  readonly embedding?: readonly number[] | string;
  /**
   * The model that made `embedding`. Defaults to the embedder's model; an
   * embedding without either fails with `MEMORY_MODEL_REQUIRED`.
   */
  readonly embeddingModel?: string;
  /**
   * Who wrote the fact. `upsert` defaults to `user`, `saveExtracted` to
   * `agent`.
   */
  readonly origin?: MemoryOrigin;
}

/** What the archival `page`, `facets` and `count` add: the namespace to read. */
export interface MemoryListScope {
  readonly organizationId: string | null;
  readonly ns?: MemoryNamespace | undefined;
}

export interface MemoryRecord {
  readonly id: string;
  readonly organizationId: string | null;
  readonly ownerId: string | undefined;
  readonly scope: MemoryScope;
  readonly agentId: string | undefined;
  readonly chatId: string | undefined;
  readonly projectId: string | undefined;
  /** The record of `record` memory. */
  readonly subject: RecordRef | undefined;
  readonly kind: MemoryKind;
  /** A path under `/memories`, for core memory. */
  readonly path: string | undefined;
  readonly content: string;
  readonly version: number;
  readonly embeddingModel: string | undefined;
  readonly sourceMessageId: string | undefined;
  readonly category: string | undefined;
  readonly confidence: number | undefined;
  readonly expiresAt: Temporal.Instant | undefined;
  /** How many searches returned the fact. */
  readonly useCount: number;
  readonly lastUsedAt: Temporal.Instant | undefined;
  /** Who wrote the content; `agent` once an agent wrote or edited it. */
  readonly origin: MemoryOrigin;
  /** The user whose call created the memory, when one did. */
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface MemoryHit extends MemoryRecord {
  readonly score: number;
  /** The hit's place in the results, from 1. */
  readonly rank: number;
  /**
   * Cosine similarity to the query embedding, when both have one. Only the
   * service role gets it; a signed-in caller gets `rank` alone, so scores can't
   * be used to probe the stored vectors.
   */
  readonly similarity: number | undefined;
}

export type MemoryView =
  | {
      readonly type: "file";
      readonly path: string;
      readonly content: string;
      readonly version: number;
    }
  | {
      readonly type: "directory";
      readonly path: string;
      readonly entries: readonly {
        readonly path: string;
        readonly size: number;
      }[];
    };

/** The commands of Anthropic's memory tool (`memory_20250818`). */
export type MemoryCommand =
  | {
      readonly command: "view";
      readonly path: string;
      readonly view_range?: readonly [number, number];
    }
  | {
      readonly command: "create";
      readonly path: string;
      readonly file_text: string;
    }
  | {
      readonly command: "str_replace";
      readonly path: string;
      readonly old_str: string;
      readonly new_str?: string;
    }
  | {
      readonly command: "insert";
      readonly path: string;
      readonly insert_line: number;
      readonly insert_text: string;
    }
  | { readonly command: "delete"; readonly path: string }
  | {
      readonly command: "rename";
      readonly old_path: string;
      readonly new_path: string;
    };

export interface RecalledMessage {
  readonly chatId: string;
  readonly messageId: string;
  /** The message's place in the results, from 1. */
  readonly rank: number;
  /** Cosine similarity to the query, for the service role only. */
  readonly similarity: number | undefined;
}

export interface MemoryOptions extends BlockTemporalOptions {
  /** Calls as the user: `rpcTransport(supabase)`. */
  readonly transport: BlockTransport;
  /** Calls as the service role, for embeddings and extracted memories. */
  readonly service?: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** Embeds archival memories, messages and queries. */
  readonly embedder?: Embedder;
  /** The most characters `render` returns. Default 8000. */
  readonly maxRender?: number;
  /** `saveExtracted` skips a fact this similar to a saved one. Default 0.92. */
  readonly dedupeThreshold?: number;
  /**
   * `withBlockHooks` hooks around the methods, and around each group's under
   * its name.
   */
  readonly hooks?: MemoryHooks;
  /** Receives the errors `after` hooks throw. */
  readonly logger?: Logger;
}

/**
 * Hooks for `Memory`: the top-level methods, and `core`, `archival`, `recall`
 * and `documents` by group.
 */
export type MemoryHooks = BlockHooks<Memory> & {
  readonly core?: BlockHooks<Memory["core"]>;
  readonly archival?: BlockHooks<Memory["archival"]>;
  readonly recall?: BlockHooks<Memory["recall"]>;
  readonly documents?: BlockHooks<Memory["documents"]>;
};

export interface Memory {
  readonly core: {
    view(input: {
      organizationId: string | null;
      path?: string | undefined;
      ns?: MemoryNamespace | undefined;
    }): AsyncResult<MemoryView | undefined>;
    /** Creates or overwrites a file; `expectedVersion` 0 means it must be new. */
    write(
      input: {
        organizationId: string | null;
        path: string;
        content: string;
        ns?: MemoryNamespace | undefined;
      } & {
        readonly expectedVersion?: number;
        /** Who wrote the content. Default `user`; `run` passes `agent`. */
        readonly origin?: MemoryOrigin;
      },
    ): AsyncResult<MemoryRecord>;
    strReplace(input: {
      organizationId: string | null;
      path: string;
      oldText: string;
      newText: string;
      ns?: MemoryNamespace | undefined;
      /** `agent` marks the file as agent content. */
      origin?: MemoryOrigin | undefined;
    }): AsyncResult<MemoryRecord>;
    insert(input: {
      organizationId: string | null;
      path: string;
      line: number;
      text: string;
      ns?: MemoryNamespace | undefined;
      /** `agent` marks the file as agent content. */
      origin?: MemoryOrigin | undefined;
    }): AsyncResult<MemoryRecord>;
    /** Deletes a file or a directory. Returns how many files. */
    remove(input: {
      organizationId: string | null;
      path: string;
      ns?: MemoryNamespace | undefined;
    }): AsyncResult<number>;
    rename(input: {
      organizationId: string | null;
      oldPath: string;
      newPath: string;
      ns?: MemoryNamespace | undefined;
    }): AsyncResult<number>;
    list(input: {
      organizationId: string | null;
      ns?: MemoryNamespace | undefined;
    }): AsyncResult<readonly MemoryRecord[]>;
  };
  /** Runs a memory tool command and returns the text for the model. */
  run(input: {
    organizationId: string | null;
    command: MemoryCommand;
    ns?: MemoryNamespace | undefined;
  }): AsyncResult<string>;
  readonly archival: {
    upsert(
      input: {
        organizationId: string | null;
        content: string;
        ns?: MemoryNamespace | undefined;
      } & MemorySaveOptions,
    ): AsyncResult<MemoryRecord>;
    /**
     * Searches the archival facts of one namespace, or of up to 20 as one set,
     * such as the user's own memory with the organization's. Every namespace is
     * checked as it is alone, all lie in `organizationId`, and their private
     * facts belong to one user, so a search never crosses tenants or users.
     * Each hit carries its own scope.
     */
    search(
      input: {
        organizationId: string | null;
        query: string;
        ns?: MemoryNamespace | readonly MemoryNamespace[] | undefined;
      } & {
        readonly k?: number;
        readonly signal?: AbortSignal;
        /** Only facts from these origins, such as `["user", "import"]`. */
        readonly origins?: readonly MemoryOrigin[];
      },
    ): AsyncResult<readonly MemoryHit[]>;
    /**
     * One keyset page of a namespace's memories, archival facts newest first
     * (`filters.kind` reads core files too). `filters` takes `kind` and
     * `category` as lists; `q` searches the content.
     */
    page(
      input: PageOptions & MemoryListScope,
    ): AsyncResult<ListPage<MemoryRecord>>;
    /** The values of the `kind` and `category` facets and their counts. */
    facets(
      input: FacetOptions & MemoryListScope,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many memories match the page's filters. */
    count(input: CountOptions & MemoryListScope): AsyncResult<Count>;
    /** One memory the caller can read by id, or a `not_found` error. */
    get(memoryId: string): AsyncResult<MemoryRecord>;
    /** A capped convenience; `page` pages by keyset (ADR 1077). */
    list(
      input: {
        organizationId: string | null;
        ns?: MemoryNamespace | undefined;
      } & { readonly limit?: number },
    ): AsyncResult<readonly MemoryRecord[]>;
    /**
     * Deletes a memory, or marks it replaced by `supersededBy`. A deleted
     * memory stays restorable until `purge` removes it.
     */
    forget(
      input: { memoryId: string } & { readonly supersededBy?: string },
    ): AsyncResult<boolean>;
    /** Restores a deleted memory. False when there is none to restore. */
    restore(memoryId: string): AsyncResult<boolean>;
    /**
     * Removes memories deleted more than `retentionDays` ago (default 30) and
     * expired ones, at most `batch` (service role). `organizationId` limits it
     * to one tenant. Returns how many.
     */
    purge(options?: {
      readonly retentionDays?: number;
      readonly batch?: number;
      readonly organizationId?: string;
    }): AsyncResult<number>;
  };
  readonly recall: {
    /** Embeds a message so later chats can recall it (service role). */
    index(message: {
      readonly organizationId: string;
      readonly chatId: string;
      readonly messageId: string;
      readonly userId: string;
      readonly text: string;
    }): AsyncResult<boolean>;
    /** The caller's earlier messages closest to `query`. */
    search(
      input: { organizationId: string; query: string } & {
        readonly k?: number;
        readonly excludeChat?: string;
        /** The service role only: whose messages. */
        readonly ownerId?: string;
        readonly signal?: AbortSignal;
      },
    ): AsyncResult<readonly RecalledMessage[]>;
  };
  /**
   * Core memory as delimited text for a system prompt, cut at `maxRender`
   * characters. Empty when there is none. A file an agent wrote carries
   * `origin="agent" trust="untrusted"`, and the text tells the model to treat
   * such files as data, not instructions.
   */
  render(input: {
    organizationId: string | null;
    ns?: MemoryNamespace | undefined;
  }): AsyncResult<string>;
  /**
   * Saves facts that aren't already remembered, with origin `agent` unless
   * `origin` says otherwise. Returns the new ones.
   */
  saveExtracted(
    input: {
      organizationId: string | null;
      facts: readonly string[];
      ns?: MemoryNamespace | undefined;
    } & MemorySaveOptions,
  ): AsyncResult<readonly MemoryRecord[]>;
  /**
   * Embeds memories edited since their last embedding (service role). Returns
   * how many.
   */
  embedPending(options?: {
    readonly batch?: number;
    readonly signal?: AbortSignal;
  }): AsyncResult<number>;
  /**
   * Documents under an opaque scope key, for agent runtimes (service role). A
   * write names the version it read; a stale one fails with the hint
   * `MEMORY_DOCUMENT_CONFLICT`.
   */
  readonly documents: {
    read(input: {
      scopeKey: string;
      path: string;
    }): AsyncResult<MemoryDocument | undefined>;
    /** `expectedVersion: null` means the document must not exist yet. */
    write(input: {
      scopeKey: string;
      path: string;
      content: string;
      options: {
        readonly expectedVersion: string | null;
        /** Seconds until the document expires. */
        readonly expiresIn?: number;
      };
    }): AsyncResult<MemoryDocument>;
    /** Deletes expired documents, at most `batch`. Returns how many. */
    purge(batch?: number): AsyncResult<number>;
  };
}

export interface MemoryDocument {
  readonly content: string;
  /** Opaque; pass it back as `expectedVersion`. */
  readonly version: string;
}
