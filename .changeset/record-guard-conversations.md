---
"better-supabase": patch
---

Functions of the inbox, calendar, meetings, posts, moderation, reactions, reminders, sequences, segments and reviews blocks that take a record's id now answer a caller who can't read that record exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the action's permission still gets the block's forbidden hint.

A caller without read access now gets these answers, where they used to get the block's forbidden hint with SQLSTATE `42501`. A hint below is raised with SQLSTATE `P0002`:

- `INBOX_NOT_FOUND`: `update_inbox`, `set_inbox_member`. `CONVERSATION_NOT_FOUND`: `send_inbox_message`, `set_conversation_status`, `set_bot_mode`, `set_active_stream`, `schedule_inbox_message`, `upsert_inbox_draft`, `assign_conversation`. `MESSAGE_NOT_FOUND`: `edit_inbox_message`, `react_to_inbox_message`. `CONTACT_NOT_FOUND`: `purge_contact`. `delete_message_template` returns false. The read test is `inbox.read`; a conversation stays visible to its signed-in contact, and a note only to staff.
- `CALENDAR_NOT_FOUND`: `delete_calendar`, `upsert_calendar_event`, `update_calendar`, `set_calendar_grant`, `set_calendar_default_alarms`. `CALENDAR_EVENT_NOT_FOUND`: `purge_calendar_event`, `cancel_calendar_occurrence`, `split_calendar_event`, `set_calendar_attendee`, `delete_calendar_attendee`. `CALENDAR_ATTENDEE_NOT_FOUND`: `delete_calendar_attendee` by attendee id, which stays open to the attendee's own user. The read test is `calendar.read`, or with the access option the calendar's and event's read access, so a private calendar or event now answers as missing to a member who can't read it.
- `MEETING_AGENDA_ITEM_NOT_FOUND`: `delete_meeting_agenda_item`. `MEETING_DECISION_NOT_FOUND`: `decide_meeting_decision`. The read test is `meetings.read` or a role in the meeting.
- `POST_BOARD_NOT_FOUND`: `create_post` (read test `posts.read`). `POST_NOT_FOUND`: `update_post`, `set_post_state`, `archive_post`, `restore_post`, `purge_post`, `merge_posts`. A post is seen with `posts.read` when it is visible, or by its author, or by a holder of `posts.moderate`, so a hidden post now answers as missing to other readers.
- `MODERATION_ITEM_NOT_FOUND`: `moderate`, `issue_statement`, `list_statements` (read test `moderation.read`; `list_statements` still lets the item's author through). `MODERATION_BAN_NOT_FOUND`: `unban_user`. `MODERATION_NOTICE_NOT_FOUND`: `decide_notice`. `MODERATION_APPEAL_NOT_FOUND`: `decide_appeal`. A ban, notice or appeal stays visible to the person it concerns.
- `delete_custom_emoji` returns false (read test `reactions.read`).
- `delete_reminder` returns false for a reminder the caller doesn't own in an organization where they hold `reminders.manage`.
- `delete_sequence` returns false and `get_sequence_enrollment` raises `SEQUENCE_ENROLLMENT_NOT_FOUND` (read tests `sequences.read`, and for recipients also `sequences.enroll`).
- `delete_segment` returns false and `refresh_segment` raises `SEGMENT_NOT_FOUND` (read test `segments.read`).
- `delete_review` returns false, and `publish_review`, `reject_review` and `reply_to_review` raise `REVIEW_NOT_FOUND`. A review is seen by its author, a holder of `reviews.manage`, or, once published, anyone who can read its subject.

`doctor` rule BS125 no longer reports a function whose lookup keeps only the caller's own row (`... and x.user_id = auth.uid()`), because another caller's id already answers as missing. This stops it reporting mail-sync's `link_mail_thread` and `record_sent_mail` and reminders' `delete_reminder`. A comparison inside a subquery still doesn't count, and a later lookup by id that isn't filtered is still reported. BS125 also reports a check whose permission key an argument picks (`case when fn.action in (...)`), which it used to read as a check on an organization the caller names, and a lookup that follows a check asking only whether the caller is signed in. It now reads every function a `drop function` statement lists, so a function dropped together with others is no longer reported on the older migration that created it.

No option or signature changes.
