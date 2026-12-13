---
"better-supabase": patch
---

The optional Vercel peers now accept their latest majors: `@vercel/connect` up to 3, `@vercel/functions` up to 4, `@vercel/firewall` and `@vercel/passport` up to 2, and `@vercel/kms` up to 1. The CLI's agent detection now recognizes GitHub Copilot CLI from `COPILOT_CLI` or `COPILOT_AGENT_SESSION_ID`, as `@vercel/detect-agent` 2 does, instead of `COPILOT_MODEL`, `COPILOT_ALLOW_ALL` and `COPILOT_GITHUB_TOKEN`. With `@vercel/functions` 3.13 or later, Runtime Cache keys are hashed with SHA-256, so entries written by an earlier version miss once after the upgrade.
