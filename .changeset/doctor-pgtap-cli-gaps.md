---
"better-supabase": patch
---

Doctor rule BS735 now also reports a schema file that declares a check, foreign key or not-null constraint without `not valid` while the database still holds it as not valid, which pg-delta would sync as a drop and an add. BS716 keeps its warning for stacks of removed checkouts and reports the empty folders that `supabase stack destroy` leaves at info severity, so `doctor --fail-on warning` passes on a CI runner whose job destroyed its own stack; `baseline` removes the folder of its own scratch stacks. `db verify --write-tests` writes the access matrix helper once, in `000_access_matrix_setup.test.sql`, so the matrix files can run in parallel with `pg_prove -j`; run `db verify --write-tests` again to replace files from an older version. `baseline` reads the stack with `supabase status --env`, like the rest of the CLI.
