import { describe, expect, it } from "vitest";

import {
  aiOriginOfMessage,
  createAiChat,
} from "../../src/blocks/ai-chat/index.ts";
import { aiOriginOf, publicAiOriginOf } from "../../src/blocks/ai-origin.ts";
import {
  articleJsonLd,
  contentEntryInputSchema,
  createContent,
  discussionForumPostingJsonLd,
} from "../../src/blocks/content/index.ts";
import { createPosts } from "../../src/blocks/posts/index.ts";
import { fakeTransport } from "./inbox/fixtures.ts";

const AT = "2026-12-01T09:00:00Z";
const instant = Temporal.Instant.from(AT);
const SOURCE = "https://schema.org/TrainedAlgorithmicMediaDigitalSource";

const ORIGIN = {
  model: "acme/writer-1",
  generatedAt: AT,
  reviewedBy: "u1",
  reviewedAt: AT,
};

const ENTRY = {
  id: "e1",
  organizationId: "org",
  type: "post",
  locale: "en",
  slug: "hello",
  title: "Hello",
  body: {},
  status: "published",
  publishedAt: AT,
  translationGroupId: "g1",
  createdAt: AT,
  updatedAt: AT,
};

const POST = {
  id: "p1",
  organizationId: "org",
  boardId: "b1",
  title: "Hello",
  status: "open",
  moderation: "visible",
  lastActivityAt: AT,
  createdAt: AT,
  updatedAt: AT,
};

describe("aiOriginOf", () => {
  it("reads the marker and leaves out what is missing", () => {
    expect(aiOriginOf(ORIGIN)).toEqual({
      aiOrigin: {
        model: "acme/writer-1",
        generatedAt: instant,
        reviewedBy: "u1",
        reviewedAt: instant,
      },
    });
    expect(aiOriginOf({ model: "m", generatedAt: AT })).toEqual({
      aiOrigin: { model: "m", generatedAt: instant },
    });
  });

  it("returns nothing without a model or a time", () => {
    expect(aiOriginOf(null)).toEqual({});
    expect(aiOriginOf({ generatedAt: AT })).toEqual({});
    expect(aiOriginOf({ model: "m" })).toEqual({});
    expect(publicAiOriginOf(undefined)).toEqual({});
  });
});

describe("content entries", () => {
  it("sends and reads the marker", async () => {
    const { transport, call } = fakeTransport({
      update_content_entry: { ...ENTRY, aiOrigin: ORIGIN },
    });

    const entry = await createContent({ transport })
      .update({ entryId: "e1", input: { aiOrigin: { reviewed: true } } })
      .orThrow();

    expect(entry.aiOrigin?.reviewedBy).toBe("u1");
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "update_content_entry",
      { entry_id: "e1", attrs: { aiOrigin: { reviewed: true } } },
    );
  });

  it("writes digitalSourceType for a published entry a model wrote", async () => {
    const { transport } = fakeTransport({
      public_content_entry: { ...ENTRY, aiOrigin: { generatedAt: AT } },
    });

    const entry = await createContent({ transport, tenant: "org" })
      .published({ type: "post", slug: "hello" })
      .orThrow();

    expect(entry?.aiOrigin).toEqual({ generatedAt: instant });
    expect(
      entry && articleJsonLd(entry, { url: "https://site.example/hello" }),
    ).toMatchObject({ digitalSourceType: SOURCE });
  });

  it("leaves digitalSourceType out for a person's text", () => {
    expect(
      articleJsonLd(
        {
          id: "e1",
          type: "post",
          locale: "en",
          slug: "hello",
          title: "Hello",
          translationGroupId: "g1",
          publishedAt: instant,
          updatedAt: instant,
        },
        { url: "https://site.example/hello" },
      ),
    ).not.toHaveProperty("digitalSourceType");
  });

  it("accepts the marker in the input schema", () => {
    expect(
      contentEntryInputSchema["~standard"].validate({
        type: "post",
        slug: "hello",
        title: "Hello",
        aiOrigin: { model: "m", generatedAt: AT },
      }),
    ).not.toHaveProperty("issues");
  });
});

describe("posts", () => {
  it("sends and reads the marker", async () => {
    const { transport, call } = fakeTransport({
      create_post: { ...POST, aiOrigin: ORIGIN },
      update_post: { ...POST, aiOrigin: null },
    });

    const posts = createPosts({ transport });

    const created = await posts
      .create({
        boardId: "b1",
        input: {
          title: "Hello",
          aiOrigin: { model: "acme/writer-1", generatedAt: instant },
        },
      })
      .orThrow();

    const cleared = await posts
      .update({ postId: "p1", input: { aiOrigin: null } })
      .orThrow();

    expect(created.aiOrigin?.model).toBe("acme/writer-1");
    expect(cleared).not.toHaveProperty("aiOrigin");
    expect(call).toHaveBeenLastCalledWith("better_supabase", "update_post", {
      post_id: "p1",
      attrs: { aiOrigin: null },
    });
  });

  it("marks a generated forum post in its JSON-LD", () => {
    expect(
      discussionForumPostingJsonLd({
        url: "https://site.example/p/1",
        headline: "Hello",
        text: "Text",
        author: { name: "Ada" },
        datePublished: instant,
        aiOrigin: { generatedAt: instant },
      }),
    ).toMatchObject({ digitalSourceType: SOURCE });
  });
});

describe("aiChat.notices", () => {
  const ROW = {
    chat_id: "c1",
    user_id: "u1",
    version: "2026-12",
    locale: null,
    shown_at: AT,
  };

  const RECEIPT = {
    chatId: "c1",
    userId: "u1",
    version: "2026-12",
    locale: undefined,
    shownAt: instant,
  };

  it("records and lists receipts", async () => {
    const { transport, call } = fakeTransport({
      record_ai_notice: ROW,
      list_ai_notices: [ROW],
    });

    const chat = createAiChat({ transport });

    expect(
      await chat.notices.record({ chatId: "c1", version: "2026-12" }).orThrow(),
    ).toEqual(RECEIPT);
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_ai_notice",
      { chat: "c1", version: "2026-12", locale: undefined },
    );
    expect(await chat.notices.list("c1").orThrow()).toEqual([RECEIPT]);
  });

  it("lists nothing when the chat has no receipt", async () => {
    const { transport } = fakeTransport({ list_ai_notices: null });

    expect(
      await createAiChat({ transport }).notices.list("c1").orThrow(),
    ).toEqual([]);
  });
});

describe("aiOriginOfMessage", () => {
  it("marks an answer and not a person's message", () => {
    expect(
      aiOriginOfMessage({
        role: "assistant",
        model: "acme/writer-1",
        createdAt: instant,
      }),
    ).toEqual({ model: "acme/writer-1", generatedAt: instant });
    expect(
      aiOriginOfMessage({ role: "user", model: "x", createdAt: instant }),
    ).toBeUndefined();
    expect(
      aiOriginOfMessage({
        role: "assistant",
        model: undefined,
        createdAt: instant,
      }),
    ).toBeUndefined();
  });
});
