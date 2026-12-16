-- The leaky edit_note goes; archive_note stays and is reported.
drop function if exists api.edit_note(uuid, text);
drop table if exists public.note_drafts;
