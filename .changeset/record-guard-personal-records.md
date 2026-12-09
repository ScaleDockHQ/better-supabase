---
"better-supabase": patch
---

Functions of the cases, care plans, medications, observations, contacts and consents blocks that take a record's id now answer a caller who can't read that record's organization exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the write permission still gets the block's `*_FORBIDDEN` hint.

A caller without read access now gets these answers, with SQLSTATE `P0002`, where they used to get the block's `*_FORBIDDEN` hint with SQLSTATE `42501`:

- `CASE_NOT_FOUND`: `get_case`, `case_close_blockers`, `update_case`, `close_case`, `cancel_case`, `reopen_case`, `create_case_action`, `link_case_action`, `record_case_root_cause`, `record_case_effectiveness`.
- `CASE_KIND_NOT_FOUND`: `archive_case_kind`, `restore_case_kind`. `CASE_ACTION_NOT_FOUND`: `delete_case_action`.
- `CARE_PLAN_NOT_FOUND`: `update_care_plan`, `create_care_plan_problem`, `update_care_plan_problem`, `create_care_plan_goal`, `update_care_plan_action`, `start_care_plan_action`, `end_care_plan_action`, `review_care_plan_action`, `publish_care_plan`, `archive_care_plan`, `restore_care_plan`, `request_care_plan_agreement`.
- `CARE_PLAN_GOAL_NOT_FOUND`: `update_care_plan_goal`, `create_care_plan_action`, `record_care_plan_evaluation`.
- `MEDICATION_NOT_FOUND`: `archive_medication`, `restore_medication`. `MEDICATION_ORDER_NOT_FOUND`: `update_medication_order`, `approve_medication_order`, `pause_medication_order`, `stop_medication_order`, `record_as_needed_administration`. `MEDICATION_ADMINISTRATION_NOT_FOUND`: `record_medication_administration`.
- `OBSERVATION_DEFINITION_NOT_FOUND`: `archive_observation_definition`, `restore_observation_definition`. `OBSERVATION_NOT_FOUND`: `amend_observation`, `mark_observation_error`.
- `PARTY_NOT_FOUND`: `set_company_person`, `set_document_delivery_preferences`, `set_party_roles`, `set_supplier_status`, `supplier_status_from_qualifications`, `create_person_identity`, and `merge_companies` and `merge_people`, which now answer this before their mixed-organization check.
- `CONSENT_PURPOSE_NOT_FOUND`: `get_consent_purpose`, `archive_consent_purpose`, `restore_consent_purpose`. For these, the read test is membership of the purpose's organization, as in the purposes' select policy; a member without `consents.manage` still gets `CONSENT_FORBIDDEN`.

`archive_company`, `archive_person`, `delete_company_person`, `delete_payment_term` and `delete_person_identity` now return `false` for such a caller, as they do for a missing id.

The three care plan update functions that take a JSON patch now check the caller's access before they validate the patch, so a caller without access gets the not-found or forbidden answer instead of a validation error.

Doctor's BS125 check no longer reports a function that refuses only callers who can read the record and gives everyone else its not-found answer, such as `withdraw_consent`. No option or signature changes.
