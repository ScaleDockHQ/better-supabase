---
"better-supabase": minor
---

Text a model wrote can say so. Content entries and posts take `aiOrigin: { model, generatedAt }`, and `aiOrigin: { reviewed: true }` records the signed-in user as its reviewer until the text changes. Public reads of content return the times without the model or the reviewer, and `articleJsonLd` and `discussionForumPostingJsonLd` write the schema.org `digitalSourceType`. In a chat, `aiChat.notices.record({ chatId, version })` keeps a receipt that a person was shown your AI notice, which an agent or OAuth client can't do for them, and `aiOriginOfMessage(message)` turns an answer into an `aiOrigin`. Run `better-supabase upgrade` and create a migration for the new columns, the table `ai_notice_receipts` and the functions `record_ai_notice` and `list_ai_notices`.
