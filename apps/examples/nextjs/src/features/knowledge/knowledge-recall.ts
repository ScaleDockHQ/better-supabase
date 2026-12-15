import "server-only";
import type { KnowledgeRecall } from "better-supabase/blocks/knowledge";

import { createServiceKnowledge } from "./knowledge-server";

/** The share of the true neighbours a search has to find, in basis points. */
const MIN_RECALL_BPS = 9500;

export interface RecallReport {
  readonly measured: KnowledgeRecall;
  readonly ok: boolean;
}

/**
 * Compares the vector index of the knowledge block with an exact search. A
 * table small enough to be searched exactly has nothing to check.
 */
export async function checkKnowledgeRecall(): Promise<RecallReport> {
  const measured = await createServiceKnowledge()
    .recallProbe({ sample: 100 })
    .orThrow();

  return {
    measured,
    ok: !measured.indexUsed || (measured.recallBps ?? 0) >= MIN_RECALL_BPS,
  };
}
