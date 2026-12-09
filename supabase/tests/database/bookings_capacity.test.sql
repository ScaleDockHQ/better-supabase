-- Booking capacity, combined resources, policies and the waitlist on the
-- fixture's access contract. The admin (…00a1) of Acme (…0001) manages
-- bookings; calls without a JWT stand for a customer (no manager rights),
-- which is how the public functions reach place_booking.
begin;
select plan(32);

select set_config('test.day', (date_trunc('day', now()) + interval '2 days')::text, true);
select set_config('test.at', (current_setting('test.day')::timestamptz + interval '10 hours')::text, true);

-- An arena of two linked halves with three seats each, and a party service.
insert into better_supabase.booking_resources (id, tenant_id, name, kind, capacity, tz) values
  ('00000000-0000-4000-8000-00000000d001', '00000000-0000-4000-8000-000000000001', 'Arena A', 'arena', 3, 'UTC'),
  ('00000000-0000-4000-8000-00000000d002', '00000000-0000-4000-8000-000000000001', 'Arena B', 'arena', 3, 'UTC'),
  ('00000000-0000-4000-8000-00000000d003', '00000000-0000-4000-8000-000000000001', 'Studio', 'studio', 1, 'UTC'),
  ('00000000-0000-4000-8000-00000000d004', '00000000-0000-4000-8000-000000000001', 'Room', 'room', 4, 'UTC');
insert into better_supabase.booking_availability (tenant_id, resource_id, weekday, starts_at, ends_at)
select '00000000-0000-4000-8000-000000000001', r, d, time '06:00', time '22:00'
from generate_series(1, 7) d,
  unnest(array['00000000-0000-4000-8000-00000000d001', '00000000-0000-4000-8000-00000000d002', '00000000-0000-4000-8000-00000000d003', '00000000-0000-4000-8000-00000000d004']::uuid[]) r;
insert into better_supabase.booking_services (id, tenant_id, name, duration, resource_kinds, max_party) values
  ('00000000-0000-4000-8000-00000000d101', '00000000-0000-4000-8000-000000000001', 'Arena game', interval '1 hour', '{arena}', 6),
  ('00000000-0000-4000-8000-00000000d102', '00000000-0000-4000-8000-000000000001', 'Class', interval '1 hour', '{studio}', 1),
  ('00000000-0000-4000-8000-00000000d103', '00000000-0000-4000-8000-000000000001', 'Session', interval '1 hour', '{studio}', 1),
  ('00000000-0000-4000-8000-00000000d104', '00000000-0000-4000-8000-000000000001', 'Table', interval '1 hour', '{room}', 4);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

-- Combined resources: a party of 4 fits only when the halves combine.
select is(
  jsonb_array_length(better_supabase.available_slots(
    '00000000-0000-4000-8000-00000000d101', current_setting('test.at')::timestamptz, current_setting('test.at')::timestamptz + interval '1 hour', null, '00000000-0000-4000-8000-00000000d001', 4)),
  0,
  'a party of 4 has no slot on a 3-seat half before the halves are linked'
);
select throws_ok(
  $$select better_supabase.hold_booking('00000000-0000-4000-8000-00000000d101', '00000000-0000-4000-8000-00000000d001',
    current_setting('test.at')::timestamptz, '{"name":"Ann"}', true, 4)$$,
  '23P01',
  'that time is not an open slot',
  'booking a party of 4 on one half fails'
);
select is(
  better_supabase.set_booking_resource_links('00000000-0000-4000-8000-00000000d001', array['00000000-0000-4000-8000-00000000d002']::uuid[]),
  1,
  'the two halves are linked'
);
select is(
  better_supabase.available_slots(
    '00000000-0000-4000-8000-00000000d101', current_setting('test.at')::timestamptz, current_setting('test.at')::timestamptz + interval '1 hour', null, '00000000-0000-4000-8000-00000000d001', 4) -> 0 -> 'combinedResourceIds',
  '["00000000-0000-4000-8000-00000000d002"]'::jsonb,
  'a party of 4 gets a slot that combines the linked half'
);
select set_config('test.party', better_supabase.hold_booking('00000000-0000-4000-8000-00000000d101', '00000000-0000-4000-8000-00000000d001',
  current_setting('test.at')::timestamptz, '{"name":"Ann"}', true, 4)::text, true);
