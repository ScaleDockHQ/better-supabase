---
"better-supabase": patch
---

The `better-supabase-api` skill body drops from about 6,880 to about 3,170 tokens: AI chat routes, background work and the SaaS blocks moved into `references/ai-chat.md`, `references/background.md` and `references/saas-blocks.md`. Every shipped skill now fits the 5,000-token body budget, which CI enforces with no exceptions. The docs no longer describe the removed `api.openapi` config key, the `createOAuthServer` aliases or rate-limit imports from `blocks/queue`.
