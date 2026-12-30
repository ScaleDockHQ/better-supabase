import { describe, expect, it, vi } from "vitest";

import type { AiFile, AiFiles } from "../../../src/blocks/ai-files/index.ts";
import type { Embedder } from "../../../src/blocks/knowledge/index.ts";
import type { BlockTransport } from "../../../src/core/block-transport.ts";

import {
  chunk,
  createKnowledge,
  headingContext,
} from "../../../src/blocks/knowledge/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-01-01T00:00:00Z";

const documentRow = (overrides: Record<string, unknown> = {}) => ({
  id: "d1",
  tenant_id: "o1",
  owner_id: "u1",
  scope: "user",
  scope_id: "u1",
  file_id: null,
  title: "Notes",
  source: null,
  metadata: { topic: "a" },
  status: "pending",
  error: null,
  chunk_count: 1,
  embedding_model: "m1",
  created_at: AT,
  updated_at: AT,
  ...overrides,
});

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(handlers: Record<string, Handler>) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];

  const transport: BlockTransport = {
    call: (_schema, fn, args) => {
      calls.push({ fn, args });
      const handler = handlers[fn];

      if (!handler) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      try {
        return Promise.resolve(handler(args));
      } catch (cause) {
        return Promise.reject(cause);
      }
    },
  };

  return { transport, calls };
}

const embedder = (
  model = "m1",
): Embedder & { readonly batches: string[][] } => {
  const batches: string[][] = [];

  return {
    apiVersion: 2,
    model,
    batches,
    embed: (values) => {
      batches.push([...values]);

      return Promise.resolve({
        embeddings: values.map((_, index) => [index, 0.5]),
      });
    },
  };
};

