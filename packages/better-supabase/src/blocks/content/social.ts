import type { PublicAiOrigin } from "../ai-origin.ts";
import type { PublishedContentEntry } from "./content.ts";
import type { JsonLd } from "./json-ld.ts";

import { SCHEMA_ORG_TRAINED_ALGORITHMIC_MEDIA } from "../ai-origin.ts";
import { nodeId } from "./json-ld.ts";
import { absolute } from "./seo.ts";

/** One `<meta property content>` element. */
export interface MetaProperty {
  readonly property: string;
  readonly content: string;
}

export interface OpenGraphOptions {
  /** The canonical absolute URL of the page. */
  readonly url: string;
  readonly siteName?: string;
  /** Default `article`. */
  readonly type?: "article" | "website";
  /** An absolute image URL, with its alt text. */
  readonly image?: { readonly url: string; readonly alt: string };
}

/** `en-US` as Open Graph writes it: `en_US`. */
function ogLocale(tag: string): string {
  return tag.replaceAll("-", "_");
}

/**
 * The Open Graph properties (ogp.me) of a published entry: title, type, URL,
 * description, locale and its translations as alternates, the image with its
 * alt text, and the `article:` times. Render each as `<meta property=...
 * content=...>`; the values are plain text for the caller to escape.
 */
export function openGraphMeta(
  entry: PublishedContentEntry,
  options: OpenGraphOptions,
): readonly MetaProperty[] {
  const type = options.type ?? "article";

  const pairs: (readonly [string, string | undefined])[] = [
    ["og:title", entry.title],
    ["og:type", type],
    ["og:url", absolute(options.url)],
    ["og:description", entry.summary],
    ["og:site_name", options.siteName],
    ["og:locale", ogLocale(entry.locale)],
    ...(entry.translations ?? []).map(
      (translation) =>
        ["og:locale:alternate", ogLocale(translation.locale)] as const,
    ),
    [
      "og:image",
      options.image === undefined ? undefined : absolute(options.image.url),
    ],
    ["og:image:alt", options.image?.alt],
  ];

  if (type === "article") {
    pairs.push(
      ["article:published_time", entry.publishedAt.toString()],
      ["article:modified_time", entry.updatedAt.toString()],
    );
  }

  return pairs.flatMap(([property, content]) =>
    content === undefined || content === "" ? [] : [{ property, content }],
  );
}

/** A person or account that wrote a post or comment. */
export interface ForumAuthor {
  readonly name: string;
  /** The author's profile page. */
  readonly url?: string;
}

/** A reply, as schema.org `Comment`. */
export interface ForumComment {
  readonly text: string;
  readonly author: ForumAuthor;
  readonly datePublished: Temporal.Instant;
  readonly url?: string;
}

export interface DiscussionForumPostingOptions {
  readonly url: string;
  /** The node's `@id`. Default `url` with `#posting`. */
  readonly id?: string;
  readonly headline: string;
  readonly text: string;
  readonly author: ForumAuthor;
  readonly datePublished: Temporal.Instant;
  readonly dateModified?: Temporal.Instant;
  /** The post's `aiOrigin`, when a model wrote the text. */
  readonly aiOrigin?: PublicAiOrigin;
  readonly comments?: readonly ForumComment[];
  /** Counts for `interactionStatistic`. */
  readonly likes?: number;
  readonly commentCount?: number;
}

function authorOf(author: ForumAuthor): JsonLd {
  return {
    "@type": "Person",
    name: author.name,
    ...(author.url === undefined ? {} : { url: absolute(author.url) }),
  };
}

function counter(action: string, count: number | undefined): JsonLd[] {
  return count === undefined
    ? []
    : [
        {
          "@type": "InteractionCounter",
          interactionType: `https://schema.org/${action}`,
          userInteractionCount: count,
        },
      ];
}

/**
 * Schema.org `DiscussionForumPosting` for a thread, a comment page or a
 * community post, with its replies as `comment` and like and comment counts as
 * `interactionStatistic`. Pass it to `jsonLdScript`.
 */
export function discussionForumPostingJsonLd(
  post: DiscussionForumPostingOptions,
): JsonLd {
  const statistics = [
    ...counter("LikeAction", post.likes),
    ...counter("CommentAction", post.commentCount),
  ];

  return {
    "@context": "https://schema.org",
    "@type": "DiscussionForumPosting",
    ...nodeId(post.id, post.url, "posting"),
    mainEntityOfPage: absolute(post.url),
    url: absolute(post.url),
    headline: post.headline,
    text: post.text,
    ...(post.aiOrigin === undefined
      ? {}
      : { digitalSourceType: SCHEMA_ORG_TRAINED_ALGORITHMIC_MEDIA }),
    author: authorOf(post.author),
    datePublished: post.datePublished.toString(),
    ...(post.dateModified === undefined
      ? {}
      : { dateModified: post.dateModified.toString() }),
    ...(statistics.length === 0 ? {} : { interactionStatistic: statistics }),
    ...(post.comments === undefined || post.comments.length === 0
      ? {}
      : {
          comment: post.comments.map((comment) => ({
            "@type": "Comment",
            text: comment.text,
            author: authorOf(comment.author),
            datePublished: comment.datePublished.toString(),
            ...(comment.url === undefined
              ? {}
              : { url: absolute(comment.url) }),
          })),
        }),
  };
}
