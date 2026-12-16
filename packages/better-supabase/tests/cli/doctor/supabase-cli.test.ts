import { beforeEach, describe, expect, it, vi } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import {
  getSupabaseCliCheck,
  parseConfigValidation,
  SUPABASE_CLI_RULES,
} from "../../../src/cli/doctor/supabase-cli.ts";
import { supabaseCli } from "../../../src/cli/exec.ts";
import {
  makeSupabaseConfig,
  supabaseConfigFromText,
} from "../../../src/cli/supabase-config.ts";

vi.mock(import("../../../src/cli/exec.ts"), async (importOriginal) => ({
  ...(await importOriginal()),
  supabaseCli: vi.fn<typeof supabaseCli>(),
}));

const output = (stdout: string, code = 0) => ({ code, stdout, stderr: "" });

const REPORT = JSON.stringify({
  valid: false,
  file: "supabase/config.toml",
  errors: [
    {
      code: "removed_key",
      path: "inbucket",
      reason: "removed",
      help: "rename [inbucket] to [local_smtp]",
      line: 5,
      column: 2,
    },
    { code: "invalid_value", path: "db.major_version", reason: "unsupported" },
  ],
  warnings: [{ code: "w", path: "api.x", reason: "odd" }],
});

function check(code: string, context: Partial<DoctorContext>) {
  const rule = SUPABASE_CLI_RULES.find((candidate) => candidate.code === code)!;

  // SAFETY: the rules read only the fields a test sets.
  return rule.check(context as DoctorContext);
}

describe("parseConfigValidation", () => {
  it("reads errors and warnings with their position", () => {
    expect(parseConfigValidation(REPORT)?.problems).toHaveLength(3);
    expect(parseConfigValidation(REPORT)?.problems[0]).toMatchObject({
      severity: "error",
      path: "inbucket",
      line: 5,
    });
  });

  it("rejects output that is not a validation report", () => {
    expect(parseConfigValidation("nope")).toBeUndefined();
    expect(parseConfigValidation('{"_tag":"Error"}')).toBeUndefined();
  });
});

describe("loadSupabaseCliCheck", () => {
  beforeEach(() => {
    vi.mocked(supabaseCli).mockReset();
  });

  it("validates with CLI 3.6.0 or newer", async () => {
    vi.mocked(supabaseCli)
      .mockResolvedValueOnce(output("3.6.0\n"))
      .mockResolvedValueOnce(output(REPORT, 1));

    const result = await getSupabaseCliCheck("/p", {});

    expect(result).toMatchObject({ version: "3.6.0" });
    expect("validation" in result && result.validation.file).toBe(
      "supabase/config.toml",
    );
  });

  it("does not run config validate on an older CLI", async () => {
    vi.mocked(supabaseCli).mockResolvedValueOnce(output("3.5.9\n"));

    expect(await getSupabaseCliCheck("/p", {})).toEqual({ version: "3.5.9" });
    expect(supabaseCli).toHaveBeenCalledOnce();
  });

  it("skips when no CLI runs", async () => {
    vi.mocked(supabaseCli).mockRejectedValueOnce(new Error("not found"));

    expect(await getSupabaseCliCheck("/p", {})).toEqual({
      skipped: "not found",
    });
  });
});

describe("BS710", () => {
  it("flags a CLI below 3.6.0", async () => {
    expect(
      await check("BS710", { supabaseCli: { version: "3.5.0" } }),
    ).toHaveLength(1);
    expect(await check("BS710", { supabaseCli: { version: "3.6.0" } })).toEqual(
      [],
    );
    expect(await check("BS710", { supabaseCli: { skipped: "x" } })).toEqual([]);
    expect(await check("BS710", {})).toEqual([]);
  });
});

describe("BS711", () => {
  it("reports each problem with file and line, and leaves db.major_version to BS712", async () => {
    const findings = await check("BS711", {
      supabaseCli: {
        version: "3.6.0",
        validation: parseConfigValidation(REPORT)!,
      },
    });

    expect(findings).toHaveLength(2);
    expect(findings[0]).toMatchObject({
      severity: "error",
      location: { file: "supabase/config.toml", line: 5 },
    });
    expect(findings[0]!.message).toContain("rename [inbucket] to [local_smtp]");
    expect(findings[1]).toMatchObject({ severity: "warning" });
  });
});

describe("BS712", () => {
  const toml = (major: number) =>
    supabaseConfigFromText(`[db]\nmajor_version = ${String(major)}\n`);

  it("errors on 13, warns on 14 and accepts 15 and later", async () => {
    expect(await check("BS712", { configToml: toml(13) })).toMatchObject([
      { severity: "error", location: { line: 2 } },
    ]);
    expect(await check("BS712", { configToml: toml(14) })).toMatchObject([
      { severity: "warning" },
    ]);
    expect(await check("BS712", { configToml: toml(17) })).toEqual([]);
    expect(await check("BS712", {})).toEqual([]);
  });
});

describe("BS717", () => {
  it("names the new form for a boolean stack in each config format", async () => {
    const toml = supabaseConfigFromText("[experimental]\nstack = true\n");

    const jsonc = supabaseConfigFromText(
      '{\n  "experimental": { "stack": false }\n}\n',
      "supabase/config.jsonc",
    );

    const [old] = await check("BS717", { configToml: toml });

    expect(old).toMatchObject({
      target: "supabase/config.toml:experimental.stack",
      location: { file: "supabase/config.toml", line: 2 },
    });
    expect(old!.message).toContain(
      "`[experimental.stack]` with `enabled = true`",
    );
    expect((await check("BS717", { configToml: jsonc }))[0]!.message).toContain(
      '`"stack": { "enabled": false }` under `"experimental"`',
    );
  });

  it("reads the file as written when @supabase/config decoded the boolean", async () => {
    const decoded = makeSupabaseConfig({
      path: "supabase/config.toml",
      dir: "supabase",
      format: "toml",
      text: "[experimental]\nstack = true\n",
      document: { experimental: { stack: { enabled: true } } },
      parser: "@supabase/config",
    });

    expect(await check("BS717", { configToml: decoded })).toHaveLength(1);
  });

  it("reports the old variable, and nothing under the new names", async () => {
    expect(
      await check("BS717", { shellEnv: { SUPABASE_EXPERIMENTAL_STACK: "1" } }),
    ).toMatchObject([{ target: "SUPABASE_EXPERIMENTAL_STACK" }]);
    expect(
      await check("BS717", {
        configToml: supabaseConfigFromText(
          "[experimental.stack]\nenabled = true\n",
        ),
        shellEnv: { SUPABASE_EXPERIMENTAL_STACK_ENABLED: "1" },
      }),
    ).toEqual([]);
    expect(await check("BS717", {})).toEqual([]);
  });
});
