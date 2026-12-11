import { describe, expect, it } from "vitest";

import type { PublishedContentEntry } from "../../../src/blocks/content/content.ts";

import {
  discussionForumPostingJsonLd,
  openGraphMeta,
} from "../../../src/blocks/content/social.ts";

const entry: PublishedContentEntry = {
  id: "e-1",
  type: "post",
  locale: "en-US",
  slug: "hello",
  title: "Hello",
  summary: "A first post",
  translationGroupId: "g",
  translations: [{ locale: "nl-NL", slug: "hallo" }],
  publishedAt: Temporal.Instant.from("2026-10-01T10:00:00Z"),
  updatedAt: Temporal.Instant.from("2026-10-02T10:00:00Z"),
};

describe("openGraphMeta", () => {
  it("lists the Open Graph and article properties", () => {
    expect(
      openGraphMeta(entry, {
        url: "https://site.example/hello",
        siteName: "Site",
        image: { url: "https://site.example/a.png", alt: "A wave" },
      }),
    ).toEqual([
      { property: "og:title", content: "Hello" },
      { property: "og:type", content: "article" },
      { property: "og:url", content: "https://site.example/hello" },
      { property: "og:description", content: "A first post" },
      { property: "og:site_name", content: "Site" },
      { property: "og:locale", content: "en_US" },
      { property: "og:locale:alternate", content: "nl_NL" },
      { property: "og:image", content: "https://site.example/a.png" },
      { property: "og:image:alt", content: "A wave" },
      { property: "article:published_time", content: "2026-10-01T10:00:00Z" },
      { property: "article:modified_time", content: "2026-10-02T10:00:00Z" },
    ]);
  });
});

describe("discussionForumPostingJsonLd", () => {
  it("writes the post, its comments and its counts", () => {
    const data = discussionForumPostingJsonLd({
      url: "https://site.example/t/1",
      headline: "Question",
      text: "How?",
      author: { name: "Ada", url: "https://site.example/u/ada" },
      datePublished: Temporal.Instant.from("2026-10-01T10:00:00Z"),
      likes: 3,
      comments: [
        {
          text: "Like this.",
          author: { name: "Lin" },
          datePublished: Temporal.Instant.from("2026-10-01T11:00:00Z"),
        },
      ],
    });

    expect(data).toMatchObject({
      "@type": "DiscussionForumPosting",
      author: { "@type": "Person", name: "Ada" },
      interactionStatistic: [
        {
          interactionType: "https://schema.org/LikeAction",
          userInteractionCount: 3,
        },
      ],
      comment: [{ "@type": "Comment", text: "Like this." }],
    });
  });
});
