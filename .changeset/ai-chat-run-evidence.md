---
"better-supabase": minor
---

The ai-chat block records what a run did: `ai_run_events` keeps tool calls, results, errors and handoffs in order with a sequence per run, `ai_run_handoffs` keeps agent to agent handoffs, and `ai_runs` gains `parent_run_id`, `actor_kind`, `actor_id` and `agent_id`. `runs.update`, `runs.events` and `runs.handoffs` write and read them, and with the agents block installed a run carries its agent's name. Run `better-supabase upgrade` and generate a migration: the upgrade adds the new `ai_runs` columns.
