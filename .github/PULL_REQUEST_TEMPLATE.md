## What

<!-- What changed and why, in a few sentences. -->

## Verify

<!-- How a reviewer can check it: commands, pages, or screenshots. -->

- [ ] `pnpm verify` passes
- [ ] `pnpm test:integration` passes, if this touches SQL, auth or adapters

## Checklist

- [ ] Schema: `supabase/` changes come with a migration and pgTAP tests
- [ ] Env: new keys are in the t3-env schema, `turbo.json`, `.env.example` and all three Vercel environments
- [ ] Changeset: user-visible changes have one (`pnpm changeset`)
- [ ] Public API changes update the docs page, the example and `api/exports.json`
- [ ] Corrections: bug fixes include a regression test or doctor fixture pair covering both the failing and passing cases
- [ ] Pre-release pins: a new or bumped pre-release is in `docs/agents/reference.md` ("Pre-release pins")
- [ ] `docs/agents/reference.md` ("When you change X, also update Y") is followed
