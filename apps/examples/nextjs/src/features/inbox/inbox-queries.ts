import { tenantOf } from "better-supabase/next";
import { cacheTag } from "next/cache";
import "server-only";

import { tags } from "@/lib/supabase/generated.tags";
import { bsbShell } from "@/lib/supabase/server-shell";

import type { ConversationPage, ConversationRow } from "./inbox-types";

import { inboxReads } from "./inbox-reads";
import { toConversationRow } from "./inbox-types";

/** The open conversations of the active organization, newest activity first. */
export async function getConversations(): Promise<ConversationPage> {
  "use cache: private";
  const { session, db } = await bsbShell.cached();
  cacheTag(tags.inbox());
  const tenant = tenantOf(session);

  if (!tenant) {
    return { items: [], nextCursor: null };
  }

  const page = await inboxReads(db).page({ tenant, limit: 40 });

  if (!page.ok) {
    throw new Error(page.error.message);
  }

  return { items: page.data.items, nextCursor: page.data.nextCursor };
}

/** What sits beside a thread: the conversation and the contact's history. */
export interface ConversationContext {
  readonly conversation: ConversationRow;
  readonly history: readonly ConversationRow[];
}

/**
 * The conversation's contact and their earlier conversations, newest first.
 * `null` when the caller cannot read the conversation.
 */
export async function getConversationContext(
  conversationId: string,
): Promise<ConversationContext | null> {
  "use cache: private";
  const { session, db } = await bsbShell.cached();
  cacheTag(tags.inbox());
  const tenant = tenantOf(session);

  const foundResult =
    await db.inbox.conversations.getConversation(conversationId);

  if (!foundResult.ok && foundResult.error.code === "not_found") {
    return null;
  }

  if (!foundResult.ok) {
    throw new Error(foundResult.error.message);
  }

  const found = foundResult.data;

  if (!tenant) {
    return null;
  }

  const { items: earlier } = await db.inbox.conversations
    .page({
      organizationId: tenant,
      filters: { contactId: [found.contactId], status: ["all"] },
      limit: 6,
    })
    .orThrow();

  return {
    conversation: toConversationRow(found),
    history: earlier
      .filter((conversation) => conversation.id !== found.id)
      .map(toConversationRow),
  };
}
