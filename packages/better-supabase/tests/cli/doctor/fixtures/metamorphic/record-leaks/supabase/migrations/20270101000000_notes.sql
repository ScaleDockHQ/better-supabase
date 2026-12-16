create table public.notes (id uuid primary key, organization_id uuid, body text);

create or replace function api.edit_note(note uuid, body text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select n.organization_id into v_org from public.notes n where n.id = edit_note.note;
  if v_org is null then
    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';
  end if;
  if not public.has_permission(v_org, 'notes.write') then
    raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';
  end if;
  update public.notes set body = edit_note.body where id = edit_note.note;
end $$;
grant execute on function api.edit_note(uuid, text) to authenticated;

create or replace function api.archive_note(note uuid, body text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select n.organization_id into v_org from public.notes n where n.id = archive_note.note;
  if v_org is null then
    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';
  end if;
  if not public.has_permission(v_org, 'notes.write') then
    raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';
  end if;
  update public.notes set body = archive_note.body where id = archive_note.note;
end $$;
grant execute on function api.archive_note(uuid, text) to authenticated;