describe("createKnowledge", () => {
  it("creates, lists, gets, writes and removes documents", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_document: () => documentRow(),
      write_knowledge_chunks: () => documentRow({ chunk_count: 2 }),
      get_knowledge_document: (args) =>
        args["document_id"] === "d1" ? documentRow({ status: "ready" }) : null,
      list_knowledge_documents: () => [
        documentRow(),
        documentRow({ id: "d2", scope: "bogus", status: "bogus" }),
      ],
      delete_knowledge_document: () => true,
    });

    const knowledge = createKnowledge({ transport, embedder: embedder() });

    const created = await knowledge.documents
      .create({
        organizationId: "o1",
        document: { title: "Notes", scope: "user", metadata: { a: 1 } },
      })
      .orThrow();

    expect(created).toMatchObject({
      id: "d1",
      scope: "user",
      scopeId: "u1",
      fileId: undefined,
      metadata: { topic: "a" },
      chunkCount: 1,
      embeddingModel: "m1",
    });
    expect(created.createdAt.toString()).toBe("2026-01-01T00:00:00Z");

    const ingested = await knowledge.ingest
      .text({
        organizationId: "o1",
        document: { title: "Notes", text: "hello world" },
      })
      .orThrow();

    expect(ingested.chunkCount).toBe(2);
    expect(calls.at(-1)).toEqual({
      fn: "write_knowledge_chunks",
      args: {
        document_id: "d1",
        chunks: {
          items: [
            {
              content: "hello world",
              tokens: 3,
              metadata: { position: { start: 0, end: 11 } },
            },
          ],
        },
        model: "m1",
      },
    });

    expect((await knowledge.documents.get("d1").orThrow()).status).toBe(
      "ready",
    );

    const missing = await knowledge.documents.get("nope");

    expect(missing.ok ? undefined : missing.error.hint).toBe(
      "KNOWLEDGE_NOT_FOUND",
    );

    const listed = await knowledge.documents
      .list({ organizationId: "o1", scope: "user", scopeId: "u1", limit: 5 })
      .orThrow();

    expect(listed.map((d) => [d.scope, d.status])).toEqual([
      ["user", "pending"],
      ["user", "failed"],
    ]);
    expect(
      calls.find((c) => c.fn === "list_knowledge_documents")?.args,
    ).toEqual({ tenant: "o1", scope: "user", scope_id: "u1", max_rows: 5 });
    expect(await knowledge.documents.remove("d1").orThrow()).toBe(true);

    await knowledge.ingest
      .text({
        organizationId: null,
        document: { title: "Handbook", text: "shared", collectionId: "c1" },
      })
      .orThrow();

    expect(
      calls.findLast((c) => c.fn === "create_knowledge_document")?.args,
    ).toMatchObject({ tenant: null, collection_id: "c1" });
  });

  it("scopes a document to a record and lists and searches by it", async () => {
    const subjectRow = documentRow({
      scope: "subject",
      scope_id: null,
      subject_type: "drive_node",
      subject_id: "n1",
    });

    const { transport, calls } = fakeTransport({
      create_knowledge_document: () => subjectRow,
      write_knowledge_chunks: () => subjectRow,
      list_knowledge_documents: () => [subjectRow, documentRow()],
      knowledge_search: () => [],
    });

    const knowledge = createKnowledge({ transport });
    const subject = { type: "drive_node", id: "n1" };

    const created = await knowledge.ingest
      .text({
        organizationId: "o1",
        document: {
          title: "Contract",
          text: "Signed.",
          scope: "subject",
          subject,
        },
      })
      .orThrow();

    expect(created).toMatchObject({
      scope: "subject",
      scopeId: undefined,
      subject,
    });
    expect(
      calls.find((c) => c.fn === "create_knowledge_document")?.args,
    ).toMatchObject({
      scope: "subject",
      subject_type: "drive_node",
      subject_id: "n1",
    });

    const listed = await knowledge.documents
      .list({ organizationId: "o1", scope: "subject", subject })
      .orThrow();

    expect(listed.map((d) => d.subject)).toEqual([subject, undefined]);
    expect(
      calls.find((c) => c.fn === "list_knowledge_documents")?.args,
    ).toMatchObject({ subject_type: "drive_node", subject_id: "n1" });

    await knowledge
      .search({
        organizationId: "o1",
        audience: "internal",
        query: "signed",
        scopes: [{ scope: "subject", type: "drive_node", id: "n1" }],
      })
      .orThrow();

    expect(calls.find((c) => c.fn === "knowledge_search")?.args).toMatchObject({
      scopes: { items: [{ scope: "subject", type: "drive_node", id: "n1" }] },
    });
  });

  it("passes a drive node only when the document names one", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_document: (args) =>
        documentRow({ drive_node_id: args["drive_node_id"] ?? null }),
    });

    const knowledge = createKnowledge({ transport });

    const linked = await knowledge.documents
      .create({
        organizationId: "o1",
        document: { title: "Handbook", driveNodeId: "n1" },
      })
      .orThrow();

    const plain = await knowledge.documents
      .create({ organizationId: "o1", document: { title: "Notes" } })
      .orThrow();

    expect(linked.driveNodeId).toBe("n1");
    expect(plain).not.toHaveProperty("driveNodeId");
    expect(calls[0]?.args).toMatchObject({ drive_node_id: "n1" });
    expect(calls[1]?.args).not.toHaveProperty("drive_node_id");
  });

  it("ingests a file through ai-files and the extractor", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_document: (args) =>
        documentRow({ file_id: args["file_id"], title: args["title"] }),
      write_knowledge_chunks: () => documentRow({ file_id: "f1" }),
    });

    const file = (mediaType: string): AiFile =>
      ({ id: "f1", filename: "notes.md", mediaType }) as AiFile;

    const read = vi.fn((fileId: string) =>
      AsyncResult.ok({
        file: file(fileId === "pdf" ? "application/pdf" : "text/markdown"),
        data: new TextEncoder().encode("# Notes"),
      }),
    );

    // SAFETY: the block calls only files.read.
    const files = { files: { read } } as unknown as AiFiles;
    const knowledge = createKnowledge({ transport, files });

    const doc = await knowledge.ingest
      .file({ organizationId: "o1", fileId: "f1" })
      .orThrow();

    expect(doc.fileId).toBe("f1");
    expect(calls[0]?.args).toMatchObject({
      file_id: "f1",
      title: "notes.md",
      source: "notes.md",
    });

    const pdf = await knowledge.ingest.file({
      organizationId: "o1",
      fileId: "pdf",
    });

    expect(pdf.ok ? undefined : pdf.error.hint).toBe("KNOWLEDGE_UNSUPPORTED");

    const extract = vi.fn(() => Promise.resolve("from a pdf"));
    const custom = createKnowledge({ transport, files, extract });
    await custom.ingest
      .file({
        organizationId: "o1",
        fileId: "pdf",
        document: { title: "Report" },
      })
      .orThrow();

    expect(extract).toHaveBeenCalledOnce();

    const noFiles = await createKnowledge({ transport }).ingest.file({
      organizationId: "o1",
      fileId: "f1",
    });

    expect(noFiles.ok ? undefined : noFiles.error.hint).toBe(
      "KNOWLEDGE_NO_FILES",
    );
  });

  it("queues a file and ingests it in the job", async () => {
    const { transport, calls } = fakeTransport({
      queue_knowledge_file: () =>
        documentRow({ file_id: "f1", chunk_count: 0 }),
      get_knowledge_document: (args) =>
        args["document_id"] === "d1"
          ? documentRow({ file_id: "f1", chunk_count: 0 })
          : documentRow({ id: "d2", file_id: null }),
      write_knowledge_chunks: () => documentRow({ file_id: "f1" }),
      fail_knowledge_document: () => documentRow({ status: "failed" }),
    });

    const read = vi.fn(() =>
      AsyncResult.ok({
        // SAFETY: the block reads only the file's id, name and media type.
        file: {
          id: "f1",
          filename: "notes.md",
          mediaType: "text/markdown",
        } as AiFile,
        data: new TextEncoder().encode("# Notes"),
      }),
    );

    // SAFETY: the block calls only files.read.
    const files = { files: { read } } as unknown as AiFiles;
    const knowledge = createKnowledge({ transport, files });

    const queued = await knowledge.ingest
      .queue({
        organizationId: "o1",
        fileId: "f1",
        document: { title: "Notes" },
      })
      .orThrow();

    expect(queued.fileId).toBe("f1");
    expect(calls[0]).toMatchObject({
      fn: "queue_knowledge_file",
      args: { tenant: "o1", file_id: "f1", title: "Notes" },
    });

    const handler = knowledge.ingestJob();
    const signal = new AbortController().signal;
    // SAFETY: the handler reads only attempts and maxAttempts.
    const job = (attempts: number) => ({ attempts, maxAttempts: 2 }) as never;

    await handler({ document_id: "d1" }, job(1), signal);

    expect(read).toHaveBeenCalledWith("f1");
    expect(calls.at(-1)).toMatchObject({
      fn: "write_knowledge_chunks",
      args: { document_id: "d1" },
    });

    await expect(
      Promise.resolve(handler({ document_id: "d2" }, job(2), signal)),
    ).rejects.toThrow("The document has no file");
    expect(calls.at(-1)?.fn).toBe("fail_knowledge_document");
  });

  it("processes pending chunks in batches until the document is ready", async () => {
    let pending = [
      { idx: 0, content: "a", hash: "ha" },
      { idx: 1, content: "b", hash: "hb" },
      { idx: 2, content: "c", hash: "hc" },
    ];

    const { transport: service, calls } = fakeTransport({
      pending_knowledge_chunks: (args) =>
        pending.slice(0, Number(args["batch"])),
      set_knowledge_embeddings: (args) => {
        const items = (args["embeddings"] as { items: { idx: number }[] })
          .items;

        pending = pending.filter(
          (row) => !items.some((item) => item.idx === row.idx),
        );

        return pending.length;
      },
    });

    const model = embedder();

    const knowledge = createKnowledge({
      transport: service,
      service,
      embedder: model,
      batchSize: 2,
    });

    expect(await knowledge.process({ documentId: "d1" }).orThrow()).toBe(0);
    expect(model.batches).toEqual([["a", "b"], ["c"]]);
    expect(
      calls.find((c) => c.fn === "set_knowledge_embeddings")?.args,
    ).toEqual({
      document_id: "d1",
      embeddings: {
        items: [
          { idx: 0, hash: "ha", embedding: "[0,0.5]" },
          { idx: 1, hash: "hb", embedding: "[1,0.5]" },
        ],
      },
      model: "m1",
    });
    expect(await knowledge.process({ documentId: "d1" }).orThrow()).toBe(0);
  });

  it("rejects vectors that don't match the chunks", async () => {
    const { transport, calls } = fakeTransport({
      pending_knowledge_chunks: () => [
        { idx: 0, content: "a", hash: "ha" },
        { idx: 1, content: "b", hash: "hb" },
      ],
      set_knowledge_embeddings: () => 0,
    });

    for (const vectors of [
      [[1, 2]],
      [[1, 2], [3]],
      [
        [1, 2],
        [Number.NaN, 1],
      ],
      [[], []],
    ]) {
      const result = await createKnowledge({
        transport,
        embedder: {
          apiVersion: 2,
          model: "m1",
          embed: () => Promise.resolve({ embeddings: vectors }),
        },
      }).process({ documentId: "d1" });

      expect(result.ok ? undefined : result.error).toMatchObject({
        kind: "invalid_input",
        hint: "EMBEDDING_INVALID",
      });
    }

    expect(calls.some((c) => c.fn === "set_knowledge_embeddings")).toBe(false);
  });

  it("stops when a round leaves the same chunks waiting", async () => {
    const { transport, calls } = fakeTransport({
      pending_knowledge_chunks: () => [{ idx: 0, content: "a", hash: "old" }],
      set_knowledge_embeddings: () => 1,
    });

    const knowledge = createKnowledge({ transport, embedder: embedder() });

    expect(await knowledge.process({ documentId: "d1" }).orThrow()).toBe(1);
    expect(
      calls.filter((c) => c.fn === "set_knowledge_embeddings"),
    ).toHaveLength(2);
  });

  it("stops processing on abort and fails without an embedder", async () => {
    const { transport } = fakeTransport({
      pending_knowledge_chunks: () => [{ idx: 0, content: "a" }],
      set_knowledge_embeddings: () => 3,
    });

    const controller = new AbortController();

    const knowledge = createKnowledge({
      transport,
      embedder: {
        apiVersion: 2,
        model: "m1",
        embed: (values) => {
          controller.abort();

          return Promise.resolve({ embeddings: values.map(() => [1]) });
        },
      },
    });

    expect(
      await knowledge
        .process({ documentId: "d1", options: { signal: controller.signal } })
        .orThrow(),
    ).toBe(3);

    const bare = await createKnowledge({ transport }).process({
      documentId: "d1",
    });

    expect(bare.ok ? undefined : bare.error.hint).toBe("KNOWLEDGE_NO_EMBEDDER");

    const broken = await createKnowledge({
      transport: fakeTransport({}).transport,
    }).process({ documentId: "d1" });

    expect(broken.ok).toBe(false);
  });

  it("drains pending documents and marks failures", async () => {
    const { transport, calls } = fakeTransport({
      pending_knowledge_documents: () => ["d1", "d2"],
      pending_knowledge_chunks: (args) =>
        args["document_id"] === "d1" ? [] : [{ idx: 0, content: "x" }],
      fail_knowledge_document: () => true,
    });

    const embed = vi.fn(() => Promise.reject(new Error("down")));

    const knowledge = createKnowledge({
      transport,
      embedder: { apiVersion: 2, model: "m1", embed },
    });

    expect(await knowledge.drain({ batch: 5 }).orThrow()).toBe(1);
    expect(embed).toHaveBeenCalledTimes(3);
    expect(calls.find((c) => c.fn === "fail_knowledge_document")?.args).toEqual(
      { document_id: "d2", error: "down" },
    );

    const flaky = vi
      .fn()
      .mockRejectedValueOnce(new Error("blip"))
      .mockResolvedValue({ embeddings: [[1]] });

    const retried = fakeTransport({
      pending_knowledge_documents: () => ["d3"],
      pending_knowledge_chunks: () => [{ idx: 0, content: "x", hash: "h" }],
      set_knowledge_embeddings: () => 0,
      fail_knowledge_document: () => true,
    });

    expect(
      await createKnowledge({
        transport: retried.transport,
        embedder: { apiVersion: 2, model: "m1", embed: flaky },
      })
        .drain({ attempts: 2 })
        .orThrow(),
    ).toBe(1);
    expect(retried.calls.some((c) => c.fn === "fail_knowledge_document")).toBe(
      false,
    );

    const controller = new AbortController();
    controller.abort();

    expect(await knowledge.drain({ signal: controller.signal }).orThrow()).toBe(
      0,
    );

    const empty = createKnowledge({
      transport: fakeTransport({ pending_knowledge_documents: () => null })
        .transport,
    });

    expect(await empty.drain().orThrow()).toBe(0);
  });

  it("runs as a job and fails the document on the last attempt", async () => {
    const { transport, calls } = fakeTransport({
      pending_knowledge_chunks: () => [{ idx: 0, content: "x" }],
      fail_knowledge_document: () => true,
    });

    const knowledge = createKnowledge({
      transport,
      embedder: {
        apiVersion: 2,
        model: "m1",
        embed: () => Promise.reject(new Error("quota")),
      },
    });

    const handler = knowledge.embedJob();
    const signal = new AbortController().signal;
    // SAFETY: the handler reads only attempts and maxAttempts.
    const job = (attempts: number) => ({ attempts, maxAttempts: 2 }) as never;

    await expect(
      Promise.resolve(handler({ document_id: "d1" }, job(1), signal)),
    ).rejects.toThrow("quota");
    expect(calls.some((c) => c.fn === "fail_knowledge_document")).toBe(false);
    await expect(
      Promise.resolve(handler({ document_id: "d1" }, job(2), signal)),
    ).rejects.toThrow("quota");
    expect(calls.some((c) => c.fn === "fail_knowledge_document")).toBe(true);

    const done = createKnowledge({
      transport: fakeTransport({ pending_knowledge_chunks: () => [] })
        .transport,
    }).embedJob();

    await expect(
      Promise.resolve(done({ document_id: "d1" }, job(1), signal)),
    ).resolves.toBeUndefined();
  });

  it("searches with an embedded query, a given embedding or text only", async () => {
    const hit = {
      document_id: "d1",
      idx: 0,
      content: "hello",
      metadata: null,
      title: "Notes",
      score: 0.03,
    };

    const { transport, calls } = fakeTransport({
      knowledge_search: () => [hit],
      reembed_knowledge: () => 4,
    });

    const model = embedder();
    const knowledge = createKnowledge({ transport, embedder: model });

    const hits = await knowledge
      .search({
        organizationId: "o1",
        audience: "internal",
        query: "hello",
        scopes: [{ scope: "organization" }],
        k: 3,
        filter: { topic: "a" },
      })
      .orThrow();

    expect(hits).toEqual([
      {
        documentId: "d1",
        index: 0,
        content: "hello",
        context: undefined,
        language: undefined,
        metadata: {},
        title: "Notes",
        source: undefined,
        collectionId: undefined,
        score: 0.03,
        similarity: undefined,
        chunkId: "d1#0",
        organizationId: undefined,
      },
    ]);
    expect(calls[0]?.args).toEqual({
      tenant: "o1",
      query_embedding: "[0,0.5]",
      query_text: "hello",
      scopes: { items: [{ scope: "organization" }] },
      k: 3,
      filter: { topic: "a" },
      collections: undefined,
      priority_order: true,
      model: "m1",
      audiences: ["internal"],
    });

    await knowledge
      .search({
        organizationId: "o1",
        audience: "internal",
        query: { embedding: [1, 2] },
      })
      .orThrow();

    expect(calls[1]?.args).toMatchObject({
      query_embedding: "[1,2]",
      query_text: undefined,
      model: "m1",
    });

    await knowledge
      .search({ organizationId: "o1", audience: "internal", query: "" })
      .orThrow();

    expect(calls[2]?.args).toMatchObject({
      query_embedding: undefined,
      query_text: undefined,
    });

    await createKnowledge({ transport })
      .search({ organizationId: "o1", audience: "internal", query: "hi" })
      .orThrow();

    expect(calls[3]?.args).toMatchObject({
      query_embedding: undefined,
      query_text: "hi",
      model: undefined,
    });

    // A given embedding names its model, or the embedder's is used.
    const unpinned = await createKnowledge({ transport }).search({
      organizationId: "o1",
      audience: "internal",
      query: { embedding: [1, 2] },
    });

    expect(unpinned.ok ? undefined : unpinned.error.hint).toBe(
      "KNOWLEDGE_MODEL_REQUIRED",
    );

    await createKnowledge({ transport })
      .search({
        organizationId: "o1",
        audience: "internal",
        query: { embedding: [1, 2], model: "m9" },
      })
      .orThrow();

    expect(calls.at(-1)?.args).toMatchObject({ model: "m9" });
    expect(model.batches).toEqual([["hello"]]);

    expect(
      await knowledge.reembed({ organizationId: "o1", model: "m2" }).orThrow(),
    ).toBe(4);
    expect(calls.at(-1)?.args).toEqual({ tenant: "o1", model: "m2" });
  });
});

