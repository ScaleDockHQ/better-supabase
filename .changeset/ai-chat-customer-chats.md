---
"better-supabase": minor
---

An ai-chat chat can be about one record, such as a customer: `subject` on `chats.create` sets `subject_type` and `subject_id`, the block's `on` limits the record types, `subjectColumns` gives them typed foreign keys and `chats.listForSubject` lists the chats about a record. With the contacts block installed, a contact can take part in a chat as `{ kind: "contact", contactId }`. Run `better-supabase upgrade` and generate a migration: the upgrade adds `ai_chats.subject_type`, `ai_chats.subject_id` and `ai_chat_participants.contact_id`.
