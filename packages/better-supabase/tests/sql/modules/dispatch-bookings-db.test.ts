import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OWNER = "22222222-2222-4222-8222-222222222222";
const TECH = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

const SEED = `
insert into auth.users (id) values ('${OWNER}'), ('${TECH}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${OWNER}', 'owner'), ('${TENANT}', '${TECH}', 'member');
`;

const BOOT = { timeout: 120_000 };

/** Runs plpgsql, as the dispatcher (the owner) and as the technician. */
const script = (body: string): string => `
do $$
declare
  v_order jsonb;
  v_id uuid;
  v_b1 uuid;
  v_b2 uuid;
  v_row jsonb;
  v_post jsonb;
begin
  perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${OWNER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end;
$$;
`;

const AS_TECH = `
  perform set_config('request.jwt.claims', '{"sub":"${TECH}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${TECH}', true);
`;

const AS_OWNER = `
  perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${OWNER}', true);
`;

describe("dispatch bookings in Postgres", BOOT, () => {
  it("follows bookings, keeps a journal and posts once", async () => {
    const files = renderBlocks([
      "memberships",
      "permissions",
      "organizations",
      "outbox",
      "dispatch",
    ]);

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...files
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        SEED,
        script(`
  v_order := better_supabase.create_work_order('${TENANT}', 'Install the heat pump');
  v_id := (v_order ->> 'id')::uuid;

  v_row := better_supabase.create_dispatch_booking(v_id, '${TECH}', '2030-02-04 09:00:00+00', '2030-02-04 11:00:00+00');
  v_b1 := (v_row ->> 'id')::uuid;
  v_row := better_supabase.get_work_order(v_id);
  assert v_row ->> 'status' = 'scheduled' and v_row ->> 'technicianId' = '${TECH}', 'the first booking schedules the work order';

  begin
    perform better_supabase.create_dispatch_booking(v_id, '${TECH}', '2030-02-04 10:00:00+00', '2030-02-04 12:00:00+00');
    assert false, 'an overlapping booking is refused';
  exception when sqlstate '23P01' then null;
  end;

  v_row := better_supabase.create_dispatch_booking(v_id, '${TECH}', '2030-02-05 09:00:00+00');
  v_b2 := (v_row ->> 'id')::uuid;
  assert (v_row ->> 'endsAt')::timestamptz = '2030-02-05 10:00:00+00', 'the default duration applies';
  assert better_supabase.get_work_order_progress(v_id) ->> 'progress' = 'scheduled', 'two booked visits are scheduled';

${AS_TECH}
  begin
    perform better_supabase.create_dispatch_booking(v_id, '${TECH}', '2030-02-06 09:00:00+00');
    assert false, 'a technician cannot book';
  exception when sqlstate 'P0002' then null;
  end;
  perform better_supabase.set_dispatch_booking_status(v_b1, 'en_route');
  assert better_supabase.get_work_order(v_id) ->> 'status' = 'en_route', 'the work order is en route while its visit is';
  begin
    perform better_supabase.set_dispatch_booking_status(v_b1, 'completed');
    assert false, 'a booking is completed only from on site';
  exception when sqlstate '55000' then null;
  end;
  perform better_supabase.set_dispatch_booking_status(v_b1, 'on_site');
  assert better_supabase.get_work_order(v_id) ->> 'status' = 'on_site', 'the work order is on site while its visit is';

  perform better_supabase.record_booking_journal(v_b1, 'travel', '2030-02-04 08:30:00+00', '2030-02-04 09:00:00+00');
  v_row := better_supabase.record_booking_journal(v_b1, 'working', '2030-02-04 09:05:00+00', '2030-02-04 10:35:00+00');
  assert (v_row ->> 'billable')::boolean, 'working time is billable by default';
  v_row := better_supabase.record_booking_journal(v_b1, 'break', '2030-02-04 10:00:00+00', '2030-02-04 10:15:00+00');
  assert not (v_row ->> 'billable')::boolean, 'a break is not billable by default';
  begin
    perform better_supabase.record_booking_journal(v_b1, 'break', '2030-02-04 10:00:00+00', '2030-02-04 10:15:00+00', true);
    assert false, 'a billable break is refused without billableBreaks';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform better_supabase.record_booking_journal(v_b1, 'working', '2030-02-04 10:00:00+00', '2030-02-04 09:00:00+00');
    assert false, 'a journal entry ends after it starts';
  exception when sqlstate '22023' then null;
  end;
  assert jsonb_array_length(better_supabase.list_booking_journals(v_b1)) = 3, 'the journal lists its entries';

  perform better_supabase.set_dispatch_booking_status(v_b1, 'completed');
  v_row := better_supabase.get_work_order(v_id);
  assert v_row ->> 'status' = 'scheduled' and v_row ->> 'startsAt' is not null, 'the work order waits in the next visit''s slot';
  begin
    perform better_supabase.post_work_order(v_id);
    assert false, 'a technician cannot post';
  exception when sqlstate 'P0002' then null;
  end;
  perform better_supabase.record_work_order_part(v_id, 'Heat pump', 1);

${AS_OWNER}
  assert better_supabase.get_work_order_progress(v_id) ->> 'progress' = 'in_progress', 'one completed and one scheduled booking read as in progress';
  begin
    perform better_supabase.post_work_order(v_id);
    assert false, 'only a done work order is posted';
  exception when sqlstate '55000' then null;
  end;

${AS_TECH}
  perform better_supabase.set_dispatch_booking_status(v_b2, 'on_site');
  v_row := better_supabase.set_dispatch_booking_status(v_b2, 'completed', 'Commissioned', true);
  assert (v_row ->> 'completesWorkOrder')::boolean, 'the last visit completes the work order';
  assert better_supabase.get_work_order(v_id) ->> 'status' = 'done', 'the work order is done';

${AS_OWNER}
  assert better_supabase.get_work_order_progress(v_id) ->> 'progress' = 'completed', 'the progress is completed';
  assert better_supabase.get_work_order_progress(v_id) ->> 'billableMinutes' = '120', 'working and travel time are billable, the break is not';
  v_post := better_supabase.post_work_order(v_id);
  assert (v_post ->> 'created')::boolean, 'the first post writes the posting';
  assert jsonb_array_length(v_post -> 'lines') = 3, 'two kinds of time and one part';
  assert (v_post #>> '{lines,0,kind}') = 'labor' and (v_post #>> '{lines,0,minutes}') = '90', 'labor is 90 minutes';
  assert (v_post #>> '{lines,1,kind}') = 'travel' and (v_post #>> '{lines,1,minutes}') = '30', 'travel is 30 minutes';
  assert (v_post #>> '{lines,2,type}') = 'part' and (v_post #>> '{lines,2,name}') = 'Heat pump', 'the part is a line';
  v_row := better_supabase.post_work_order(v_id);
  assert v_row ->> 'id' = v_post ->> 'id' and not (v_row ->> 'created')::boolean, 'posting twice returns the same posting';
  assert (select count(*) from better_supabase.work_order_postings) = 1, 'posting twice does not duplicate lines';
  begin
    perform better_supabase.record_booking_journal(v_b2, 'working', '2030-02-05 09:00:00+00', '2030-02-05 09:30:00+00');
    assert false, 'a posted work order takes no more time';
  exception when sqlstate '55000' then null;
  end;
  begin
    perform better_supabase.record_work_order_part(v_id, 'Late part');
    assert false, 'a posted work order takes no more parts';
  exception when sqlstate '55000' then null;
  end;
  assert (select array_agg(distinct type order by type) from better_supabase.outbox_events
    where type like 'dispatch_booking.%' or type = 'work_order.posted')
    = array['dispatch_booking.created', 'dispatch_booking.status_changed', 'work_order.posted'], 'every booking change records an event';
`),
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