const collectionRow = (overrides: Record<string, unknown> = {}) => ({
  id: "c1",
  tenant_id: "o1",
  name: "Handbook",
  description: null,
  visibility: "restricted",
  priority: 2,
  created_by: "u1",
  created_at: AT,
  updated_at: AT,
  ...overrides,
});

describe("embedder versions", () => {
  const hitRow = (document_id: string, score: number, extra = {}) => ({
    document_id,
    idx: 0,
    content: document_id,
    metadata: null,
    title: document_id,
    score,
    ...extra,
  });

  it("accepts a v2 embedder and a v1 embedder", async () => {
    const { transport, calls } = fakeTransport({ knowledge_search: () => [] });

    const v2: Embedder = {
      apiVersion: 2,
      model: "m2",
      embed: () =>
        Promise.resolve({ embeddings: [[1, 2]], usage: { tokens: 3 } }),
    };

    await createKnowledge({ transport, embedder: v2 })
      .search({ organizationId: "o1", audience: "internal", query: "x" })
      .orThrow();

    expect(calls[0]?.args).toMatchObject({ query_embedding: "[1,2]" });

    await createKnowledge({ transport, embedder: embedder() })
      .search({ organizationId: "o1", audience: "internal", query: "x" })
      .orThrow();

    expect(calls[1]?.args).toMatchObject({ query_embedding: "[0,0.5]" });
  });

  it("reports a dimension mismatch", async () => {
    const { transport } = fakeTransport({ knowledge_search: () => [] });

    const result = await createKnowledge({
      transport,
      dimensions: 3,
      embedder: embedder(),
    }).search({ organizationId: "o1", audience: "internal", query: "x" });

    expect(result.ok).toBe(false);
    expect(JSON.stringify(result)).toContain("KNOWLEDGE_DIMENSION_MISMATCH");
  });

  it("returns chunk and organization ids and passes the priority order", async () => {
    const rows = [hitRow("a", 0.1, { chunk_id: "c1", organization_id: "o1" })];

    const { transport, calls } = fakeTransport({
      knowledge_search: () => rows,
    });

    const base = {
      organizationId: "o1",
      audience: "internal",
      query: { text: "x" },
    } as const;

    const knowledge = createKnowledge({ transport, priorityOrder: false });
    const hits = await knowledge.search(base).orThrow();

    expect(hits[0]).toMatchObject({ chunkId: "c1", organizationId: "o1" });
    expect(calls.at(-1)?.args).toMatchObject({ priority_order: false });

    await knowledge.search({ ...base, priorityOrder: true }).orThrow();

    expect(calls.at(-1)?.args).toMatchObject({ priority_order: true });
  });
});

