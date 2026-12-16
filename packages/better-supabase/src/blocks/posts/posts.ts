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
import type { AiOrigin, AiOriginInput, AiOriginUpdate } from "../ai-origin.ts";
import type { BlockOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { aiOriginOf } from "../ai-origin.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { boardListSurface, postListSurface } from "./lists.ts";

const BOARD_KINDS = ["forum", "feedback"] as const;

const POST_STATUSES = [
  "open",
  "under_review",
  "planned",
  "in_progress",
  "done",
  "closed",
] as const;

const MODERATION = ["visible", "pending", "hidden", "removed"] as const;

/**
 * A forum board holds discussions; a feedback board holds ideas members vote
 * on.
 */
export type PostBoardKind = (typeof BOARD_KINDS)[number];

/** Where a post stands, from a feedback board's point of view. */
export type PostStatus = (typeof POST_STATUSES)[number];

/** The post's moderation item status. Only visible posts show to everyone. */
export type PostModeration = (typeof MODERATION)[number];

export interface PostBoard {
  readonly id: string;
  readonly organizationId: string;
  readonly key: string;
  readonly name: string;
  readonly description?: string;
  readonly kind: PostBoardKind;
  readonly archivedAt?: Temporal.Instant;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface PostBoardInput {
  /** Leave out to create a board. */
  readonly id?: string;
  /** Lowercase letters, digits, dashes and underscores; fixed once created. */
  readonly key?: string;
  readonly name?: string;
  readonly description?: string | null;
  readonly kind?: PostBoardKind;
  readonly archived?: boolean;
}

export interface PostVotes {
  /** Up votes minus down votes. */
  readonly score: number;
  readonly up: number;
  readonly down: number;
  /** The caller's vote: 1, -1 or 0. */
  readonly vote: number;
}

/** A post. `F` types the extra columns the `fields` schema describes. */
export interface Post<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly boardId: string;
  readonly authorId?: string;
  /** True when the caller wrote it. */
  readonly mine: boolean;
  readonly title: string;
  readonly body: string;
  readonly status: PostStatus;
  readonly moderation: PostModeration;
  readonly pinnedAt?: Temporal.Instant;
  readonly lockedAt?: Temporal.Instant;
  /** Set while the post is archived. */
  readonly archivedAt?: Temporal.Instant;
  /** The post this one was merged into as a duplicate. */
  readonly mergedIntoId?: string;
  readonly replyCount: number;
  readonly lastActivityAt: Temporal.Instant;
  /** Set when a model wrote the text. */
  readonly aiOrigin?: AiOrigin;
  readonly votes: PostVotes;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface PostInput<F extends object = Record<never, never>> {
  readonly title: string;
  readonly body?: string;
  /** Marks the text as written by a model. */
  readonly aiOrigin?: AiOriginInput | null;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

/**
 * What `update` changes; keys left out keep their value. `aiOrigin: null` takes
 * the marker of generated text away, and new text drops its review.
 */
export type PostUpdate<F extends object = Record<never, never>> = Partial<
  Omit<PostInput<F>, "aiOrigin">
> & { readonly aiOrigin?: AiOriginUpdate | null };

/** What `setState` changes; moderators only. */
export interface PostStateInput {
  readonly status?: PostStatus;
  readonly pinned?: boolean;
  readonly locked?: boolean;
}

export interface PostsFilter {
  readonly boardId?: string;
  readonly status?: PostStatus;
  readonly authorId?: string;
  /** Active (pinned, then latest activity; the default), new or top. */
  readonly sort?: "active" | "new" | "top";
  /** Include posts merged into others. */
  readonly merged?: boolean;
  /**
   * Archived posts are hidden unless this is set; `true` lists only the
   * archived ones.
   */
  readonly archived?: boolean;
  /** 1 to 200. Default 50. */
  readonly limit?: number;
  /**
   * The id of the last post of the previous page: the page continues strictly
   * after it in the same `sort` (keyset paging, there is no offset).
   */
  readonly after?: string;
}

export interface Posts<F extends object = Record<never, never>> {
  /** Creates or changes a board; needs `posts.manage`. */
  saveBoard(input: PostBoardInput): AsyncResult<PostBoard>;
  /** One keyset page of the tenant's boards by name. */
  boardPage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<PostBoard>>;
  /** The values of the `kind` facet and how many boards hold each. */
  boardFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many boards match the page's filters. */
  boardCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /**
   * Writes a post on a board. It shows at once, or waits for a moderator when
   * `options.moderation` is "pre". Banned members can't post.
   */
  create(input: { boardId: string; input: PostInput<F> }): AsyncResult<Post<F>>;
  /** Changes the caller's own post, or any post for a moderator. */
  update(input: { postId: string; input: PostUpdate<F> }): AsyncResult<Post<F>>;
  /**
   * Archives a post: it leaves `list` unless `archived` is set and takes no new
   * votes or replies. Its author or a moderator; records `post.archived`.
   */
  archive(postId: string): AsyncResult<Post<F>>;
  /** Brings an archived post back; records `post.restored`. */
  restore(postId: string): AsyncResult<Post<F>>;
  /**
   * Removes a post for good, with its votes. `permissions.purge` gates it when
   * set; otherwise its author or a moderator. Records `post.purged`.
   */
  purge(postId: string): AsyncResult<Post<F>>;
  /** One post by id, or a `not_found` error. */
  getPost(postId: string): AsyncResult<Post<F>>;
  /** A capped convenience; `page` pages by keyset (ADR 1077). */
  list(filter?: PostsFilter): AsyncResult<readonly Post<F>[]>;
  /**
   * One keyset page of the tenant's posts. `sort` is `active` (default), `new`
   * or `top`; `filters` takes `boardId`, `status` and `authorId` as lists, and
   * `merged` and `archived` as flags.
   */
  page(options?: PageOptions & TenantOption): AsyncResult<ListPage<Post<F>>>;
  /** The values of the `status` or `boardId` facet and how many posts hold each. */
  facets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many posts match the page's filters. */
  count(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** Sets the status, pin or lock of a post; needs `posts.moderate`. */
  setState(input: {
    postId: string;
    input: PostStateInput;
  }): AsyncResult<Post<F>>;
  /** 1 up, -1 down, 0 clears the caller's vote. Returns the tally. */
  vote(input: { postId: string; value: -1 | 0 | 1 }): AsyncResult<PostVotes>;
  /** Closes a duplicate and moves its votes to `targetId`. Returns the target. */
  merge(input: { sourceId: string; targetId: string }): AsyncResult<Post<F>>;
}

export interface PostsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the post's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on reads, and validates them on writes.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Posts<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

const definedOf = (input: object): Record<string, unknown> =>
  Object.fromEntries(
    Object.entries(input).filter(([, value]) => value !== undefined),
  );

function boardOf(value: unknown, fn: string): PostBoard {
  const row = recordOf(value, fn);
  const description = optionalText(row["description"]);
  const createdBy = optionalText(row["createdBy"]);
  const archivedAt = optionalInstant(row["archivedAt"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    key: textOf(row["key"]),
    name: textOf(row["name"]),
    kind: enumOrThrow(row["kind"], BOARD_KINDS, "board kind"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...(description === undefined ? {} : { description }),
    ...(createdBy === undefined ? {} : { createdBy }),
    ...(archivedAt === undefined ? {} : { archivedAt }),
  };
}

function tallyOf(value: unknown): PostVotes {
  const row = isRecord(value) ? value : {};
  const count = (key: string): number => Number(row[key] ?? 0);

  return {
    score: count("score"),
    up: count("up"),
    down: count("down"),
    vote: count("vote"),
  };
}

function postOf(value: unknown, fn: string): Post {
  const row = recordOf(value, fn);
  const authorId = optionalText(row["authorId"]);
  const mergedIntoId = optionalText(row["mergedIntoId"]);
  const pinnedAt = optionalInstant(row["pinnedAt"]);
  const lockedAt = optionalInstant(row["lockedAt"]);
  const archivedAt = optionalInstant(row["archivedAt"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    boardId: textOf(row["boardId"]),
    mine: row["mine"] === true,
    title: textOf(row["title"]),
    body: typeof row["body"] === "string" ? row["body"] : "",
    status: enumOrThrow(row["status"], POST_STATUSES, "post status"),
    moderation: enumOrThrow(row["moderation"], MODERATION, "post moderation"),
    replyCount: Number(row["replyCount"] ?? 0),
    lastActivityAt: requiredInstant(row["lastActivityAt"], "lastActivityAt"),
    votes: tallyOf(row["votes"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    ...(authorId === undefined ? {} : { authorId }),
    ...(mergedIntoId === undefined ? {} : { mergedIntoId }),
    ...(pinnedAt === undefined ? {} : { pinnedAt }),
    ...(lockedAt === undefined ? {} : { lockedAt }),
    ...aiOriginOf(row["aiOrigin"]),
    ...(archivedAt === undefined ? {} : { archivedAt }),
  };
}

/**
 * Forum and feedback posts on boards. Replies are comments on the post's
 * subject, votes are reactions, and each post is a moderation item.
 */
export function createPosts<S extends StandardSchemaV1 | undefined = undefined>(
  options: PostsOptions<S>,
): Posts<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "post fields");
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);
  const post = (fn: string) => (value: unknown) => postOf(value, fn);

  const write = (input: PostInput<F> | PostUpdate<F>) => {
    const { fields: extra, ...rest } = input;

    return fields
      .args(extra)
      .map((checked) => ({
        ...definedOf(rest),
        ...(checked === undefined ? {} : { fields: checked }),
      }));
  };

  const postPages = entityList<Post, TenantOption>({
    entity: "post",
    surface: postListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_posts",
    rowOf: (row) => postOf(row, "page_posts"),
  });

  const boardPages = entityList<PostBoard, TenantOption>({
    entity: "post_board",
    surface: boardListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_post_boards",
    rowOf: (row) => boardOf(row, "page_post_boards"),
  });

  const client: Posts<F> = {
    boardPage: boardPages.page,
    boardFacets: boardPages.facets,
    boardCount: boardPages.count,
    page: (pageOptions) =>
      postPages
        .page(pageOptions)
        .andThen((page) =>
          fields.rows(page.items).map((items) => ({ ...page, items })),
        ),
    facets: postPages.facets,
    count: postPages.count,
    getPost: (postId) =>
      call("get_post", { post_id: postId }, (value) =>
        value === null || value === undefined
          ? null
          : postOf(value, "get_post"),
      )
        .andThen((row) => foundOrNotFound("post", row, postId))
        .andThen(fields.row),
    saveBoard: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "upsert_post_board",
          { tenant: organizationId, board: definedOf(input) },
          (value) => boardOf(value, "upsert_post_board"),
        ),
      ),
    create: ({ boardId, input }) =>
      write(input).andThen((attrs) =>
        call(
          "create_post",
          { board_id: boardId, post: attrs },
          post("create_post"),
        ).andThen(fields.row),
      ),
    update: ({ postId, input }) =>
      write(input).andThen((attrs) =>
        call(
          "update_post",
          { post_id: postId, attrs },
          post("update_post"),
        ).andThen(fields.row),
      ),
    archive: (postId) =>
      call("archive_post", { post_id: postId }, post("archive_post")).andThen(
        fields.row,
      ),
    restore: (postId) =>
      call("restore_post", { post_id: postId }, post("restore_post")).andThen(
        fields.row,
      ),
    purge: (postId) =>
      call("purge_post", { post_id: postId }, post("purge_post")).andThen(
        fields.row,
      ),
    list: (filter = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_posts",
          { tenant: organizationId, filter: definedOf(filter) },
          (value) => recordsOf(value, "list_posts").map(post("list_posts")),
        ).andThen(fields.rows),
      ),
    setState: ({ postId, input }) =>
      call(
        "set_post_state",
        { post_id: postId, attrs: definedOf(input) },
        post("set_post_state"),
      ).andThen(fields.row),
    vote: ({ postId, value }) =>
      call("vote_on_post", { post_id: postId, value }, tallyOf),
    merge: ({ sourceId, targetId }) =>
      call(
        "merge_posts",
        { source_id: sourceId, target_id: targetId },
        post("merge_posts"),
      ).andThen(fields.row),
  };

  return withBlockHooks(client, options.hooks, {
    block: "posts",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
