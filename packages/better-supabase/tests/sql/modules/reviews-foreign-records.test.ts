import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// A pending review is seen by its author and by moderators only, so the reader
// here is the review's author, who holds no reviews permission. The row goes
// straight into the table: the checks under test don't depend on how it was
// submitted.
const SETUP = `  insert into auth.users (id) values ('${READER}');
${seed(
  "review",
  `insert into ${T}.reviews (tenant_id, subject_type, subject_id, author_id, rating) values ('${OTHER}', 'note', 'n1', '${READER}', 4)`,
)}`;

describe("reviews of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["moderation", "reviews"],
    setup: SETUP,
    read: "reviews.write",
    calls: {
      review: [
        "delete_review($id)",
        "publish_review($id)",
        "reject_review($id, null)",
        "reply_to_review($id, 'Thanks')",
      ],
    },
    returns: new Set(["delete_review"]),
    admits: new Set(["delete_review"]),
    forbidden: "42501 REVIEW_FORBIDDEN %",
    holder: true,
  });
});
