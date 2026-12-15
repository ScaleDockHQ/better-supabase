# 1308: Keep the SQL reader's facts on disk, and read migrations as excerpts

- Status: accepted
- Date: 2026-12-07
- Summary: Keep the SQL reader's facts on disk by content hash, and read migrations as excerpts
- Amends: 1212

## Context

`gen` on a project with 53 MB of SQL (901 migrations and the declarative schema
files) took 17 to 29 seconds of CPU and 2.2 to 2.6 GB of peak memory. The SQL
reader of ADR 1212 parsed every migration whole so that `getAuditedTables` could
fold audit registrations, although only 11 of the 901 migrations register or
drop one. It scanned most texts twice (once to split statements, once for
facts), and it parsed every file again in each new process, because ADR 1212
removed the disk parse cache of ADR 0361 together with the pipeline model it
fed.

That cache held parse trees. A tree is large, it is the parser's shape rather
than the reader's, and its salt did not cover the code that read it, so the
cache went with the model and left an orphaned `parse/files.json` in every
project.

## Decision

1. **Excerpts.** A reader that needs a few statements of every migration reads
   an excerpt: the statements a regex on the statement head keeps, plus the
   `set search_path` lines and the module marker they depend on. A file-level
   regex first skips migrations that cannot hold one. `getAuditedTables` keeps
   `audit` and `unaudit` calls, `bsb_audit` triggers, `drop table` (also inside
   `do` blocks) and `alter table ... rename to`. The `vector` check keeps
   `create extension`. `getDatabaseTables` reads only the migrations blocks
   wrote. A migration the run has already parsed whole is used whole.
2. **One scan per text.** `primeFiles` scans a text once and builds the
   statement split, the parts and the facts from that one token list.
3. **A fact store.** `src/cli/cache/fact-store.ts` keeps `facts/files.json`
   through `createDiskStore`. Each entry is keyed by the Postgres grammar and
   the SHA-256 of the text, and holds plain data: the `FileFacts`, statement
   spans as string offsets, raw statement lengths, and the parts as kind and
   length pairs. Statements and parts are rebuilt from the text, so the file
   holds no second copy of the SQL. Excerpts are stored under a key with the
   reader's name and version (`audit-1:`, `vector-1:`).
4. **Salt.** The store's salt is the CLI version, the generator hash (a hash of
   every file of the CLI's code) and the pg-parser version. Any change to the
   reader, a regex or the parser reads no old entry.
5. **Shape checks.** An entry is used only when every fact list is an array,
   the spans come in threes and the parts join back to exactly the text. A
   damaged entry is read again from the text.
6. **Pruning.** `pruneCache` runs with `installMemo` and removes `parse/`,
   `parsed-ok/` and all but the three most recently used catalog snapshots. A
   snapshot hit touches its file, so the snapshot in use is never pruned.
7. **Scale gate.** `tests/cli/sql-layout-scale.test.ts` builds 300 large noise
   migrations around the audit events and fails when `getAuditedTables` parses
   more than 20 KB or scans more than twice the event files.

## Why this does not repeat ADR 0361

- It stores facts, the reader's own output, not parse trees. ADR 1212 made
  facts the one interface between the reader and the render path, so the store
  sits at a boundary that is already plain data.
- The salt holds a hash of the CLI's code, not only a parser version, so a
  change to how facts are derived cannot read an entry an older reader wrote.
- The key holds the grammar, so a project that moves to another Postgres major
  reads its files again.
- `--no-cache` installs no store, `cache purge` removes it, and the run's output
  with and without the store is byte for byte the same (checked on the project
  above).

## Measured

`gen --yes --dry-run` on a copy of a project with 53 MB of SQL and 901
migrations, Node 26, on a machine with a load average between 20 and 60, so
the user CPU time is the steadier number. Wall time and peak RSS from
`/usr/bin/time -l`.

| Case                            | Wall   | User CPU | Peak RSS |
| ------------------------------- | ------ | -------- | -------- |
| Before, cold                    | 35.1 s | 29.0 s   | 2.63 GB  |
| Before, warm (memo only)        | 17.3 s | 17.3 s   | 2.36 GB  |
| After, no fact store yet (cold) | 16.9 s | 14.9 s   | 1.64 GB  |
| After, fact store warm          | 3.0 s  | 3.0 s    | 0.93 GB  |

The fact store for that project is 24 MB. Before the excerpts, `gen` parsed
1,266 texts (55.6 MB) and scanned 1,453 (68.5 MB).

## Alternatives considered

- **Read audit registrations from the declarative schema only.** Registrations
  that a migration made and a later migration dropped would come back.
- **A substring prefilter on whole files.** pg-delta writes `better_supabase`
  and `bsb_audit` into hundreds of migrations, so it kept 341 files (31.8 MB).
- **Store the statement texts.** It doubled the file to 42 MB for data the text
  already holds.
- **One file per entry.** As in ADR 0361, a thousand small files cost more to
  open than one JSON read.

## Consequences

A run after another in a new process scans and parses only the files that
changed. A new statement form that changes audit registrations needs its head
added to `statementChangesAudits` and the excerpt version bumped; the
equivalence test in `tests/cli/audit-registrations.test.ts` compares excerpts
with whole files for each event kind. Revisit when pg-parser gets a faster
scanner, or when the facts grow so large that reading the store costs more than
the parse.
