---
"better-supabase": minor
---

`@supabase/mcp-server-supabase` 0.22.0 is the minimum for `supabaseMcp` and `supabaseMcpHandler`; update it with `pnpm add @supabase/mcp-server-supabase@0.22.0`. Its confirmation for destructive SQL now recognizes quoted identifiers, but misses `MERGE ... DELETE`, and `supabaseMcpHandler` does not turn it on, so both stay read-only by default.