describe("search audience, similarity and neighbours", () => {
  it("fails closed without an audience, before it calls the database", async () => {
    const { transport, calls } = fakeTransport({ knowledge_search: () => [] });
    const knowledge = createKnowledge({ transport });

    const empty = await knowledge.search({
      organizationId: "o1",
      query: "x",
      audience: [],
    });

    // SAFETY: a JavaScript caller can leave the audience out.
    const missing = await knowledge.search({
      organizationId: "o1",
      query: "x",
    } as unknown as Parameters<typeof knowledge.search>[0]);

    expect(empty.ok ? undefined : empty.error.hint).toBe(
      "KNOWLEDGE_AUDIENCE_REQUIRED",
    );
    expect(missing.ok ? undefined : missing.error.hint).toBe(
      "KNOWLEDGE_AUDIENCE_REQUIRED",
    );
    expect(calls).toEqual([]);
  });

  it("passes the audiences, the floor, the neighbours and the text weight", async () => {
    const { transport, calls } = fakeTransport({ knowledge_search: () => [] });
    const knowledge = createKnowledge({ transport });

    await knowledge
      .search({
        organizationId: "o1",
        query: "x",
        audience: ["internal", "customer"],
        minSimilarity: 0.52,
        neighbours: 1,
        textWeight: 0.1,
      })
      .orThrow();

    expect(calls[0]?.args).toMatchObject({
      audiences: ["internal", "customer"],
      min_similarity: 0.52,
      neighbours: 1,
      text_weight: 0.1,
    });

    await knowledge
      .search({ organizationId: "o1", query: "x", audience: "customer" })
      .orThrow();

    expect(calls[1]?.args).toMatchObject({ audiences: ["customer"] });
    expect(calls[1]?.args["min_similarity"]).toBeUndefined();
  });

  it("reads the similarity, the context, the source and the neighbours of a hit", async () => {
    const { transport } = fakeTransport({
      knowledge_search: () => [
        {
          document_id: "d1",
          idx: 2,
          chunk_id: "d1#2",
          content: "Twenty five days a year.",
          context: "Handbook > Leave",
          language: "english",
          metadata: {},
          title: "Handbook",
          source: "handbook.md",
          collection_id: "c1",
          score: 0.71,
          similarity: 0.66,
          neighbours: [
            { idx: 1, chunk_id: "d1#1", content: "before" },
            { idx: 3, chunk_id: "d1#3", content: "after" },
          ],
        },
        {
          document_id: "d2",
          idx: 0,
          content: "text only",
          context: null,
          metadata: null,
          title: "Other",
          score: 0.01,
          similarity: null,
        },
      ],
    });

    const hits = await createKnowledge({ transport })
      .search({ organizationId: "o1", query: "leave", audience: "internal" })
      .orThrow();

    expect(hits[0]).toMatchObject({
      context: "Handbook > Leave",
      language: "english",
      source: "handbook.md",
      collectionId: "c1",
      similarity: 0.66,
      neighbours: [
        { index: 1, chunkId: "d1#1", content: "before" },
        { index: 3, chunkId: "d1#3", content: "after" },
      ],
    });
    expect(hits[1]).toMatchObject({
      context: undefined,
      similarity: undefined,
      collectionId: undefined,
    });
    expect(hits[1]).not.toHaveProperty("neighbours");
  });
});

