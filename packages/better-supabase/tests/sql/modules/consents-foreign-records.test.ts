import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
} from "../../fixtures/foreign-records.ts";

describe("consent records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["consents"],
    declare: `  v_purpose uuid;`,
    // Purposes are readable by membership, so the reader is a member of the other
    // organization. The consent goes straight into its table: the check under
    // test doesn't depend on how it was recorded.
    setup: `  insert into auth.users (id, email) values ('${READER}', 'reader@example.com');
  insert into better_supabase.memberships (organization_id, user_id) values ('${OTHER}', '${READER}');
  v_purpose := (better_supabase.upsert_consent_purpose('${OTHER}', 'newsletter', 'Newsletter') ->> 'id')::uuid;
  insert into public.foreign_ids values ('purpose', v_purpose);
  with row as (
    insert into better_supabase.consents (tenant_id, purpose_id, subject_type, subject_id, status)
    values ('${OTHER}', v_purpose, 'client', 'c-1', 'granted')
    returning id
  )
  insert into public.foreign_ids select 'consent', id from row;`,
    read: "consents.read",
    calls: {
      purpose: [
        "archive_consent_purpose($id)",
        "restore_consent_purpose($id)",
        "get_consent_purpose($id)",
      ],
      consent: ["withdraw_consent($id)"],
    },
    // A reader of a consent also needs to read its record, which no subject
    // type here grants, so withdraw_consent answers them as missing too.
    reads: new Set(["get_consent_purpose", "withdraw_consent"]),
    forbidden: "42501 CONSENT_FORBIDDEN %",
  });
});
