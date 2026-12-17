# 1449: Serve block views as MCP Apps

- Status: accepted
- Date: 2026-12-16
- Summary: `createMcp` serves static `ui://` pages that render a tool's structured result, and A2UI and json-render stay out

## Context

An agent in an MCP host could describe an invoice or a list of free times, but
not show one. MCP Apps 2026-01-26 lets a server declare an HTML page that the host
runs in a sandbox and fills with a tool result.

## Decision

`createMcp({ uiResources })` serves views through `resources/list` and
`resources/read`, and a tool links to one with `ui`. A view is a constant: it holds
no caller data, so it can be cached and a host can review it before a tool runs.

`better-supabase/mcp/views` has an invoice view and a booking picker. They are
written without a framework: one page with inline styles and a small `postMessage`
bridge, which needs no external origin and fits the default policy of the host.
They write data with text nodes only.

A view calls tools through the host, so the server sees an ordinary call from the
same user and applies the same permission and approval. `visibility` is a hint to
the host and is documented as such.

CSP entries are checked to be origins when the server starts, because a host
builds its policy from them by joining strings.

## Alternatives considered

The `@modelcontextprotocol/ext-apps` package would add a dependency to every page
for a bridge of about a hundred lines, and a bundler for the views.

`json-render` specs need React and the app's component registry inside the
sandbox, which a page without external origins can't load.

A2UI 0.9 describes components and not HTML. It needs a renderer in the host and a
second description of every view, and hosts that read MCP Apps don't read it.

## Consequences

A result that is cut to the tool's budget now names the cut values in `_meta`, so
a view can say that it is incomplete. A new view for a block is one script.
