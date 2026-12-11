-- Dispatch bookings on the fixture's access contract: the admin (…00a1) of
-- Acme (…0001) books the member (…00a2) for two visits to one work order. The
-- member works the visits and keeps a journal, the work order follows its
-- bookings, and the admin posts it once. Globex (…00b1) sees nothing.
begin;
select plan(29);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.order', better_supabase.create_work_order('00000000-0000-4000-8000-000000000001', 'Install the heat pump')::text, true);
select set_config('test.b1', better_supabase.create_dispatch_booking(
  (current_setting('test.order')::jsonb ->> 'id')::uuid, '00000000-0000-4000-8000-0000000000a2', '2030-02-04 09:00:00+00', '2030-02-04 11:00:00+00'
)::text, true);

select is(
  better_supabase.get_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'status',
  'scheduled',
  'the first booking schedules the work order'
);
select is(
  better_supabase.get_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'technicianId',
  '00000000-0000-4000-8000-0000000000a2',
  'the work order shows the technician of its booking'
);
select throws_ok(
  format($$select better_supabase.create_dispatch_booking(%L, '00000000-0000-4000-8000-0000000000a2', '2030-02-04 10:00:00+00', '2030-02-04 12:00:00+00')$$, current_setting('test.order')::jsonb ->> 'id'),
  '23P01',
  'the technician already has a booking in that slot',
  'a technician''s bookings never overlap'
);
select throws_ok(
  format($$select better_supabase.create_dispatch_booking(%L, '00000000-0000-4000-8000-0000000000e9', '2030-02-04 10:00:00+00')$$, current_setting('test.order')::jsonb ->> 'id'),
  '22023',
  'the technician is not a member who can do field work here',
  'only a member who can do field work is booked'
);
select set_config('test.b2', better_supabase.create_dispatch_booking(
  (current_setting('test.order')::jsonb ->> 'id')::uuid, '00000000-0000-4000-8000-0000000000a2', '2030-02-05 09:00:00+00'
)::text, true);
select is(
  (current_setting('test.b2')::jsonb ->> 'endsAt')::timestamptz,
  '2030-02-05 10:00:00+00'::timestamptz,
  'a booking without an end takes the default duration'
);
select is(
  better_supabase.get_work_order_progress((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'progress',
  'scheduled',
  'two booked visits read as scheduled'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  format($$select better_supabase.create_dispatch_booking(%L, '00000000-0000-4000-8000-0000000000a2', '2030-02-06 09:00:00+00')$$, current_setting('test.order')::jsonb ->> 'id'),
  'P0002',
  'work order not found',
  'a member without dispatch.manage cannot book'
);
select is(
  better_supabase.set_dispatch_booking_status((current_setting('test.b1')::jsonb ->> 'id')::uuid, 'en_route') ->> 'status',
  'en_route',
  'the technician heads out'
);
select is(
  better_supabase.get_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'status',
  'en_route',
  'the work order is en route while its visit is'
);
select throws_ok(
  format($$select better_supabase.set_dispatch_booking_status(%L, 'completed')$$, current_setting('test.b1')::jsonb ->> 'id'),
  '55000',
  'a booking can''t move to that status from where it is',
  'a booking is completed only after the technician is on site'
);
select better_supabase.set_dispatch_booking_status((current_setting('test.b1')::jsonb ->> 'id')::uuid, 'on_site');

select better_supabase.record_booking_journal((current_setting('test.b1')::jsonb ->> 'id')::uuid, 'travel', '2030-02-04 08:30:00+00', '2030-02-04 09:00:00+00');
select is(
  better_supabase.record_booking_journal((current_setting('test.b1')::jsonb ->> 'id')::uuid, 'working', '2030-02-04 09:05:00+00', '2030-02-04 10:35:00+00') ->> 'billable',
  'true',
  'working time is billable by default'
);
select is(
  better_supabase.record_booking_journal((current_setting('test.b1')::jsonb ->> 'id')::uuid, 'break', '2030-02-04 10:00:00+00', '2030-02-04 10:15:00+00') ->> 'billable',
  'false',
  'a break is not billable by default'
);
select throws_ok(
  format($$select better_supabase.record_booking_journal(%L, 'break', '2030-02-04 10:00:00+00', '2030-02-04 10:15:00+00', true)$$, current_setting('test.b1')::jsonb ->> 'id'),
  '22023',
  'a break is billable only when billableBreaks is on',
  'a break is billable only when the price list says so'
);
select throws_ok(
  format($$select better_supabase.record_booking_journal(%L, 'working', '2030-02-04 10:00:00+00', '2030-02-04 09:00:00+00')$$, current_setting('test.b1')::jsonb ->> 'id'),
  '22023',
  'a journal entry is working, travel or break time that ends after it starts',
  'a journal entry ends after it starts'
);
select is(
  jsonb_array_length(better_supabase.list_booking_journals((current_setting('test.b1')::jsonb ->> 'id')::uuid)),
  3,
  'the booking lists its journal'
);

select better_supabase.set_dispatch_booking_status((current_setting('test.b1')::jsonb ->> 'id')::uuid, 'completed');
select is(
  better_supabase.get_work_order_progress((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'progress',
  'in_progress',
  'one completed and one scheduled booking read as in progress'
);
select is(
  better_supabase.get_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'status',
  'scheduled',
  'the work order waits for the next visit'
);
select throws_ok(
  format($$select better_supabase.post_work_order(%L)$$, current_setting('test.order')::jsonb ->> 'id'),
  'P0002',
  'work order not found',
  'a technician cannot post'
);
select better_supabase.record_work_order_part((current_setting('test.order')::jsonb ->> 'id')::uuid, 'Heat pump', 1);

select better_supabase.set_dispatch_booking_status((current_setting('test.b2')::jsonb ->> 'id')::uuid, 'on_site');
select is(
  better_supabase.set_dispatch_booking_status((current_setting('test.b2')::jsonb ->> 'id')::uuid, 'completed', 'Commissioned', true) ->> 'completesWorkOrder',
  'true',
  'the last visit completes the work order'
);
select is(
  better_supabase.get_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'status',
  'done',
  'the work order is done'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.get_work_order_progress((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'billableMinutes',
  '120',
  'the billable minutes are working and travel time, without the break'
);
select set_config('test.posting', better_supabase.post_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid)::text, true);
select is(
  current_setting('test.posting')::jsonb -> 'lines',
  (
    select jsonb_build_array(
      jsonb_build_object('type', 'time', 'kind', 'labor', 'technicianId', '00000000-0000-4000-8000-0000000000a2', 'seconds', 5400, 'minutes', 90),
      jsonb_build_object('type', 'time', 'kind', 'travel', 'technicianId', '00000000-0000-4000-8000-0000000000a2', 'seconds', 1800, 'minutes', 30),
      jsonb_build_object('type', 'part', 'partId', part ->> 'id', 'name', 'Heat pump', 'quantity', '1.000', 'unit', null, 'variantId', null)
    )
    from jsonb_array_elements(better_supabase.list_work_order_parts((current_setting('test.order')::jsonb ->> 'id')::uuid)) part
  ),
  'the posting has a line per kind of billable time and one per part'
);
select is(
  (current_setting('test.posting')::jsonb ->> 'created')::boolean,
  true,
  'the first post writes the posting'
);
select is(
  better_supabase.post_work_order((current_setting('test.order')::jsonb ->> 'id')::uuid) ->> 'id',
  current_setting('test.posting')::jsonb ->> 'id',
  'posting twice returns the same posting'
);
select is(
  (select count(*) from better_supabase.work_order_postings),
  1::bigint,
  'posting twice does not duplicate the lines'
);
select throws_ok(
  format($$select better_supabase.record_booking_journal(%L, 'working', '2030-02-05 09:00:00+00', '2030-02-05 09:30:00+00')$$, current_setting('test.b2')::jsonb ->> 'id'),
  '55000',
  'the work order is posted and can''t change',
  'a posted work order takes no more time'
);
select throws_ok(
  format($$select better_supabase.record_work_order_part(%L, 'Late part')$$, current_setting('test.order')::jsonb ->> 'id'),
  '55000',
  'the work order is posted and takes no more parts',
  'a posted work order takes no more parts'
);

reset role;
select is(
  (
    select array_agg(distinct type order by type)
    from better_supabase.outbox_events
    where type like 'dispatch_booking.%' or type = 'work_order.posted'
  ),
  array['dispatch_booking.created', 'dispatch_booking.status_changed', 'work_order.posted'],
  'every booking change records an event'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.get_work_order_progress((current_setting('test.order')::jsonb ->> 'id')::uuid),
  null,
  'another organization does not see the progress'
);

select * from finish();
rollback;
