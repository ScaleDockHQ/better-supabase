// `pnpm supabase:test`: the pgTAP files through `supabase test db`. Each file
// makes the rows it reads in its own transaction, so it passes after either
// reset, with or without the example rows.
import { spawnSync } from "node:child_process";
import { argv, exit } from "node:process";

const result = spawnSync("supabase", ["test", "db", ...argv.slice(2)], {
  stdio: "inherit",
});

exit(result.status ?? 1);
