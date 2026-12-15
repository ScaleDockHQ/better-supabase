# 1353: Published views run as the caller under a versioned contract

- Status: accepted
- Date: 2026-12-10
- Summary: A saved view publishes as a versioned, read-only list that runs as the caller and logs each read

## Context

Owners and their accountants want to extend what the assistant, MCP clients and
Power BI or Excel can read without a developer. A saved view already stores a
list's filters, sort and columns, but nothing turns it into an exposed read
operation. Acumatica and NetSuite publish saved inquiries as read-only tools
under the caller's rights, and SAP publishes versioned data products to BI
tools. A published view must not widen what a caller can read, must not break a
feed that depends on it, and must leave a trace of each read.

## Decision

A tenant saved view gains a publication: `published`, `tool_name`,
`published_version`, `published_columns`, `published_row_cap`,
`published_description` and `published_at`. `publish_view` and `unpublish_view`
need the new `saved_views.publish` permission; only a tenant view can be
published. Inside one version a column is never removed or retyped and the tool
name never changes; the SQL function refuses it with `SAVED_VIEW_BREAKING_CHANGE`
unless the version is raised. Unpublishing keeps the contract so a republish
continues the history. A sharer without `saved_views.publish` cannot edit a
published view.

The rows come from the list function, run by the caller's own client, so RLS and
field masking decide them. `createPublishedViews` projects the published
columns, caps the rows at the view's cap and calls `log_view_run`, which writes
a `saved_view.queried` audit entry; a read that cannot be logged returns no rows.
The MCP side is a plain tool definition (`publishedTool`), not a dependency on
the MCP server, because `createMcp` registers its tools at startup and a
published view changes at run time. The app lists the tools per caller and
dispatches one `run`.

BI feeds use `createPublishedFeed`: a Fetch handler that reads a bearer token
signed with HMAC-SHA256 over the organization, the tool names and an expiry. The
token is a capability, not a Supabase session; the app maps it to the client
that reads that organization, such as a service account member. The handler
answers OData-style JSON, JSON or CSV with a `$skiptoken` next link.

## Alternatives considered

- Register one MCP tool per published view at startup. Rejected: unpublishing
  would not take effect until a restart, and tools could not differ per caller.
- Run the list in SQL with dynamic function names. Rejected: the list function
  belongs to the app, and dynamic dispatch hides the grants.
- A breaking-change rule in `better-supabase doctor`. Rejected: doctor reads
  config and schema files, and a view is data. The SQL function is the one place
  every writer passes.

## Consequences

An owner can publish a view without code, and a feed keeps working across
additive changes. The log records the caller-reported row count, which is an
attestation by the app code that serves the feed. A fully dynamic MCP tool list
needs a tool source in `createMcp` and is left open.