describe("prepareChunks", () => {
  it("gives each chunk the title and its heading as context", () => {
    const text = "# Leave\nTwenty five days.\n\n# Handbook\nRead it all.";
    const chunks = chunk(text, { size: 26, overlap: 0 });

    const ready = headingContext({
      // SAFETY: headingContext reads only the title.
      document: { title: "Handbook" } as never,
      text,
      chunks: [...chunks, { content: "kept", context: "mine" }],
    });

    expect(ready.map((item) => item.context)).toEqual([
      "Handbook > Leave",
      "Handbook",
      "mine",
    ]);
  });

  it("runs before the chunks are written, for text and for a queued file", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_document: () => documentRow({ title: "Handbook" }),
      get_knowledge_document: () =>
        documentRow({ file_id: "f1", title: "Handbook" }),
      write_knowledge_chunks: () => documentRow(),
    });

    const read = vi.fn(() =>
      AsyncResult.ok({
        // SAFETY: the block reads only the file's id, name and media type.
        file: {
          id: "f1",
          filename: "notes.md",
          mediaType: "text/markdown",
        } as AiFile,
        data: new TextEncoder().encode("# Leave\nTwenty five days."),
      }),
    );

    const seen: string[] = [];

    const knowledge = createKnowledge({
      transport,
      // SAFETY: the block calls only files.read.
      files: { files: { read } } as unknown as AiFiles,
      prepareChunks: (input) => {
        seen.push(input.document.title, input.text);

        return headingContext(input).map((item) => ({
          ...item,
          language: "english",
        }));
      },
    });

    await knowledge.ingest
      .text({
        organizationId: "o1",
        document: { title: "Handbook", text: "# Leave\nTwenty five days." },
      })
      .orThrow();

    expect(seen).toEqual(["Handbook", "# Leave\nTwenty five days."]);
    expect(calls.at(-1)).toMatchObject({
      fn: "write_knowledge_chunks",
      args: {
        chunks: {
          items: [
            {
              content: "# Leave\nTwenty five days.",
              context: "Handbook > Leave",
              language: "english",
            },
          ],
        },
      },
    });

    // SAFETY: the handler reads only attempts and maxAttempts.
    const job = { attempts: 1, maxAttempts: 2 } as never;

    await knowledge.ingestJob()(
      { document_id: "d1" },
      job,
      new AbortController().signal,
    );

    expect(calls.at(-1)).toMatchObject({
      fn: "write_knowledge_chunks",
      args: { chunks: { items: [{ context: "Handbook > Leave" }] } },
    });
  });

  it("returns the error a failing prepareChunks throws", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_document: () => documentRow(),
    });

    const result = await createKnowledge({
      transport,
      prepareChunks: () => Promise.reject(new Error("no context model")),
    }).ingest.text({
      organizationId: "o1",
      document: { title: "Notes", text: "alpha" },
    });

    expect(result.ok).toBe(false);
    expect(JSON.stringify(result)).toContain("no context model");
    expect(calls.map((call) => call.fn)).toEqual(["create_knowledge_document"]);
  });
});

