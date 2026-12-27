import { existsSync } from "node:fs";
import { mkdir, mkdtemp, realpath, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { DoctorValues } from "../../../src/cli/commands/doctor.ts";
import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import {
  doctorCommand,
  runDoctor as runDoctorUnchecked,
} from "../../../src/cli/commands/doctor.ts";
import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import {
  PROVIDER_DOCTOR_RULES,
  providerFindings,
} from "../../../src/cli/doctor/provider-doctor.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { checkingData } from "../data-validator.ts";
import { snapshotFixture as fixture } from "../fixtures/library.ts";

const runDoctor = checkingData("doctor", runDoctorUnchecked);

describe("BS705", () => {
  it("is registered", () => {
    expect(RULES.some((rule) => rule.code === "BS705")).toBe(true);
  });

  it("reads findings from an object or a list", () => {
    const entry = {
      code: "PD001",
      severity: "error",
      message: "m",
      target: "public.notes",
    };

    const expected = [
      expect.objectContaining({
        severity: "error",
        target: "PD001 public.notes",
        title: "PD001",
      }),
    ];

    expect(providerFindings(JSON.stringify({ findings: [entry] }))).toEqual(
      expected,
    );
    expect(providerFindings(JSON.stringify([entry]))).toEqual(expected);
  });

  it("rejects output of another shape", () => {
    expect(providerFindings("nope")).toBeUndefined();
    expect(
      providerFindings(JSON.stringify({ findings: [{ code: 1 }] })),
    ).toBeUndefined();
  });

  it("defaults a missing severity to warning", () => {
    expect(
      providerFindings(JSON.stringify([{ code: "PD2", message: "m" }]))?.[0]
        ?.severity,
    ).toBe("warning");
  });
});

const runRule = (command: readonly string[] | undefined) =>
  PROVIDER_DOCTOR_RULES[0]!.check({
    config: {
      root: process.cwd(),
      authorization:
        command === undefined ? undefined : { doctor: { command } },
    },
  } as unknown as DoctorContext);

describe("BS705 check", () => {
  it("runs nothing without a command", async () => {
    expect(await runRule(undefined)).toEqual([]);
  });

  it("reads the findings the command prints, even when it exits non-zero", async () => {
    const script = `console.log(JSON.stringify([{ code: "PD9", message: "m", severity: "info", title: "T", help: "h" }])); process.exit(1)`;

    expect(await runRule(["node", "-e", script])).toEqual([
      { severity: "info", title: "T", message: "m", target: "PD9", help: "h" },
    ]);
  });

  it("reports an empty command, silent output and output of another shape", async () => {
    const [empty] = await runRule([]);
    const [silent] = await runRule(["node", "-e", ""]);
    const [malformed] = await runRule(["node", "-e", "console.log('{}')"]);

    expect(empty?.message).toContain("the command is empty");
    expect(silent?.message).toContain("gave no findings: it printed nothing");
    expect(malformed?.message).toContain("printed JSON that is not");
  });

  it("reports the error of a command that cannot start", async () => {
    const [missing] = await runRule(["bs-no-such-command-xyz"]);

    expect(missing?.message).toContain("ENOENT");
  });
});

describe("BS705 in runRules", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-provider-start-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  it("reads the run runRules started instead of running the command again", async () => {
    const given = [{ message: "started", target: "PD1" }];

    const found = await PROVIDER_DOCTOR_RULES[0]!.check({
      config: {
        root: process.cwd(),
        authorization: { doctor: { command: ["bs-no-such-command-xyz"] } },
      },
      providerDoctor: Promise.resolve(given),
    } as unknown as DoctorContext);

    expect(found).toBe(given);
  });

  it("starts the provider's doctor before the rules that come first", async () => {
    const marker = join(root, "started");
    const script = `require("node:fs").writeFileSync(${JSON.stringify(marker)}, ""); console.log(JSON.stringify([{ code: "PD1", message: "m" }]))`;

    const waitsForMarker = {
      code: "BS000",
      severity: "info" as const,
      title: "Waits for the provider's doctor",
      description: "",
      check: async () => {
        for (let tries = 0; tries < 200 && !existsSync(marker); tries += 1) {
          await new Promise((done) => {
            setTimeout(done, 25);
          });
        }

        return existsSync(marker) ? [{ message: "the provider started" }] : [];
      },
    };

    const config = resolveConfig(
      {
        // SAFETY: only the fields doctor reads are set.
        authorization: {
          apiVersion: 1,
          name: "stub",
          functions: {},
          doctor: { command: [process.execPath, "-e", script] },
        },
      } as never,
      root,
    );

    const findings = await runRules(
      {
        config,
        snapshot: await parseSnapshot(fixture),
        configToml: undefined,
        envFiles: [],
        gitignore: "",
        sources: [],
      },
      [waitsForMarker, ...RULES.filter((rule) => rule.code === "BS705")],
    );

    expect(findings.map((finding) => [finding.code, finding.message])).toEqual([
      ["BS000", "the provider started"],
      ["BS705", "m"],
    ]);
  });
});

describe("the provider's doctor command", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-provider-doctor-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const run = async (
    command: string[],
    timeoutMs?: number,
    extra: string[] = [],
  ) =>
    runDoctor(
      resolveConfig(
        {
          // SAFETY: only the fields doctor reads are set.
          authorization: {
            apiVersion: 1,
            name: "stub",
            functions: {},
            doctor: {
              command,
              ...(timeoutMs === undefined ? {} : { timeoutMs }),
            },
          },
        } as never,
        root,
      ),
      parseCommandArgs(doctorCommand, [
        "--only",
        "BS705",
        "--json",
        ...extra,
      ]) as DoctorValues,
      {},
      {
        snapshot: await parseSnapshot(fixture),
        database: { skipped: "no database URL" },
        advisors: { skipped: "no database URL" },
      },
    );

  it("names authorization.doctor.timeoutMs when the command times out", async () => {
    const result = await run(
      [process.execPath, "-e", "setTimeout(() => {}, 10000)"],
      200,
    );

    const found = (
      result.data as { findings: { code: string; message: string }[] }
    ).findings;

    expect(found).toHaveLength(1);
    expect(found[0]).toMatchObject({ code: "BS705" });
    expect(found[0]?.message).toContain("authorization.doctor.timeoutMs");
  });

  it("fails the run under the default --fail-on for a provider error", async () => {
    const output = JSON.stringify({
      findings: [{ code: "PD001", severity: "error", message: "broken" }],
    });

    const result = await run([
      process.execPath,
      "-e",
      `console.log(${JSON.stringify(output)})`,
    ]);

    expect(result.code).not.toBe(0);
  });

  it("runs the provider doctor in authorization.doctor.cwd relative to the project root", async () => {
    const nested = join(root, "packages", "identity");

    await mkdir(nested, { recursive: true });

    const script =
      "console.log(JSON.stringify([{ code: 'PD_CWD', message: process.cwd() }]))";

    const found = await PROVIDER_DOCTOR_RULES[0]!.check({
      config: {
        root,
        authorization: {
          doctor: {
            command: [process.execPath, "-e", script],
            cwd: "packages/identity",
          },
        },
      },
    } as unknown as DoctorContext);

    expect(found).toHaveLength(1);
    expect(found[0]?.target).toBe("PD_CWD");
    expect(await realpath(found[0]!.message)).toBe(await realpath(nested));
  });
});
