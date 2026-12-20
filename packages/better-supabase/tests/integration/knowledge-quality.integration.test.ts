import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import {
  aiReadiness,
  createKnowledge,
  sqlTransport,
} from "../../src/blocks/knowledge/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";
import { wordEmbedder } from "./word-embedder.ts";

const live = await reachable();

describe.skipIf(!live)("knowledge freshness and feedback", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("reviews, lists stale documents and records votes", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "ai-chat", "ai-files", "knowledge"]);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const outsider = await s.user("outsider");
      const tenant = await s.organization(owner, { member });

      const knowledge = createKnowledge({
        transport: sqlTransport(s.sql),
        embedder: wordEmbedder(),
        chunking: { size: 60, overlap: 0 },
      });

      await s.asRole(member);

      const doc = await knowledge.ingest
        .text({
          organizationId: tenant,
          document: {
            title: "Opening hours of the workshop",
            text: "The workshop is open from eight to five on weekdays.",
          },
        })
        .orThrow();

      const fresh = await knowledge.quality({ documentId: doc.id }).orThrow();

      expect(fresh).toMatchObject({
        documentId: doc.id,
        status: "pending",
        chunkCount: 1,
        stale: false,
        reviewEveryDays: 180,
        helpful: 0,
        notHelpful: 0,
        reasons: {},
      });
      expect(fresh.reviewedAt).toBeUndefined();
      expect(
        await knowledge.stale({ organizationId: tenant }).orThrow(),
      ).toEqual([]);

      await s.service();
      await s.rows(
        "insert into better_supabase.knowledge_document_reviews (document_id, tenant_id, reviewed_at) values ($1, $2, now() - interval '400 days')",
        [doc.id, tenant],
      );
      await s.asRole(member);

      const stale = await knowledge.stale({ organizationId: tenant }).orThrow();

      expect(stale.map((entry) => entry.documentId)).toEqual([doc.id]);
      expect(
        (await knowledge.quality({ documentId: doc.id }).orThrow()).stale,
      ).toBe(true);

      const reviewed = await knowledge
        .review({ documentId: doc.id, everyDays: 30 })
        .orThrow();

      expect(reviewed).toMatchObject({ stale: false, reviewEveryDays: 30 });
      expect(reviewed.reviewedAt).toBeDefined();
      expect(
        await knowledge.stale({ organizationId: tenant }).orThrow(),
      ).toEqual([]);

      expect(
        await s.hint(
          "select better_supabase.rate_knowledge_document($1, false)",
          [doc.id],
        ),
      ).toBe("KNOWLEDGE_FEEDBACK_INVALID");

      const rated = await knowledge
        .rate({ documentId: doc.id, helpful: false, reason: "outdated" })
        .orThrow();

      expect(rated).toMatchObject({
        helpful: 0,
        notHelpful: 1,
        reasons: { outdated: 1 },
      });

      const changed = await knowledge
        .rate({ documentId: doc.id, helpful: true })
        .orThrow();

      expect(changed).toMatchObject({ helpful: 1, notHelpful: 0, reasons: {} });
      expect(aiReadiness(changed).checks.map((check) => check.key)).toEqual([
        "embedded",
        "fresh",
        "feedback",
        "length",
        "title",
      ]);
      expect(aiReadiness(changed).score).toBe(70);

      await s.asRole(outsider);

      expect(
        await s.hint("select better_supabase.knowledge_document_quality($1)", [
          doc.id,
        ]),
      ).toBe("KNOWLEDGE_NOT_FOUND");
      expect(
        await s.hint("select better_supabase.review_knowledge_document($1)", [
          doc.id,
        ]),
      ).toBe("KNOWLEDGE_NOT_FOUND");
      expect(
        await s.hint(
          "select better_supabase.rate_knowledge_document($1, true)",
          [doc.id],
        ),
      ).toBe("KNOWLEDGE_NOT_FOUND");
    } finally {
      await s.close();
    }
  });
});
