import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Embedder } from "../../src/blocks/knowledge/index.ts";

import { driveSubject } from "../../src/blocks/drive/index.ts";
import {
  createKnowledge,
  sqlTransport,
  embedVectors,
  headingContext,
} from "../../src/blocks/knowledge/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";
import { wordEmbedder } from "./word-embedder.ts";

const live = await reachable();

describe.skipIf(!live)("knowledge module", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("ingests, embeds and finds chunks the caller may read", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "ai-chat", "ai-files", "knowledge"]);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const outsider = await s.user("outsider");
      const tenant = await s.organization(owner, { member });
      const embedder = wordEmbedder();

      const knowledge = createKnowledge({
        transport: sqlTransport(s.sql),
        embedder,
        chunking: { size: 60, overlap: 0 },
      });

      await s.asRole(member);

      const text =
        "Penguins live in the southern hemisphere.\n\nKoalas sleep most of the day in eucalyptus trees.";

      const doc = await knowledge.ingest
        .text({
          organizationId: tenant,
          document: { title: "Animals", text, metadata: { topic: "zoo" } },
        })
        .orThrow();

      expect(doc).toMatchObject({
        status: "pending",
        chunkCount: 2,
        scope: "user",
        ownerId: member.id,
        embeddingModel: "words-v1",
      });

      const textOnly = await knowledge
        .search({
          organizationId: tenant,
          audience: "internal",
          query: { text: "koalas" },
        })
        .orThrow();

      expect(textOnly.map((hit) => hit.index)).toEqual([1]);

      await s.service();

      expect(await knowledge.process({ documentId: doc.id }).orThrow()).toBe(0);

      await s.asRole(member);

      expect((await knowledge.documents.get(doc.id).orThrow()).status).toBe(
        "ready",
      );

      const hits = await knowledge
        .search({
          organizationId: tenant,
          audience: "internal",
          query: "where do penguins live",
          k: 1,
        })
        .orThrow();

      expect(hits[0]).toMatchObject({
        documentId: doc.id,
        index: 0,
        title: "Animals",
      });
      expect(hits[0]!.content).toContain("Penguins");
      expect(
        await knowledge
          .search({
            organizationId: tenant,
            audience: "internal",
            query: "penguins",
            filter: { topic: "x" },
          })
          .orThrow(),
      ).toEqual([]);

      const calls = embedder.calls;

      const edited = await knowledge.documents
        .write({
          documentId: doc.id,
          chunks: [
            { content: "Penguins live in the southern hemisphere." },
            { content: "Koalas eat eucalyptus leaves." },
          ],
        })
        .orThrow();

      expect(edited.status).toBe("pending");

      await s.service();

      expect(
        await s.value<number>(
          "(select count(*)::integer from better_supabase.knowledge_chunks where document_id = $1 and embedding is null)",
          [doc.id],
        ),
      ).toBe(1);

      await knowledge.process({ documentId: doc.id }).orThrow();

      expect(embedder.calls).toBe(calls + 1);

      await s.asRole(outsider);

      expect(
        await knowledge
          .search({
            organizationId: tenant,
            audience: "internal",
            query: "penguins",
          })
          .orThrow(),
      ).toEqual([]);

      const foreign = await knowledge.documents.get(doc.id);

      expect(foreign.ok ? undefined : foreign.error.hint).toBe(
        "KNOWLEDGE_NOT_FOUND",
      );

      const forbidden = await knowledge.documents.create({
        organizationId: tenant,
        document: { title: "x" },
      });

      expect(forbidden.ok ? undefined : forbidden.error.hint).toBe(
        "KNOWLEDGE_FORBIDDEN",
      );

      await s.asRole(owner);

      const shared = await knowledge.ingest
        .text({
          organizationId: tenant,
          document: {
            title: "Handbook",
            text: "Expenses are reimbursed monthly.",
            scope: "organization",
          },
        })
        .orThrow();

      await s.asRole(member);

      const visible = await knowledge
        .search({
          organizationId: tenant,
          audience: "internal",
          query: "expenses",
          scopes: [{ scope: "organization" }],
        })
        .orThrow();

      expect(visible.map((hit) => hit.documentId)).toEqual([shared.id]);
      expect(await knowledge.documents.remove(shared.id).orThrow()).toBe(false);

      const badScope = await knowledge.documents.create({
        organizationId: tenant,
        document: { title: "x", scope: "agent" },
      });

      expect(badScope.ok ? undefined : badScope.error.hint).toBe(
        "KNOWLEDGE_FORBIDDEN",
      );

      await s.asRole(owner);

      const noAgent = await knowledge.documents.create({
        organizationId: tenant,
        document: { title: "x", scope: "agent" },
      });

      expect(noAgent.ok ? undefined : noAgent.error.hint).toBe(
        "KNOWLEDGE_SCOPE",
      );

      await s.service();

      expect(
        await knowledge.reembed({ organizationId: tenant }).orThrow(),
      ).toBe(2);
      expect(await knowledge.drain().orThrow()).toBe(2);
      expect(
        await knowledge
          .reembed({ organizationId: tenant, model: "words-v1" })
          .orThrow(),
      ).toBe(0);

      await s.asRole(member);

      const listed = await knowledge.documents
        .list({ organizationId: tenant })
        .orThrow();

      expect(listed.map((d) => d.id).toSorted()).toEqual(
        [doc.id, shared.id].toSorted(),
      );
      expect(await knowledge.documents.remove(doc.id).orThrow()).toBe(true);
    } finally {
      await s.close();
    }
  });

  it("shows a drive node's knowledge only to members who can read the node", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(
        [
          "organizations",
          "outbox",
          "teams",
          "share-links",
          "versions",
          "trash",
          "drive",
          "subjects",
          "knowledge",
        ],
        { subjects: { drive_node: driveSubject() } },
      );
      const owner = await s.user("owner");
      const member = await s.user("member");
      const tenant = await s.organization(owner, { member });

      const knowledge = createKnowledge({
        transport: sqlTransport(s.sql),
        embedder: wordEmbedder(),
      });

      await s.asRole(owner);

      const folder = await s.value<{ id: string }>(
        "better_supabase.drive_create_folder($1, null, 'Contracts')",
        [tenant],
      );

      const subject = { type: "drive_node", id: folder.id };

      const doc = await knowledge.ingest
        .text({
          organizationId: tenant,
          document: {
            title: "Lease",
            text: "The lease renews every March.",
            scope: "subject",
            subject,
          },
        })
        .orThrow();

      expect(doc).toMatchObject({ scope: "subject", subject });

      const missing = await knowledge.documents.create({
        organizationId: tenant,
        document: { title: "x", scope: "subject" },
      });

      expect(missing.ok ? undefined : missing.error.hint).toBe(
        "KNOWLEDGE_DOCUMENT_INVALID",
      );

      const search = () =>
        knowledge
          .search({
            organizationId: tenant,
            audience: "internal",
            query: "lease",
          })
          .orThrow();

      expect((await search()).map((hit) => hit.documentId)).toEqual([doc.id]);

      await s.asRole(member);

      expect(await search()).toEqual([]);
      expect(
        await knowledge.documents
          .list({ organizationId: tenant, subject })
          .orThrow(),
      ).toEqual([]);

      const hidden = await knowledge.documents.get(doc.id);

      expect(hidden.ok ? undefined : hidden.error.hint).toBe(
        "KNOWLEDGE_NOT_FOUND",
      );

      const foreign = await knowledge.documents.create({
        organizationId: tenant,
        document: { title: "x", scope: "subject", subject },
      });

      expect(foreign.ok ? undefined : foreign.error.hint).toBe(
        "KNOWLEDGE_DOCUMENT_SUBJECT_NOT_FOUND",
      );

      await s.asRole(owner);
      await s.value("better_supabase.drive_share($1, 'user', $2, 'viewer')", [
        folder.id,
        member.id,
      ]);
      await s.asRole(member);

      expect((await search()).map((hit) => hit.documentId)).toEqual([doc.id]);
    } finally {
      await s.close();
    }
  });

  it("answers for an audience with the similarity, the context and the neighbours of a hit", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "knowledge"], {
        modules: {
          knowledge: {
            options: { textSearch: "english", languages: ["dutch"] },
          },
        },
      });
      const owner = await s.user("owner");
      const member = await s.user("member");
      const tenant = await s.organization(owner, { member });

      const knowledge = createKnowledge({
        transport: sqlTransport(s.sql),
        embedder: wordEmbedder(),
        chunking: { size: 70, overlap: 0 },
        prepareChunks: (input) =>
          headingContext(input).map((item) => ({
            ...item,
            language:
              input.document.metadata["language"] === "dutch"
                ? "dutch"
                : "english",
          })),
      });

      await s.asRole(owner);

      const help = await knowledge.collections
        .create({
          organizationId: tenant,
          collection: { name: "Help centre", audience: "customer" },
        })
        .orThrow();

      const handbook = await knowledge.collections
        .create({ organizationId: tenant, collection: { name: "Handbook" } })
        .orThrow();

      expect([help.audience, handbook.audience]).toEqual([
        "customer",
        "internal",
      ]);

      const ingest = (
        title: string,
        text: string,
        collectionId: string,
        metadata: Record<string, string> = {},
      ) =>
        knowledge.ingest
          .text({
            organizationId: tenant,
            document: {
              title,
              text,
              scope: "organization",
              collectionId,
              metadata,
            },
          })
          .orThrow();

      const guide = await ingest(
        "Orders",
        "# Shipping\nOrders ship on the next working day.\n\n# Returns\nSend the parcel back within thirty days.\n\n# Warranty\nThe warranty covers two full years.",
        help.id,
      );

      const margins = await ingest(
        "Margins",
        "The margin on returns of a parcel is twelve percent.",
        handbook.id,
      );

      const dutch = await ingest(
        "Retourneren",
        "Stuur het pakket binnen dertig dagen terug.",
        help.id,
        { language: "dutch" },
      );

      expect(guide.chunkCount).toBe(3);

      await s.service();

      expect(await knowledge.drain().orThrow()).toBe(3);

      await s.asRole(member);

      const closed = await knowledge.search({
        organizationId: tenant,
        query: "returns",
        audience: [],
      });

      expect(closed.ok ? undefined : closed.error.hint).toBe(
        "KNOWLEDGE_AUDIENCE_REQUIRED",
      );
      expect(
        await s.hint("better_supabase.knowledge_search($1, null, 'returns')", [
          tenant,
        ]),
      ).toBe("KNOWLEDGE_AUDIENCE_REQUIRED");

      const hits = await knowledge
        .search({
          organizationId: tenant,
          audience: "customer",
          query: "how do I send a parcel back",
          minSimilarity: 0.2,
          neighbours: 1,
        })
        .orThrow();

      expect(hits.map((hit) => [hit.documentId, hit.index])).toEqual([
        [guide.id, 1],
      ]);
      expect(hits[0]).toMatchObject({
        context: "Orders > Returns",
        language: "english",
        collectionId: help.id,
        content: "# Returns\nSend the parcel back within thirty days.",
      });
      expect(hits[0]!.similarity).toBeGreaterThan(0.2);
      expect(hits[0]!.neighbours?.map((item) => item.index)).toEqual([0, 2]);
      expect(hits[0]!.neighbours?.[0]?.content).toContain("Orders ship");

      const internal = await knowledge
        .search({
          organizationId: tenant,
          audience: "internal",
          query: "send a parcel back",
        })
        .orThrow();

      expect(internal.map((hit) => hit.documentId)).toEqual([margins.id]);

      // The Dutch stemmer reads "pakketten" and "pakket" as one word; the
      // hashed vectors of the two share nothing.
      const stemmed = await knowledge
        .search({
          organizationId: tenant,
          audience: ["customer", "internal"],
          query: "pakketten dagen",
          k: 1,
        })
        .orThrow();

      expect(stemmed[0]).toMatchObject({
        documentId: dutch.id,
        language: "dutch",
        context: "Retourneren",
      });

      const weighted = await knowledge
        .search({
          organizationId: tenant,
          audience: "customer",
          query: "warranty years",
          textWeight: 0.1,
          k: 1,
        })
        .orThrow();

      expect(weighted[0]).toMatchObject({ documentId: guide.id, index: 2 });
      expect(weighted[0]!.score).toBeCloseTo(
        (weighted[0]!.similarity ?? 0) + 0.1,
        5,
      );

      // The service role skips RLS and still reads one audience.
      await s.service();

      const served = await knowledge
        .search({
          organizationId: tenant,
          audience: "customer",
          query: "parcel",
        })
        .orThrow();

      expect(served.map((hit) => hit.documentId)).not.toContain(margins.id);
      expect(served[0]).toMatchObject({ documentId: guide.id, index: 1 });
      expect(served.every((hit) => hit.collectionId === help.id)).toBe(true);

      const pending = await s.value<{ content: string }[]>(
        "better_supabase.pending_knowledge_chunks($1, 10)",
        [guide.id],
      );

      expect(pending).toEqual([]);
      expect(
        await s.value<boolean>(
          "(select bool_and(embedding_hash = md5(context || E'\\n\\n' || content)) from better_supabase.knowledge_chunks where document_id = $1)",
          [guide.id],
        ),
      ).toBe(true);
    } finally {
      await s.close();
    }
  });

  it("keeps a chunk rewritten during its embedding waiting", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "knowledge"]);
      const owner = await s.user("owner");
      const tenant = await s.organization(owner);
      let rewrite = true;
      const inner = wordEmbedder();

      const racing: Embedder = {
        apiVersion: 2,
        model: inner.model,
        embed: async (values, options) => {
          if (rewrite) {
            rewrite = false;
            await s.client.query(
              "update better_supabase.knowledge_chunks set content = 'Koalas sleep' where content = 'Penguins swim'",
            );
          }

          return embedVectors(inner, values, options);
        },
      };

      const knowledge = createKnowledge({
        transport: sqlTransport(s.sql),
        embedder: racing,
      });

      await s.asRole(owner);

      const doc = await knowledge.ingest
        .text({
          organizationId: tenant,
          document: { title: "Race", text: "Penguins swim" },
        })
        .orThrow();

      await s.service();

      expect(await knowledge.process({ documentId: doc.id }).orThrow()).toBe(0);

      const [row] = await s.rows<{ fresh: boolean }>(
        "select embedding_hash = md5(content) as fresh from better_supabase.knowledge_chunks where document_id = $1",
        [doc.id],
      );

      expect(row?.fresh).toBe(true);
      expect(inner.calls).toBe(2);
    } finally {
      await s.close();
    }
  });

  it("marks a document failed when the embed job gives up", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "knowledge"]);
      const owner = await s.user("owner");
      const tenant = await s.organization(owner);

      const failing: Embedder = {
        apiVersion: 2,
        model: "broken",
        embed: () => Promise.reject(new Error("rate limited")),
      };

      const knowledge = createKnowledge({
        transport: sqlTransport(s.sql),
        embedder: failing,
      });

      await s.asRole(owner);

      const doc = await knowledge.ingest
        .text({
          organizationId: tenant,
          document: { title: "Notes", text: "Some notes." },
        })
        .orThrow();

      await s.service();
      const handler = knowledge.embedJob();
      const job = { attempts: 3, maxAttempts: 3 };

      await expect(
        Promise.resolve(
          handler(
            { document_id: doc.id },
            // SAFETY: the handler reads only attempts and maxAttempts.
            job as never,
            new AbortController().signal,
          ),
        ),
      ).rejects.toThrow("rate limited");
      expect(
        await s.value<string>(
          "(select status from better_supabase.knowledge_documents where id = $1)",
          [doc.id],
        ),
      ).toBe("failed");
    } finally {
      await s.close();
    }
  });

  it("grants a restricted collection to a team by its typed id", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "teams", "knowledge"]);
      const owner = await s.user("owner");
      const rep = await s.user("rep");
      const peer = await s.user("peer");

      const tenant = await s.organization(owner, {
        member: rep,
        member2: peer,
      });

      await s.as(owner);

      const team = await s.value<string>(
        "(better_supabase.create_team($1, 'Sales', null) ->> 'id')",
        [tenant],
      );

      await s.value("better_supabase.create_team_member($1, $2)", [
        team,
        rep.id,
      ]);

      const collection = await s.value<string>(
        "(better_supabase.create_knowledge_collection(tenant => $1, name => 'Playbooks', visibility => 'restricted') ->> 'id')",
        [tenant],
      );

      expect(
        await s.value<boolean>(
          "better_supabase.set_knowledge_collection_grant(collection_id => $1, team_id => $2::uuid)",
          [collection, team],
        ),
      ).toBe(true);
      expect(
        await s.value<string>(
          "(select format_type(atttypid, atttypmod) from pg_attribute where attrelid = 'better_supabase.knowledge_collection_grants'::regclass and attname = 'team_id')",
        ),
      ).toBe("uuid");
      expect(
        await s.value<string>(
          "(select tenant_id::text from better_supabase.knowledge_collection_grants where collection_id = $1)",
          [collection],
        ),
      ).toBe(tenant);

      await s.as(rep);

      expect(
        await s.value<boolean>(
          "better_supabase.knowledge_collection_readable($1)",
          [collection],
        ),
      ).toBe(true);

      await s.as(peer);

      expect(
        await s.value<boolean>(
          "better_supabase.knowledge_collection_readable($1)",
          [collection],
        ),
      ).toBe(false);
    } finally {
      await s.close();
    }
  });

  it("tracks chunk embedding models, rejects late writes, counts by model and invalidates atomically", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "knowledge"]);
      const ownerA = await s.user("owner-a");
      const ownerB = await s.user("owner-b");
      const tenantA = await s.organization(ownerA);
      const tenantB = await s.organization(ownerB);

      const vecA = `[${Array.from({ length: 1536 }, (_, i) => (i === 0 ? 1 : 0)).join(",")}]`;
      const vecB = `[${Array.from({ length: 1536 }, (_, i) => (i === 1 ? 1 : 0)).join(",")}]`;

      await s.asRole(ownerA);

      const docA = await s.value<string>(
        "(better_supabase.create_knowledge_document($1, 'Alpha', 'organization') ->> 'id')",
        [tenantA],
      );

      await s.value("better_supabase.write_knowledge_chunks($1, $2::jsonb)", [
        docA,
        JSON.stringify([{ content: "alpha handbook" }]),
      ]);

      await s.asRole(ownerB);

      const docB = await s.value<string>(
        "(better_supabase.create_knowledge_document($1, 'Beta', 'organization') ->> 'id')",
        [tenantB],
      );

      await s.value("better_supabase.write_knowledge_chunks($1, $2::jsonb)", [
        docB,
        JSON.stringify([{ content: "beta handbook" }]),
      ]);

      // Service embeds both docs under model-a.
      await s.service();

      const pendingA = await s.value<{ idx: number; hash: string }[]>(
        "better_supabase.pending_knowledge_chunks($1, 10)",
        [docA],
      );

      const pendingB = await s.value<{ idx: number; hash: string }[]>(
        "better_supabase.pending_knowledge_chunks($1, 10)",
        [docB],
      );

      await s.value(
        "better_supabase.set_knowledge_embeddings($1, $2::jsonb, $3)",
        [
          docA,
          JSON.stringify([
            { idx: pendingA[0]!.idx, hash: pendingA[0]!.hash, embedding: vecA },
          ]),
          "model-a",
        ],
      );
      await s.value(
        "better_supabase.set_knowledge_embeddings($1, $2::jsonb, $3)",
        [
          docB,
          JSON.stringify([
            { idx: pendingB[0]!.idx, hash: pendingB[0]!.hash, embedding: vecA },
          ]),
          "model-a",
        ],
      );

      // Chunk stores embedding_model and counts group by model and tenant.
      expect(
        await s.value<string>(
          "(select embedding_model from better_supabase.knowledge_chunks where document_id = $1)",
          [docA],
        ),
      ).toBe("model-a");
      expect(
        await s.value<{ model: string; documents: number }[]>(
          "better_supabase.count_knowledge_embedded_by_model($1)",
          [tenantA],
        ),
      ).toEqual([{ model: "model-a", documents: 1 }]);
      expect(
        await s.value<{ model: string; documents: number }[]>(
          "better_supabase.count_knowledge_embedded_by_model(null)",
        ),
      ).toEqual([{ model: "model-a", documents: 2 }]);

      // Invalidate tenantA only from model-a to model-b.
      expect(
        await s.value<{ documents: number; chunks: number }>(
          "better_supabase.invalidate_knowledge_embeddings($1, $2, $3)",
          [tenantA, "model-a", "model-b"],
        ),
      ).toEqual({ documents: 1, chunks: 1 });

      // Retry is a no-op; tenantB is untouched.
      expect(
        await s.value<{ documents: number; chunks: number }>(
          "better_supabase.invalidate_knowledge_embeddings($1, $2, $3)",
          [tenantA, "model-a", "model-b"],
        ),
      ).toEqual({ documents: 0, chunks: 0 });
      expect(
        await s.value<{ model: string; documents: number }[]>(
          "better_supabase.count_knowledge_embedded_by_model($1)",
          [tenantB],
        ),
      ).toEqual([{ model: "model-a", documents: 1 }]);

      // Late write from old model-a is rejected even though chunk vectors are null.
      expect(
        await s.hint(
          `select better_supabase.set_knowledge_embeddings('${docA}', '${JSON.stringify([{ idx: pendingA[0]!.idx, embedding: vecA }])}'::jsonb, 'model-a')`,
        ),
      ).toBe("KNOWLEDGE_MODEL_MISMATCH");

      // Re-embedding with target model-b succeeds and search filters by model.
      const pendingAfter = await s.value<{ idx: number; hash: string }[]>(
        "better_supabase.pending_knowledge_chunks($1, 10)",
        [docA],
      );

      await s.value(
        "better_supabase.set_knowledge_embeddings($1, $2::jsonb, $3)",
        [
          docA,
          JSON.stringify([
            {
              idx: pendingAfter[0]!.idx,
              hash: pendingAfter[0]!.hash,
              embedding: vecB,
            },
          ]),
          "model-b",
        ],
      );

      await s.as(ownerA);

      expect(
        await s.value<unknown[]>(
          "better_supabase.knowledge_search($1, $2::extensions.vector, k => 5, model => $3, audiences => '{internal}')",
          [tenantA, vecB, "model-a"],
        ),
      ).toEqual([]);
      expect(
        await s.value<unknown[]>(
          "better_supabase.knowledge_search($1, $2::extensions.vector, k => 5, model => $3, audiences => '{internal}')",
          [tenantA, vecB, "model-b"],
        ),
      ).toHaveLength(1);
    } finally {
      await s.close();
    }
  });
});
