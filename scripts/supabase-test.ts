// `pnpm supabase:test`: the pgTAP files through `supabase test db`, on a
// database that holds the library seed only (`scripts/seed-state.ts`).
import { spawnSync } from "node:child_process";
import { argv, exit } from "node:process";

import { stackEnv } from "./regen.ts";
import { hasExampleRows, LIBRARY_RESET } from "./seed-state.ts";

const url = stackEnv()["SUPABASE_DB_URL"];

if (url !== undefined && (await hasExampleRows(url))) {
  console.error(`supabase:test: ${LIBRARY_RESET}`);
  exit(1);
}

const result = spawnSync("supabase", ["test", "db", ...argv.slice(2)], {
  stdio: "inherit",
});

exit(result.status ?? 1);