select is(current_setting('test.party')::jsonb ->> 'partySize', '4', 'the first party of 4 is booked');
select is(
  (select count(*) from better_supabase.booking_seats where booking_id = (current_setting('test.party')::jsonb ->> 'id')::uuid and live),
  4::bigint,
  'it takes 4 seats across both halves'
);
select throws_ok(
  $$select better_supabase.hold_booking('00000000-0000-4000-8000-00000000d101', '00000000-0000-4000-8000-00000000d002',
    current_setting('test.at')::timestamptz, '{"name":"Ben"}', true, 4)$$,
  '23P01',
  null,
  'a second party of 4 does not fit in the 2 seats left'
);
select is(
  better_supabase.hold_booking('00000000-0000-4000-8000-00000000d101', '00000000-0000-4000-8000-00000000d002',
    current_setting('test.at')::timestamptz, '{"name":"Cy"}', true, 2) ->> 'status',
  'confirmed',
  'a party of 2 fills the arena'
);
select is(
  (select count(*) from better_supabase.booking_seats s join better_supabase.bookings b on b.id = s.booking_id
   where s.resource_id in ('00000000-0000-4000-8000-00000000d001', '00000000-0000-4000-8000-00000000d002') and s.live and b.status = 'confirmed'),
  6::bigint,
  'all 6 arena seats are taken'
);
select is(
  jsonb_array_length(better_supabase.available_slots(
    '00000000-0000-4000-8000-00000000d101', current_setting('test.at')::timestamptz, current_setting('test.at')::timestamptz + interval '1 hour', null, null, 1)),
  0,
  'the full arena has no slot left, even for one'
);

-- Policies: a deposit, a waitlist, a cancel window and a no-show fee.
select is(
  better_supabase.save_booking_policy('00000000-0000-4000-8000-00000000d102',
    '{"depositAmount":1500,"currency":"eur","unpaidHoldFor":"1 hour","waitlist":true}') ->> 'currency',
  'EUR',
  'a policy saves with its currency upper-cased'
);
select is(
  better_supabase.save_booking_policy('00000000-0000-4000-8000-00000000d103',
    '{"cancelWindow":"7 days","lateCancel":"refuse","noShowFee":500,"currency":"EUR"}') ->> 'lateCancel',
  'refuse',
  'a policy can refuse a late cancel'
);
select is(
  better_supabase.get_booking_policy('00000000-0000-4000-8000-00000000d104') ->> 'confirmation',
  'auto',
  'a service without a policy reads the defaults'
);

reset role;
select set_config('request.jwt.claims', '', true);

-- A customer's booking of a deposit service waits for the deposit.
select set_config('test.held', better_supabase.place_booking('00000000-0000-4000-8000-00000000d102', '00000000-0000-4000-8000-00000000d003',
  current_setting('test.at')::timestamptz, '{"name":"Al","email":"al@example.test"}', true, null)::text, true);
select is(current_setting('test.held')::jsonb ->> 'awaiting', 'deposit', 'a deposit policy holds the booking for its deposit');
select is(
  (select amount from better_supabase.booking_charges where booking_id = (current_setting('test.held')::jsonb ->> 'id')::uuid and kind = 'deposit' and status = 'due'),
  1500::bigint,
  'the deposit is a due charge'
);
set local role anon;
select throws_ok(
  $$select better_supabase.public_change_booking((current_setting('test.held')::jsonb ->> 'id')::uuid, current_setting('test.held')::jsonb ->> 'accessToken', 'confirmed')$$,
  'PT409',
  'the booking waits for its deposit',
  'the customer can''t confirm before the deposit is paid'
);
reset role;
select set_config('test.entry', better_supabase.add_booking_waitlist_entry('00000000-0000-4000-8000-00000000d102',
  current_setting('test.at')::timestamptz, '{"name":"Bo","email":"bo@example.test"}', 1, null, null)::text, true);
select is(current_setting('test.entry')::jsonb ->> 'status', 'waiting', 'the next customer joins the waitlist of the full slot');

