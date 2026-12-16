/**
 * Hand-written Pipedrive API v2 answers, shaped after the reference at
 * https://developers.pipedrive.com/docs/api/v1 (the v2 endpoints). None came
 * from a live company.
 */
export const page = (
  data: readonly object[],
  nextCursor: string | null = null,
): object => ({
  success: true,
  data,
  additional_data: { next_cursor: nextCursor },
});

export const organization: object = {
  id: 10,
  name: "Acme BV",
  owner_id: 1,
  update_time: "2026-12-01T10:00:00Z",
  address: {
    value: "Main 1, 3511 AA Utrecht, Netherlands",
    route: "Main",
    street_number: "1",
    postal_code: "3511 AA",
    locality: "Utrecht",
    country: "Netherlands",
  },
};

export const person: object = {
  id: 20,
  name: "Ada Lovelace",
  first_name: "Ada",
  last_name: "Lovelace",
  org_id: 10,
  update_time: "2026-12-02T10:00:00Z",
  emails: [
    { value: "ada@acme.test", primary: true, label: "work" },
    { value: "ada@home.test", primary: false, label: "home" },
  ],
  phones: [{ value: "06 12345678", primary: true, label: "mobile" }],
};

export const pipeline: object = {
  id: 1,
  name: "Sales",
  order_nr: 0,
  is_deleted: false,
  update_time: "2026-11-01T10:00:00Z",
};

export const stage: object = {
  id: 5,
  name: "Qualified",
  pipeline_id: 1,
  order_nr: 1,
  deal_probability: 20,
  is_deal_rot_enabled: true,
  days_to_rotten: 14,
  is_deleted: false,
  update_time: "2026-11-01T10:00:00Z",
};

export const deal: object = {
  id: 100,
  title: "Acme renewal",
  value: 1234.5,
  currency: "EUR",
  status: "won",
  stage_id: 5,
  pipeline_id: 1,
  person_id: 20,
  org_id: 10,
  owner_id: 1,
  probability: 80,
  expected_close_date: "2026-12-31",
  add_time: "2026-10-01T09:00:00Z",
  won_time: "2026-12-10T12:00:00Z",
  update_time: "2026-12-10T12:00:00Z",
  is_deleted: false,
};

export const activity: object = {
  id: 200,
  subject: "Kick-off call",
  add_time: "2026-12-01T08:00:00Z",
  type: "call",
  due_date: "2026-12-12",
  due_time: "09:30",
  duration: "00:45",
  done: true,
  marked_as_done_time: "2026-12-12T10:20:00Z",
  note: "Agreed on scope",
  deal_id: 100,
  person_id: 20,
  org_id: 10,
  owner_id: 1,
  participants: [
    { person_id: 20, primary: true },
    { person_id: 21, primary: false },
  ],
  update_time: "2026-12-12T10:20:00Z",
  is_deleted: false,
};
