-- Regression fixture (must not fire BS125): gates missing records and
-- unauthorized tenants behind the same P0002 error so another organization's
-- id cannot be distinguished from a nonexistent id.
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

  if v_org is null or not public.has_permission(v_org, 'items.read') then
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