-- The unpaid hold expires: the slot is freed and offered to the waitlist.
update better_supabase.bookings set hold_expires_at = now() - interval '1 second'
where id = (current_setting('test.held')::jsonb ->> 'id')::uuid;
select ok(better_supabase.expire_booking_holds() >= 1, 'the expired hold is cancelled');
select is(
  (select status from better_supabase.booking_charges where booking_id = (current_setting('test.held')::jsonb ->> 'id')::uuid),
  'void',
  'its unpaid deposit is void'
);
select is(
  (select status from better_supabase.booking_waitlist_entries where id = (current_setting('test.entry')::jsonb ->> 'id')::uuid),
  'offered',
  'the freed slot is offered to the first waitlisted customer'
);
select is(
  (select b.awaiting from better_supabase.bookings b join better_supabase.booking_waitlist_entries w on w.booking_id = b.id
   where w.id = (current_setting('test.entry')::jsonb ->> 'id')::uuid and b.status = 'hold'),
  'offer',
  'the offer holds the slot'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select set_config('test.token', better_supabase.issue_booking_waitlist_token((current_setting('test.entry')::jsonb ->> 'id')::uuid), true);
reset role;
select set_config('request.jwt.claims', '', true);
set local role anon;
select set_config('test.claimed', better_supabase.claim_booking_waitlist_offer(current_setting('test.token'))::text, true);
select is(current_setting('test.claimed')::jsonb ->> 'awaiting', 'deposit', 'a claimed offer follows the policy: it waits for the deposit');
select throws_ok(
  $$select better_supabase.claim_booking_waitlist_offer(current_setting('test.token'))$$,
  'P0002',
  'unknown or used offer',
  'a claim token works once'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  better_supabase.settle_booking_charge(
    (select id from better_supabase.booking_charges where booking_id = (current_setting('test.claimed')::jsonb ->> 'id')::uuid and kind = 'deposit'),
    'paid', 'pi_1') ->> 'status',
  'paid',
  'the app settles the deposit as paid'
);
select is(
  (select status from better_supabase.bookings where id = (current_setting('test.claimed')::jsonb ->> 'id')::uuid),
  'confirmed',
  'a paid deposit confirms the booking'
);
reset role;
select set_config('request.jwt.claims', '', true);

-- A cancel inside the window: refused, then charged once the policy says fee.
select set_config('test.session', better_supabase.place_booking('00000000-0000-4000-8000-00000000d103', '00000000-0000-4000-8000-00000000d003',
  current_setting('test.at')::timestamptz + interval '2 hours', '{"name":"Di"}', true, null)::text, true);
set local role anon;
select throws_ok(
  $$select better_supabase.public_change_booking((current_setting('test.session')::jsonb ->> 'id')::uuid, current_setting('test.session')::jsonb ->> 'accessToken', 'cancelled')$$,
  'PT409',
  'the booking can no longer be cancelled',
  'a cancel inside the window is refused'
);
reset role;
update better_supabase.booking_policies set late_cancel = 'fee', late_cancel_fee = 2000
where service_id = '00000000-0000-4000-8000-00000000d103';
set local role anon;
select is(
  better_supabase.public_change_booking((current_setting('test.session')::jsonb ->> 'id')::uuid, current_setting('test.session')::jsonb ->> 'accessToken', 'cancelled') ->> 'status',
  'cancelled',
  'with a fee policy the late cancel goes through'
);
reset role;
select is(
  (select amount from better_supabase.booking_charges where booking_id = (current_setting('test.session')::jsonb ->> 'id')::uuid and kind = 'late_cancel' and status = 'due'),
  2000::bigint,
  'and adds the late-cancel fee'
);

-- A no-show after the start adds the no-show fee.
select set_config('test.show', better_supabase.place_booking('00000000-0000-4000-8000-00000000d103', '00000000-0000-4000-8000-00000000d003',
  current_setting('test.at')::timestamptz + interval '4 hours', '{"name":"Ed"}', true, null)::text, true);
update better_supabase.bookings
set during = tstzrange(now() - interval '2 hours', now() - interval '1 hour'), blocked = tstzrange(now() - interval '2 hours', now() - interval '1 hour')
where id = (current_setting('test.show')::jsonb ->> 'id')::uuid;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select isnt(
  better_supabase.mark_booking_no_show((current_setting('test.show')::jsonb ->> 'id')::uuid) ->> 'noShowAt',
  null,
  'a manager marks the no-show'
);
reset role;
select is(
  (select amount from better_supabase.booking_charges where booking_id = (current_setting('test.show')::jsonb ->> 'id')::uuid and kind = 'no_show'),
  500::bigint,
  'the no-show fee is a due charge'
);

-- Auto-confirm up to half the seats; past that a booking waits for approval.
select set_config('request.jwt.claims', '', true);
insert into better_supabase.booking_policies (service_id, tenant_id, auto_confirm_percent)
values ('00000000-0000-4000-8000-00000000d104', '00000000-0000-4000-8000-000000000001', 50);
select is(
  better_supabase.place_booking('00000000-0000-4000-8000-00000000d104', '00000000-0000-4000-8000-00000000d004',
    current_setting('test.at')::timestamptz, '{"name":"Flo"}', true, null, 2) ->> 'status',
  'confirmed',
  'a party that keeps the room at half full is confirmed'
);
select is(
  better_supabase.place_booking('00000000-0000-4000-8000-00000000d104', '00000000-0000-4000-8000-00000000d004',
    current_setting('test.at')::timestamptz, '{"name":"Gus"}', true, null, 1) ->> 'awaiting',
  'approval',
  'the next one waits for approval and holds its seat'
);

select * from finish();
rollback;
