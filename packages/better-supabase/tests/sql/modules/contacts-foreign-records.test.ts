import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("contacts records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["contacts", "qualifications"],
    declare: `  v_company uuid;
  v_person uuid;`,
    setup: `  v_company := (better_supabase.upsert_company('${OTHER}', null, '{"name": "Acme"}') ->> 'id')::uuid;
  v_person := (better_supabase.upsert_person('${OTHER}', null, '{"name": "Ada"}') ->> 'id')::uuid;
  perform better_supabase.set_company_person(v_company, v_person, null, false);
  insert into public.foreign_ids values
    ('company', v_company),
    ('person', v_person),
    ('other_company', (better_supabase.upsert_company('${OTHER}', null, '{"name": "Beta"}') ->> 'id')::uuid),
    ('other_person', (better_supabase.upsert_person('${OTHER}', null, '{"name": "Bo"}') ->> 'id')::uuid),
    ('term', (better_supabase.upsert_payment_term('${OTHER}', '{"code": "N30", "name": "Net 30", "days": 30}') ->> 'id')::uuid),
    ('identity', (better_supabase.create_person_identity(v_person, 'email', 'ada@example.com') ->> 'id')::uuid);`,
    read: "contacts.read",
    calls: {
      company: [
        "archive_company($id, true)",
        "set_company_person($id, $person, null, false)",
        "delete_company_person($id, $person)",
        "merge_companies($id, $other_company)",
        "set_document_delivery_preferences($id, '[]'::jsonb)",
        "set_party_roles($id, '{}'::text[])",
        "set_supplier_status($id, 'approved')",
        "supplier_status_from_qualifications($id)",
      ],
      person: [
        "archive_person($id, true)",
        "merge_people($id, $other_person)",
        "create_person_identity($id, 'email', 'ada@example.com')",
      ],
      term: ["delete_payment_term($id)"],
      identity: ["delete_person_identity($id)"],
    },
    returns: new Set([
      "archive_company",
      "archive_person",
      "delete_company_person",
      "delete_payment_term",
      "delete_person_identity",
    ]),
    reads: new Set(["supplier_status_from_qualifications"]),
    forbidden: "42501 PARTY_FORBIDDEN %",
  });
});
