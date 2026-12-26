# Changesets

Every user-visible change to `better-supabase` needs a changeset:

```sh
pnpm changeset
```

The release workflow opens a "version packages" pull request and publishes to
npm with provenance once it merges.

A breaking change is a `minor` changeset with a sentence that starts with
"Breaking". `pnpm check:skills` then asks for an upgrade step named after the
changeset; `.agents/rules/maintainer-skills.mdc` has the workflow.
