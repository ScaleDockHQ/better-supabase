---
"better-supabase": patch
---

Functions of the courses, appraisals, shifts, time-entries, leave, qualifications, enrollments, scores, bookings and waitlist blocks that take a record's id now answer a caller who can't read that record exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the action's permission still gets the block's forbidden hint.

A caller without read access now gets these answers, where they used to get the block's forbidden hint with SQLSTATE `42501`. A hint below is raised with SQLSTATE `P0002`:

- `COURSE_NOT_FOUND`: `archive_course`, `restore_course`, `upsert_course_module`, `upsert_course_lesson`, `list_course_learners`. `purge_course`, `delete_course_module` and `delete_course_lesson` return false. `COURSE_CERTIFICATE_NOT_FOUND`: `revoke_course_certificate`. Courses use their select policy: a published course for `courses.read`, any course for `courses.manage`, and an enrolled learner; `list_course_learners` also lets `courses.enroll` through. Certificates are seen by their owner and by holders of `courses.enroll` or `courses.manage`.
- `APPRAISALS_CYCLE_NOT_FOUND`: `set_appraisal_competencies`, `open_appraisal_cycle`, `close_appraisal_cycle` (read test `appraisals.read`). `APPRAISALS_NOT_FOUND`: `calibrate_appraisal`, `calibrate_appraisal_competencies`, `set_appraisal_goals`, `sign_off_appraisal`, which stay visible to the subject and the reviewers. `APPRAISALS_REVIEW_NOT_FOUND`: `submit_appraisal_review`, which stays open to the assigned reviewer.
- `SHIFT_TEMPLATE_NOT_FOUND`: `archive_shift_template`, `restore_shift_template` (read test `shifts.read`). `SHIFT_NOT_FOUND`: `cancel_shift`, `assign_shift` (`shifts.write`, or `shifts.read` once the shift is not a draft). `SHIFT_ASSIGNMENT_NOT_FOUND`: `unassign_shift`, `decide_shift_request`, `request_shift_swap`, which stay visible to the assigned member.
- `TIME_ENTRY_NOT_FOUND`: `update_time_entry`, `archive_time_entry`, `restore_time_entry`, `purge_time_entry`. `get_time_entry` returns null. `TIME_ENTRIES_TIMESHEET_NOT_FOUND`: `reopen_timesheet`, `withdraw_timesheet`, and in status mode also the approve, reject, reopen and withdraw functions. The read test is the caller's own entry or week, or `time_entries.read`.
- `LEAVE_TYPE_NOT_FOUND`: `archive_leave_type`, `restore_leave_type` (`leave.request` or `leave.read`). `LEAVE_REQUEST_NOT_FOUND`: `cancel_leave_request`, `update_leave_request`, `split_leave_request`. A request is seen by its requester, in employee mode by their manager, and by holders of `leave.read`, with the confidential-type rule of the select policy. A manager without that rule's key now gets `LEAVE_REQUEST_NOT_FOUND` on a confidential request.
- `QUALIFICATION_TYPE_NOT_FOUND`: `archive_qualification_type`, `restore_qualification_type`, `create_qualification_requirement`. `QUALIFICATION_REQUIREMENT_NOT_FOUND`: `delete_qualification_requirement`. `QUALIFICATION_NOT_FOUND`: `revoke_qualification`, which stays visible to the member who holds it.
- `ENROLLMENTS_PROGRAM_NOT_FOUND`: `archive_enrollment_program`, `restore_enrollment_program`; `purge_enrollment_program` returns false (read test `enrollments.read`).
- `SCORES_MODEL_NOT_FOUND`: `archive_score_model`, `restore_score_model`; `purge_score_model` returns false (read test `scores.read`).
- `BOOKING_RESOURCE_NOT_FOUND`: `set_booking_availability`, `create_booking_exception`. `delete_booking_exception` returns false. `BOOKING_SERVICE_NOT_FOUND`: `available_slots`, `hold_booking`. Resources and services use `bookings.read` or `bookings.create`, exceptions `bookings.read`. The public share-link functions are unchanged.
- `revoke_invite_code` returns false for a code the caller can't revoke, where it used to raise `WAITLIST_FORBIDDEN`.

No option or signature changes.
