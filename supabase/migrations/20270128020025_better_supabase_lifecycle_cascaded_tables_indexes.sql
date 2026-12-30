-- The tenant indexes of 20270128020024, built without blocking writes.
CREATE INDEX CONCURRENTLY activity_note_actions_tenant_idx ON better_supabase.activity_note_actions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY activity_notes_tenant_idx ON better_supabase.activity_notes USING btree (tenant_id);

CREATE INDEX CONCURRENTLY activity_recordings_tenant_idx ON better_supabase.activity_recordings USING btree (tenant_id);

CREATE INDEX CONCURRENTLY activity_transcript_segments_tenant_idx ON better_supabase.activity_transcript_segments USING btree (tenant_id);
