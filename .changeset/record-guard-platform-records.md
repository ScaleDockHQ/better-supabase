---
"better-supabase": patch
---

Functions of the teams, webhooks, data-lifecycle, approvals, access-requests, legal-entities, option-sets, custom-fields, tags, saved-views, subjects, assignment, trash and versions blocks that take a record's id now answer a caller who can't read that record exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the action's permission still gets the block's forbidden hint.

A caller without read access now gets these answers, where they used to get the block's forbidden hint with SQLSTATE `42501`. A hint below is raised with SQLSTATE `P0002`:

- `TEAM_NOT_FOUND`: `update_team`, `archive_team`, `restore_team`, `purge_team`, `create_team_member`, `delete_team_member`; `get_team` returns null. The read test is `teams.read`.
- `WEBHOOK_ENDPOINT_NOT_FOUND`: `dispatch_webhook`, `rotate_webhook_secret`, `update_webhook_endpoint`, `delete_webhook_endpoint`. `WEBHOOK_DELIVERY_NOT_FOUND`: `redeliver_webhook`; `get_webhook_delivery` returns null. The read test is `webhooks.read`.
- `DSAR_NOT_FOUND`: `verify_data_subject_request`, `extend_data_subject_request`, `fulfil_data_subject_request`, `refuse_data_subject_request`, `get_data_subject_request`, `erase_data_subject`. The requests table has no read policy, so the read test is `data_lifecycle.export`, the permission these functions already check; a member without it now gets `DSAR_NOT_FOUND` instead of `DSAR_FORBIDDEN`.
- `APPROVAL_NOT_FOUND`: `record_approval_created`, `delegate_approval`, `cancel_approval`. A request is seen with `approvals.read` (unless another block decides it), by its requester and by an approver of its current step.
- `ACCESS_REQUEST_NOT_FOUND`: `end_access`, `review_emergency_access`. A request is seen with `access_requests.read` and by its own user.
- `LEGAL_ENTITY_NOT_FOUND`: `update_legal_entity`, `set_default_legal_entity`, `set_legal_entity_archived`, `set_legal_entity_setting`, `reset_legal_entity_setting` (read test `legal_entities.read`).
- `OPTION_SET_NOT_FOUND`: `get_option_set`, `upsert_option_set_item`; `rank_option_set_item`, `archive_option_set_item` and `restore_option_set_item` return false (read test `option_sets.read`).
- `CUSTOM_FIELD_NOT_FOUND`: `archive_field_definition`, `restore_field_definition`, `purge_field_definition`, `rank_field_definition`, `encrypt_field_definition`; `get_field_definition` returns null (read test `custom_fields.read`). `CUSTOM_FIELD_VALUE_NOT_FOUND`: `update_field_value`, `delete_field_value`, in both layouts, with the read test `get_field_values` applies to the value's subject.
- `TAG_NOT_FOUND`: `update_tag`, `rank_tag`, `delete_tag`; `get_tag` returns null (read test `tags.read` or `tags.manage`).
- `SAVED_VIEW_NOT_FOUND`: `rank_view`, `set_default_view`, `delete_view`. A view is seen with `saved_views.read` when it is the caller's own, one of their teams', or the organization's.
- `SUBJECT_MEMBER_NOT_FOUND`: `end_subject_member`. A membership is seen by its member, their team, a holder of `subjects.manage`, or anyone who can read the subject.
- `delete_assignment_queue` returns false (read test `assignment.read`).
- `TRASH_NOT_FOUND`: `restore_trash`, `purge_trash`; `get_trash` returns null (read test `trash.read`).
- `VERSION_NOT_FOUND`: `get_version`, `restore_version`, `label_version`, `delete_version` (read test `versions.read`, with the rule that hides AI documents' versions).

No option or signature changes.
