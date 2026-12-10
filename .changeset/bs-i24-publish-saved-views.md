---
"better-supabase": minor
---

A tenant saved view can be published as a read-only list. `publish_view` stores a tool name, a description, a column allowlist, a row cap and a version behind the new `saved_views.publish` permission; a column is never removed or retyped inside a version. `createPublishedViews` lists the views as MCP tool definitions and runs them as the caller, `createPublishedFeed` serves them to Power BI and Excel as JSON, CSV or an OData-style feed under a signed, read-only feed token, and every read writes an audit entry. The saved-views SQL module moves to version 3 and needs a migration.
