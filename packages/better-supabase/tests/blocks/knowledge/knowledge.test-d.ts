import { describe, expectTypeOf, it } from "vitest";

import type {
  Embedder,
  EmbedResult,
  KnowledgeHit,
} from "../../../src/blocks/knowledge/index.ts";

describe("knowledge types", () => {
  it("requires embedder v2", () => {
    expectTypeOf<Embedder["apiVersion"]>().toEqualTypeOf<2>();
    expectTypeOf<EmbedResult["embeddings"]>().toEqualTypeOf<
      readonly (readonly number[])[]
    >();
  });

  it("types the hit ids", () => {
    expectTypeOf<KnowledgeHit["chunkId"]>().toBeString();
    expectTypeOf<KnowledgeHit["organizationId"]>().toEqualTypeOf<
      string | undefined
    >();
  });
});