describe("knowledge collections", () => {
  it("creates, updates, lists and removes collections", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_collection: () => collectionRow(),
      update_knowledge_collection: () =>
        collectionRow({ visibility: "unknown", priority: null }),
      list_knowledge_collections: () => [
        collectionRow(),
        collectionRow({ id: "c2", tenant_id: null }),
      ],
      delete_knowledge_collection: () => true,
    });

    const { collections } = createKnowledge({ transport });

    const created = await collections
      .create({
        organizationId: "o1",
        collection: {
          name: "Handbook",
          visibility: "restricted",
          priority: 2,
          audience: "customer",
        },
      })
      .orThrow();

    expect(created.audience).toBe("internal");
    expect(calls[0]?.args).toMatchObject({ audience: "customer" });

    expect(created).toMatchObject({
      id: "c1",
      organizationId: "o1",
      description: undefined,
      visibility: "restricted",
      priority: 2,
    });
    expect(calls[0]?.args).toMatchObject({
      tenant: "o1",
      name: "Handbook",
      visibility: "restricted",
      priority: 2,
    });

    const updated = await collections
      .update({ collectionId: "c1", patch: { visibility: "disabled" } })
      .orThrow();

    expect(updated).toMatchObject({ visibility: "disabled", priority: 0 });
    expect(calls[1]?.args).toEqual({
      collection_id: "c1",
      patch: { visibility: "disabled" },
    });

    const listed = await collections.list("o1").orThrow();

    expect(listed.map((row) => row.organizationId)).toEqual(["o1", undefined]);
    expect(await collections.remove("c1").orThrow()).toBe(true);
  });

  it("grants and revokes users and teams", async () => {
    const { transport, calls } = fakeTransport({
      set_knowledge_collection_grant: () => true,
      list_knowledge_collection_grants: () => [
        { user_id: "u2", team_id: null, created_at: AT },
        { user_id: null, team_id: "t1", created_at: AT },
      ],
    });

    const { collections } = createKnowledge({ transport });

    await collections
      .grant({ collectionId: "c1", to: { userId: "u2" } })
      .orThrow();
    await collections
      .revoke({ collectionId: "c1", from: { teamId: "t1" } })
      .orThrow();

    expect(calls.map((call) => call.args)).toEqual([
      { collection_id: "c1", user_id: "u2", granted: true },
      { collection_id: "c1", team_id: "t1", granted: false },
    ]);

    const grants = await collections.grants("c1").orThrow();

    expect(grants).toEqual([
      { userId: "u2", teamId: undefined, createdAt: expect.anything() },
      { userId: undefined, teamId: "t1", createdAt: expect.anything() },
    ]);
  });

  it("passes collections to documents and search", async () => {
    const { transport, calls } = fakeTransport({
      create_knowledge_document: () =>
        documentRow({ collection_id: "c1", tenant_id: null, owner_id: null }),
      list_knowledge_documents: () => [],
      knowledge_search: () => [],
    });

    const knowledge = createKnowledge({ transport });

    const doc = await knowledge.documents
      .create({
        organizationId: "o1",
        document: {
          title: "Policy",
          scope: "organization",
          collectionId: "c1",
        },
      })
      .orThrow();

    expect(doc).toMatchObject({
      collectionId: "c1",
      organizationId: undefined,
      ownerId: undefined,
    });
    expect(calls[0]?.args).toMatchObject({ collection_id: "c1" });

    await knowledge.documents
      .list({ organizationId: "o1", collectionId: "c1" })
      .orThrow();

    expect(calls[1]?.args).toMatchObject({ collection_id: "c1" });

    await knowledge
      .search({
        organizationId: "o1",
        audience: "internal",
        query: { text: "leave" },
        collections: ["c1"],
      })
      .orThrow();

    expect(calls[2]?.args).toMatchObject({ collections: ["c1"] });
  });
});

