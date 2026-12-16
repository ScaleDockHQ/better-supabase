import { readdirSync, statSync } from "node:fs";
import { join } from "node:path";

const LIMIT_BYTES = 15 * 1024 * 1024;
const ROOT = join(import.meta.dirname, "..", ".next", "server", "app");

function* files(directory: string): Generator<string> {
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name);

    if (entry.isDirectory()) {
      yield* files(path);
    } else if (/\.(html|rsc)$/u.test(entry.name)) {
      yield path;
    }
  }
}

const oversized = [...files(ROOT)]
  .map((path) => ({ path, size: statSync(path).size }))
  .filter(({ size }) => size > LIMIT_BYTES);

for (const { path, size } of oversized) {
  console.error(
    `${path.slice(ROOT.length)} is ${(size / 1024 / 1024).toFixed(2)} MB, over the ${String(LIMIT_BYTES / 1024 / 1024)} MB guard (Vercel fails ISR pages at 20 MB).`,
  );
}

if (oversized.length > 0) {
  process.exit(1);
}
