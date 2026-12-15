import type { Embedder, Knowledge } from "better-supabase/blocks/knowledge";

import "server-only";
import type { Memory } from "better-supabase/blocks/memory";
import type { RpcClient } from "better-supabase/blocks/organizations";

import { embedWith } from "better-supabase/ai-sdk/embeddings";
import { createKnowledge } from "better-supabase/blocks/knowledge";
import { createMemory } from "better-supabase/blocks/memory";
import { rpcTransport } from "better-supabase/blocks/organizations";

import { env } from "@/env";
import { blockConfig } from "@/lib/supabase/blocks.config";
import { bsbShell as bsb } from "@/lib/supabase/server-shell";

import { demoEmbedder } from "./demo-embedder";

/** The API schema `gen` wrote for the knowledge block. */
const API_SCHEMA = blockConfig.knowledge.api;

let embedderInstance: Embedder | undefined;

/** The gateway's embedding model, or the demo embedder without a key. */
function embedder(): Embedder {
  embedderInstance ??= env.AI_GATEWAY_API_KEY
    ? embedWith("openai/text-embedding-3-small")
    : demoEmbedder;

  return embedderInstance;
}

const service = () => rpcTransport(bsb.admin().$client, { schema: API_SCHEMA });

/** The knowledge block acting as the caller; the service role writes embeddings. */
export function knowledge(supabase: RpcClient): Knowledge {
  return createKnowledge({
    transport: rpcTransport(supabase, { schema: API_SCHEMA }),
    service: service(),
    schema: API_SCHEMA,
    embedder: embedder(),
  });
}

/** The knowledge block as the service role, for jobs that act for nobody. */
export function createServiceKnowledge(): Knowledge {
  return createKnowledge({
    transport: service(),
    service: service(),
    schema: API_SCHEMA,
    embedder: embedder(),
  });
}

/** The memory block acting as the caller. */
export function memory(supabase: RpcClient): Memory {
  return createMemory({
    transport: rpcTransport(supabase, { schema: API_SCHEMA }),
    service: service(),
    schema: API_SCHEMA,
    embedder: embedder(),
  });
}