describe("search hits under sql.tenantColumn", () => {
  it("reads the tenant of a hit from tenant_id too", async () => {
    const { transport } = fakeTransport({
      knowledge_search: () => [
        {
          document_id: "a",
          idx: 0,
          content: "a",
          metadata: null,
          title: "a",
          score: 0.1,
          tenant_id: "o1",
        },
      ],
    });

    const hits = await createKnowledge({ transport })
      .search({
        organizationId: "o1",
        audience: "internal",
        query: { text: "x" },
      })
      .orThrow();

    expect(hits[0]?.organizationId).toBe("o1");
  });
});

describe("embedding model counts, invalidation and stale status", () => {
  it("counts embedded documents by model, invalidates vectors and decodes stale status", async () => {
    const { transport, calls } = fakeTransport({
      count_knowledge_embedded_by_model: () => [
        { model: "text-embedding-3-small", documents: 3 },
        { model: null, documents: 1 },
      ],
      invalidate_knowledge_embeddings: () => ({ documents: 3, chunks: 12 }),
      get_knowledge_document: () => ({
        id: "d1",
        organization_id: "o1",
        owner_id: "u1",
        scope: "organization",
        scope_id: null,
        title: "Guide",
        metadata: { platformReembed: true },
        status: "stale",
        chunk_count: 4,
        created_at: "2026-01-01T00:00:00Z",
        updated_at: "2026-01-02T00:00:00Z",
      }),
    });

    const knowledge = createKnowledge({ transport });

    const counts = await knowledge
      .countEmbeddedByModel({ organizationId: "o1" })
      .orThrow();

    expect(counts).toEqual([
      { model: "text-embedding-3-small", documents: 3 },
      { model: null, documents: 1 },
    ]);
    expect(calls[0]).toEqual({
      fn: "count_knowledge_embedded_by_model",
      args: { tenant: "o1" },
    });

    const cleared = await knowledge
      .invalidateEmbeddings({
        organizationId: "o1",
        sourceModel: "text-embedding-3-small",
        targetModel: "text-embedding-3-large",
      })
      .orThrow();

    expect(cleared).toEqual({ documents: 3, chunks: 12 });
    expect(calls[1]).toEqual({
      fn: "invalidate_knowledge_embeddings",
      args: {
        tenant: "o1",
        source_model: "text-embedding-3-small",
        target_model: "text-embedding-3-large",
      },
    });

    const doc = await knowledge.documents.get("d1").orThrow();

    expect(doc.status).toBe("stale");
  });
});
