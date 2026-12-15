import { channel } from "node:diagnostics_channel";
import { chmod, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { env as processEnv, execPath } from "node:process";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { EXEC_CHANNEL } from "../../src/cli/core/trace.ts";
import { parseEnv } from "../../src/cli/env.ts";
import {
  requireCli,
  runProcess,
  spawnInherited,
  supabaseCli,
  supabaseCliVersion,
  withoutStackDeprecation,
} from "../../src/cli/exec.ts";

const MISSING = "bsb-no-such-command-4f1c";

describe("runProcess", () => {
  let cwd: string;

  beforeEach(async () => {
    cwd = await mkdtemp(join(tmpdir(), "better-supabase-exec-"));
  });

  afterEach(async () => {
    await rm(cwd, { recursive: true, force: true });
  });

  it("captures the output and exit code with the process environment", async () => {
    const env = parseEnv({ ...processEnv, BSB_EXEC_PROBE: "seen" });

    const result = await runProcess(
      execPath,
      [
        "-e",
        "process.stdout.write(process.env.BSB_EXEC_PROBE); process.stderr.write('warn'); process.exit(3)",
      ],
      cwd,
      env,
    );

    expect(result).toEqual({ code: 3, stdout: "seen", stderr: "warn" });
  });

  it("adds per-process variables on top of the run's environment", async () => {
    const env = parseEnv({ ...processEnv, BSB_EXEC_PROBE: "seen" });

    const result = await runProcess(
      execPath,
      [
        "-e",
        "process.stdout.write(process.env.BSB_EXEC_PROBE + ' ' + process.env.PGPASSWORD)",
      ],
      cwd,
      env,
      { env: { PGPASSWORD: "secret" } },
    );

    expect(result.stdout).toBe("seen secret");
  });

  it("publishes each run to the trace channel", async () => {
    const events: unknown[] = [];

    const listener = (event: unknown): void => {
      events.push(event);
    };

    channel(EXEC_CHANNEL).subscribe(listener);

    try {
      await runProcess(execPath, ["-e", ""], cwd, {});
    } finally {
      channel(EXEC_CHANNEL).unsubscribe(listener);
    }

    expect(events).toEqual([
      expect.objectContaining({ command: execPath, cwd, code: 0 }),
    ]);
  });

  it("returns 127 for a command that can't start", async () => {
    const result = await runProcess(MISSING, [], cwd, {});

    expect(result.code).toBe(127);
  });

  it("stops the command when the signal aborts", async () => {
    const controller = new AbortController();

    const running = runProcess(
      execPath,
      ["-e", "setTimeout(() => {}, 60_000)"],
      cwd,
      {},
      { signal: controller.signal },
    );

    controller.abort();

    expect((await running).code).not.toBe(0);
  });
});

describe("spawnInherited", () => {
  const options = { cwd: tmpdir(), env: processEnv };

  it("resolves to the exit code", async () => {
    expect(
      await spawnInherited(execPath, ["-e", "process.exit(4)"], options),
    ).toBe(4);
  });

  it("adds 128 to the signal that ended the command", async () => {
    expect(
      await spawnInherited(
        execPath,
        ["-e", "process.kill(process.pid, 'SIGTERM')"],
        options,
      ),
    ).toBe(143);
  });

  it("returns 127 for a command that can't start", async () => {
    expect(await spawnInherited(MISSING, [], options)).toBe(127);
  });
});

describe("supabaseCli", () => {
  it("fails with supabase_cli_missing when $SUPABASE_BIN can't start", async () => {
    await expect(
      supabaseCli(["--version"], tmpdir(), { SUPABASE_BIN: MISSING }),
    ).rejects.toMatchObject({ code: "supabase_cli_missing" });
  });

  it("returns the result of an aborted call instead of failing", async () => {
    const controller = new AbortController();
    controller.abort();

    const result = await supabaseCli(
      ["--version"],
      tmpdir(),
      { SUPABASE_BIN: MISSING },
      { signal: controller.signal },
    );

    expect(result.code).toBe(127);
  });
});

describe("supabaseCliVersion and requireCli", () => {
  let dir: string;

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "better-supabase-cli-"));
  });

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  async function fake(output: string): Promise<{ SUPABASE_BIN: string }> {
    const bin = join(dir, "supabase");

    await writeFile(bin, `#!/bin/sh\necho '${output}'\n`);
    await chmod(bin, 0o755);

    return { SUPABASE_BIN: bin };
  }

  it("reads the version the CLI prints", async () => {
    expect(await supabaseCliVersion(dir, await fake("3.2.1"))).toBe("3.2.1");
    expect(
      await supabaseCliVersion(dir, await fake("garbage")),
    ).toBeUndefined();
  });

  it("fails with supabase_cli_too_old below the minimum and names both versions", async () => {
    const error = await requireCli(
      "config validate",
      dir,
      await fake("3.1.0"),
    ).catch((cause: unknown) => cause);

    expect(error).toMatchObject({ code: "supabase_cli_too_old" });
    expect(String(error)).toContain("3.3.0");
    expect(String(error)).toContain("3.1.0");
  });

  it("passes at the minimum, and when the version is unreadable", async () => {
    await expect(
      requireCli("stack prune", dir, await fake("3.3.0")),
    ).resolves.toBeUndefined();
    await expect(
      requireCli("stack prune", dir, await fake("garbage")),
    ).resolves.toBeUndefined();
  });
});

describe("withoutStackDeprecation", () => {
  it("drops the 3.6.0 stack opt-in warnings and keeps every other line", () => {
    const stderr = [
      "Warning: `SUPABASE_EXPERIMENTAL_STACK` is deprecated; use `SUPABASE_EXPERIMENTAL_STACK_ENABLED`.",
      "Warning: Setting `experimental.stack` to a boolean is deprecated; set `experimental.stack.enabled` to `true`.",
      "Warning: stack logs is deprecated and will be removed in v4.",
      "error: boom",
    ].join("\n");

    expect(withoutStackDeprecation(stderr)).toBe(
      "Warning: stack logs is deprecated and will be removed in v4.\nerror: boom",
    );
    expect(withoutStackDeprecation("plain")).toBe("plain");
  });
});
