---
"better-supabase": minor
---

Show an invoice or a booking picker inside an MCP host. `createMcp({ uiResources })` serves MCP Apps views, a tool links to one with `ui`, and `better-supabase/mcp/views` has `invoiceView`, `bookingPickerView` and `viewDocument` for your own. Hosts without MCP Apps show the result text as before. A tool result that was cut to its budget now lists the cut values in `_meta["com.bettersupabase/cut"]`.
