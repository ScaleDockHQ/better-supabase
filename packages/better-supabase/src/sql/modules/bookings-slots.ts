import type { Parts } from "./bookings-public.ts";

import { AUTH_ROLE_SERVICE, recordGuard } from "../record-guard.ts";
import { fail, serviceGrant, userGrant } from "../shared.ts";
import { hostBusy, slotsJson } from "./bookings-public.ts";

export const resourceMissing: string = fail(
  "BOOKING_RESOURCE_NOT_FOUND",
  "resource not found",
  "P0002",
);

export const serviceMissing: string = fail(
  "BOOKING_SERVICE_NOT_FOUND",
  "service not found",
  "P0002",
);

/**
 * After a lookup by id: a caller who can't see the record gets `missing`, as
 * for an id that doesn't exist. Resources and services are seen with
 * bookings.read or bookings.create, as their select policies decide; exceptions
 * with bookings.read alone (`readOnly`).
 */
export function seen(
  p: Parts,
  tenant: string,
  missing: string,
  readOnly = false,
): string {
  return recordGuard({
    scope: p.scope,
    tenant,
    read: {
      test: (scope) =>
        readOnly
          ? p.scope.can(scope, p.read)
          : `(${p.scope.can(scope, p.read)} or ${p.scope.can(scope, p.create)})`,
    },
    missing,
    forbidden: missing,
    service: AUTH_ROLE_SERVICE,
  });
}

