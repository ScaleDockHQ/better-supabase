import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// A published course, so a reader with courses.read sees it (the courses select
// policy), with a module, a lesson and a certificate. The rows go straight into
// the tables: the checks under test don't depend on how they were created.
const LEARNER = "00000000-0000-4000-8000-0000000000d1";

const setup = [
  `  insert into auth.users (id) values ('${LEARNER}');`,
  seed(
    "course",
    `insert into ${T}.courses (tenant_id, key, title, status) values ('${OTHER}', 'safety', 'Safety', 'published')`,
  ),
  seed(
    "module",
    `insert into ${T}.course_modules (tenant_id, course_id, title, rank) values ('${OTHER}', $course, 'Basics', 'a')`,
  ),
  seed(
    "lesson",
    `insert into ${T}.course_lessons (tenant_id, course_id, module_id, title, rank) values ('${OTHER}', $course, $module, 'Fire exits', 'a')`,
  ),
  seed(
    "enrollment",
    `insert into ${T}.enrollments (tenant_id, program, subject_type, subject_id) select '${OTHER}', 'course:' || id::text, 'employee', 'E-1' from public.foreign_ids where kind = 'course'`,
  ),
  seed(
    "certificate",
    `insert into ${T}.course_certificates (tenant_id, course_id, enrollment_id, user_id, code) values ('${OTHER}', $course, $enrollment, '${LEARNER}', md5('SAFE-1'))`,
  ),
].join("\n");

describe("courses of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["courses"],
    setup,
    read: "courses.read",
    calls: {
      course: [
        "archive_course($id)",
        "restore_course($id)",
        "purge_course($id)",
        `upsert_course_module($id, '{"title": "Advanced"}'::jsonb)`,
        "upsert_course_lesson($id, jsonb_build_object('title', 'Drills', 'moduleId', $module))",
        "list_course_learners($id)",
      ],
      module: ["delete_course_module($id)"],
      lesson: ["delete_course_lesson($id)", "course_lesson($id)"],
    },
    returns: new Set([
      "purge_course",
      "delete_course_module",
      "delete_course_lesson",
    ]),
    // A reader who can see the course but isn't enrolled gets
    // COURSE_NOT_ENROLLED, an answer inside the organization.
    reads: new Set(["course_lesson"]),
    forbidden: "42501 COURSE_FORBIDDEN %",
    holder: true,
  });
});

// A certificate is read by its learner and by holders of courses.enroll or
// courses.manage (the certificates select policy), so the reader here holds
// courses.enroll.
describe("course certificates of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["courses"],
    setup,
    read: "courses.enroll",
    calls: { certificate: ["revoke_course_certificate($id)"] },
    forbidden: "42501 COURSE_FORBIDDEN %",
    holder: true,
  });
});
