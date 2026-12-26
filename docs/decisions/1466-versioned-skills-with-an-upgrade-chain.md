# 1466: Version the shipped skills and give them an upgrade chain

- Status: accepted
- Date: 2026-12-26
- Summary: Skills carry the release they describe, `skills install` syncs them from a manifest, doctor BS653 reports stale copies, and each breaking release ships an upgrade step that a repo check requires

## Context

`better-supabase skills install` copied the skills of the installed package,
and nothing tied a copy to a release afterwards. An app that updated the
package kept skills that taught the old API, and a file the package had
dropped stayed in the copy for good. The better-supabase skill told an agent
to read the changelog after an upgrade, which is 30 releases and more than an
agent can load since 0.95, with the required changes spread over paragraphs
about new features.

A maintainer who writes a breaking changeset had no place for instructions
other than that paragraph, and no check asked for more.

## Decision

Each shipped `SKILL.md` carries `metadata.library: better-supabase` and
`metadata.library_version`. The Agent Skills spec allows string values under
`metadata`, so the version is quoted. `scripts/sync-versions.ts` writes it on
release and `scripts/check-shipped-skills.ts` fails when it differs from the
package. Each body opens with a check of that version against the CLI's.

`skills install` stays the one command that writes skills. It keeps a manifest,
`.better-supabase.json`, in each skill folder with the version and a hash per
file. The next run removes a file that the release dropped only when its hash
still matches, and reports the version each copy came from. Without `--for` it
covers the configured agents and the folders that already hold a copy, and
falls back to the detected agent folders only for a first install, so the
command that doctor names always fixes the copies doctor found. `skills list`
shows shipped and installed versions. BS653 warns about a copy whose version
differs from the installed release; it reads the frontmatter, so it also covers
copies that another installer wrote.

Each release that asks an app for a change ships
`skills/better-supabase/upgrades/<from>-to-<to>/instructions.md`, with the
minor versions in the folder name. A release without a step asks for nothing,
so the chain has gaps. The frontmatter has one fixed shape (`from`, `to`, a
`breaking` map of id to sentence, `codemods`) that a few lines read without a
YAML dependency. `skills steps` lists the steps between two versions.
`scripts/check-upgrade-steps.ts` fails when a changeset or a changelog section
declares a breaking change, in the words the changelog has used since 0.95,
and no step covers it. A changeset's id is its file name, so each one is
matched on its own.

The chain starts at 0.98, the first breaking release after the 0.95 upgrade
floor (ADR 1280). Its content comes from the changelog and the upgrade notes.

## Alternatives considered

- **A `skills sync` command.** It would do what `skills install` does with
  other defaults. Two commands for one result need an alias rule the repo does
  not allow.
- **`skills upgrade` for the list of steps.** `better-supabase upgrade` writes
  files, and a reader expects the same of this name. `skills steps` only reads.
- **One lock file in the project root.** It can't describe `--global` installs,
  and it goes stale when a skill folder is copied or removed on its own.
- **A frontmatter flag on changesets for breaking changes.** Changesets has no
  custom fields, and a second marker could contradict the text. The words
  already mark every breaking release since 0.95.
- **A step for every release.** Most would be empty, and an agent would open
  each one to learn that.
- **A codemod per step.** None of the four codemods belongs to a release, and
  the renames that remain (block methods, basis points) change results or
  units next to the name, so the type checker and a person decide.

## Consequences

An agent can tell that its instructions are stale, fix them with one command
and walk an upgrade in small commits. A breaking pull request carries its own
upgrade instructions, which costs the author a section of text. Several open
pull requests that break the same release edit the same file and can conflict.

A copy from before this release has no version or manifest, so its first sync
reports an unknown starting version and lists files it can't vouch for instead
of deleting them. The check finds a breaking change only when the author writes
the marker, so review still has to catch an unmarked one.

Revisit the folder names when 1.0 moves breaking changes to major releases.