/** `booking_slots`, the open slots for a party, and `available_slots`. */
export function slots(p: Parts): string {
  const { ctx, r, av, x, s, lk } = p;
  const fn = (name: string) => ctx.fn(name);

  return `
-- The open slots of a service in [range_start, range_end) for a party: for
-- each resource of the service's kinds, its weekly hours in its own time zone,
-- plus the exceptions that open it, minus the ones that close it. Slots start
-- at the opening time and every step (default the duration) after it, no
-- earlier than min_notice from now and no later than horizon from now. A slot
-- is open while the resource's free seats, buffers included, seat the party;
-- when they don't, the free seats of its linked resources that are open then
-- join it (combined). A resource with a host and check_busy also needs the
-- host free in the calendar (events, out of office, focus time, leave) over
-- the slot and its buffers. local_start is the start in tz (default the
-- resource's zone).
drop function if exists ${fn("booking_slots")}(uuid, timestamptz, timestamptz, text, uuid);
create or replace function ${fn("booking_slots")}(service uuid, range_start timestamptz, range_end timestamptz, tz text, only_resource uuid, party integer default 1)
returns table (resource_id uuid, starts_at timestamptz, ends_at timestamptz, local_start timestamp, seats integer, combined uuid[])
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_service record;
  v_resource record;
  v_linked record;
  v_open tstzmultirange;
  v_window tstzrange;
  v_floor timestamptz;
  v_ceiling timestamptz;
  v_step interval;
  v_at timestamptz;
  v_block tstzrange;
  v_free integer;
  v_more integer;
  v_combined uuid[];
  v_party integer := coalesce(booking_slots.party, 1);
  v_busy tstzmultirange := '{}'::tstzmultirange;
begin
  select sv.${s("tenant")} as tenant, sv.${s("duration")} as duration, sv.${s("bufferBefore")} as before, sv.${s("bufferAfter")} as after,
      sv.${s("resourceKinds")} as kinds, sv.${s("step")} as step, sv.${s("minNotice")} as notice, sv.${s("horizon")} as horizon, sv.${s("maxParty")} as max_party
    into v_service
    from ${p.services} sv where sv.${s("id")} = booking_slots.service and sv.${s("active")};
  if not found or booking_slots.range_end is null or booking_slots.range_start is null or v_party < 1 or v_party > v_service.max_party then
    return;
  end if;
  v_step := coalesce(v_service.step, v_service.duration);
  v_floor := greatest(booking_slots.range_start, now() + v_service.notice);
  v_ceiling := case when v_service.horizon is null then 'infinity'::timestamptz else now() + v_service.horizon end;
  for v_resource in
    select rs.${r("id")} as id, rs.${r("tz")} as tz, rs.${r("capacity")} as capacity${hostBusy(p) ? `, case when rs.${r("checkBusy")} then rs.${r("host")} end as host` : ""}
    from ${p.resources} rs
    where rs.${r("tenant")} = v_service.tenant and rs.${r("active")}
      and (cardinality(v_service.kinds) = 0 or rs.${r("kind")} = any (v_service.kinds))
      and (booking_slots.only_resource is null or rs.${r("id")} = booking_slots.only_resource)
    order by rs.${r("name")}, rs.${r("id")}
  loop
    select coalesce(range_agg(tstzrange((d.day + a.${av("startsAt")}) at time zone v_resource.tz, (d.day + a.${av("endsAt")}) at time zone v_resource.tz)), '{}'::tstzmultirange)
      into v_open
      from (
        select g::date as day
        from generate_series((v_floor at time zone v_resource.tz)::date - 1, (booking_slots.range_end at time zone v_resource.tz)::date, interval '1 day') g
      ) d
      join ${p.availability} a on a.${av("resource")} = v_resource.id and a.${av("weekday")} = extract(isodow from d.day)::integer;
    v_open := v_open + coalesce((select range_agg(e.${x("during")}) from ${p.exceptions} e where e.${x("resource")} = v_resource.id and e.${x("available")}), '{}'::tstzmultirange);
    v_open := v_open - coalesce((select range_agg(e.${x("during")}) from ${p.exceptions} e where e.${x("resource")} = v_resource.id and not e.${x("available")}), '{}'::tstzmultirange);${hostBusy(p) ? `\n    ${hostBusy(p)}` : ""}
    for v_window in select w from unnest(v_open) w loop
      v_at := lower(v_window);
      if v_at < v_floor then
        v_at := v_at + ceil(extract(epoch from (v_floor - v_at)) / extract(epoch from v_step)) * v_step;
      end if;
      while v_at + v_service.duration <= upper(v_window) and v_at + v_service.duration <= booking_slots.range_end and v_at <= v_ceiling loop
        v_block := tstzrange(v_at - v_service.before, v_at + v_service.duration + v_service.after);
        v_free := cardinality(${fn("booking_free_seats")}(v_resource.id, v_block));
        v_combined := '{}'::uuid[];
        if v_free > 0 and v_free < v_party and not (v_busy && v_block) then
          for v_linked in
            select lk.${lk("linked")} as id from ${p.links} lk join ${p.resources} lr on lr.${r("id")} = lk.${lk("linked")}
            where lk.${lk("resource")} = v_resource.id and lr.${r("active")}
            order by lr.${r("name")}, lr.${r("id")}
          loop
            continue when not ${fn("booking_resource_open")}(v_linked.id, tstzrange(v_at, v_at + v_service.duration));
            v_more := cardinality(${fn("booking_free_seats")}(v_linked.id, v_block));
            continue when v_more = 0;
            v_combined := v_combined || v_linked.id;
            v_free := v_free + v_more;
            exit when v_free >= v_party;
          end loop;
        end if;
        if v_free >= v_party and not (v_busy && v_block) then
          resource_id := v_resource.id;
          starts_at := v_at;
          ends_at := v_at + v_service.duration;
          local_start := v_at at time zone coalesce(booking_slots.tz, v_resource.tz);
          seats := v_free;
          combined := v_combined;
          return next;
        end if;
        v_at := v_at + v_step;
      end loop;
    end loop;
  end loop;
end;
$$;
${serviceGrant(`${fn("booking_slots")}(uuid, timestamptz, timestamptz, text, uuid, integer)`)}

drop function if exists ${fn("available_slots")}(uuid, timestamptz, timestamptz, text, uuid);
create or replace function ${fn("available_slots")}(service uuid, range_start timestamptz, range_end timestamptz, tz text default null, resource uuid default null, party integer default 1)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
begin
  select ${s("tenant")} into v_tenant from ${p.services} where ${s("id")} = available_slots.service;
  if not found then
    ${serviceMissing}
  end if;
  ${seen(p, "v_tenant", serviceMissing)}
  if available_slots.tz is not null and not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = available_slots.tz) then
    ${fail("BOOKING_TZ_INVALID", "tz must be an IANA time zone", "22023")}
  end if;
  if available_slots.range_end - available_slots.range_start > interval '62 days' then
    ${fail("BOOKING_RANGE_INVALID", "ask for at most 62 days of slots", "22023")}
  end if;
  return ${slotsJson(fn("booking_slots"), "available_slots.service", "available_slots.range_start", "available_slots.range_end", "available_slots.tz", "available_slots.resource", "available_slots.party")};
end;
$$;
${userGrant(`${fn("available_slots")}(uuid, timestamptz, timestamptz, text, uuid, integer)`)}
`;
}
