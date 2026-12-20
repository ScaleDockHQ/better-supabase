-- Regression fixture (must fire BS125): loads a row by id and raises P0002
-- for a missing record before checking the caller's tenant permission with
-- 42501, leaking whether the id exists in another organization.
create table public.items (
  id uuid primary key,
  organization_id uuid not null,
  title text not null
);

create or replace function public.rename_item(item_id uuid, next_title text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select i.organization_id into v_org
  from public.items i
  where i.id = rename_item.item_id;

  if v_org is null then
    raise exception 'item not found'
      using errcode = 'P0002', hint = 'ITEM_NOT_FOUND';
  end if;

  if not public.has_permission(v_org, 'items.write') then
    raise exception 'not allowed'
      using errcode = '42501', hint = 'ITEM_FORBIDDEN';
  end if;

  update public.items
  set title = rename_item.next_title
  where id = rename_item.item_id;
end;
$$;

grant execute on function public.rename_item(uuid, text) to authenticated;
