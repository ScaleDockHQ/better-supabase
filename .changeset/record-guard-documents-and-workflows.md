---
"better-supabase": patch
---

Functions of the workflow-editor, pipelines, templates, document-templates, documents, contracts, signatures, attachments, acknowledgements and content blocks that take a record's id now answer a caller who can't read that record exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the action's permission still gets the block's forbidden hint.

A caller without read access now gets these answers, where they used to get the block's forbidden hint with SQLSTATE `42501`. A hint below is raised with SQLSTATE `P0002`:

- `WORKFLOW_NOT_FOUND`: `upsert_workflow_draft`, `publish_workflow_version`, `workflow_start_target`, `start_test_run`, `set_workflow_definition_grant`, `upsert_workflow_trigger`, `rotate_workflow_webhook_token`, `upsert_workflow_alert`. The read test is `workflow_editor.read` in the definition's organization; a system definition stays readable with `workflow_editor.read` in any organization.
- `PIPELINE_NOT_FOUND`: `upsert_pipeline_stage`, `set_pipeline_transitions`; `archive_pipeline`, `restore_pipeline`, `rank_pipeline_stage`, `archive_pipeline_stage` and `restore_pipeline_stage` return false (read test `pipelines.read`).
- `TEMPLATE_NOT_FOUND`: `upsert_template_draft`, `publish_template_version`, `set_default_template`, `attach_template_workflow`; `delete_template`, `detach_template_workflow` and `delete_template_schedule` return false. The read test follows the templates read policy: `templates.read` in the template's organization, in any organization for a system template, and the brand rule for brand starters.
- `DOCUMENT_TEMPLATE_NOT_FOUND`: `set_document_template_active` (read test `document_templates.read`).
- `DOCUMENT_NOT_FOUND`: `push_document_update`, `compact_document`, `upsert_document_version` (read test `documents.read` and a readable subject).
- `CONTRACT_NOT_FOUND`: `update_contract`, `send_contract_for_signature`, `upsert_contract_obligation`, `transition_contract`. `CONTRACT_OBLIGATION_NOT_FOUND`: `set_contract_obligation_status`, `delete_contract_obligation`. A contract or obligation is seen by its owner and with `contracts.read`.
- `SIGNATURE_REQUEST_NOT_FOUND`: `decline_signature_request`, `cancel_signature_request`, `get_signature_request`, `sign_signature`. A request is seen by its signers, by its requester, and with `signatures.read` on a readable subject.
- `ATTACHMENT_NOT_FOUND`: `claim_attachment_upload`, `mark_attachment_missing`. The read test is `attachments.read` on a readable subject; an uploader who may claim the upload still gets through.
- `ACKNOWLEDGEMENT_ASSIGNMENT_NOT_FOUND`: `unassign_acknowledgement`; `acknowledgements_of` and `list_acknowledgement_assignments`, which share its record lookup, return an empty list for a record in an organization where the caller lacks `acknowledgements.read`.
- `CONTENT_NOT_FOUND`: `update_content_entry`, `archive_content_entry`, `restore_content_entry`, `publish_content_entry`, `schedule_content_entry` (read test `content.read`). The public share-link reads are unchanged.

No option or signature changes.
