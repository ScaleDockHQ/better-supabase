import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, describe, expect, it } from "vitest";

import { run } from "../../../src/cli/core/run.ts";

const dir = await mkdtemp(join(tmpdir(), "bsb-keys-"));
const file = join(dir, "supabase/signing_keys.json");

afterAll(() => rm(dir, { recursive: true, force: true }));

describe("dev keys --if-missing", () => {
  it("creates the file when absent, then leaves it alone and exits 0", async () => {
    await mkdir(join(dir, "supabase"), { recursive: true });
    await writeFile(join(dir, "supabase/config.toml"), "[auth]\n");
    await writeFile(join(dir, "package.json"), "{}");

    expect(
      (await run(["dev", "keys", "--if-missing", "--cwd", dir])).code,
    ).toBe(0);

    const first = await readFile(file, "utf-8");

    expect(JSON.parse(first)).toHaveLength(1);

    const again = await run(["dev", "keys", "--if-missing", "--cwd", dir]);

    expect(again.code).toBe(0);
    expect(await readFile(file, "utf-8")).toBe(first);
  });

  it("still refuses an existing file without the flag", async () => {
    expect((await run(["dev", "keys", "--cwd", dir])).code).toBe(1);
  });
});
