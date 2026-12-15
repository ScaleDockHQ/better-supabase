/**
 * Prepares what the local stack needs before `supabase start` or `supabase db
 * reset`: the git-ignored ES256 signing key that `supabase/config.jsonc` loads.
 * The key is created through the CLI's source entry, so a cold checkout needs
 * no build. An existing key is never touched.
 */
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { join } from "node:path";

export const SIGNING_KEYS = "supabase/signing_keys.json";

export type PrepareStep = readonly [
  label: string,
  command: string,
  args: readonly string[],
];

/** The preparation steps still missing, in order. */
export const prepareSteps = (state: {
  readonly hasSigningKey: boolean;
}): readonly PrepareStep[] =>
  state.hasSigningKey
    ? []
    : [
        [
          `Creating ${SIGNING_KEYS}`,
          "node",
          [
            "packages/better-supabase/src/cli/bin.ts",
            "dev",
            "keys",
            "--cwd",
            ".",
          ],
        ],
      ];

/** Runs the missing steps from `cwd`, one line each; silent when none. */
export function prepareLocalStack(cwd: string = process.cwd()): void {
  for (const [label, command, args] of prepareSteps({
    hasSigningKey: existsSync(join(cwd, SIGNING_KEYS)),
  })) {
    console.log(`${label}...`);

    const result = spawnSync(command, [...args], { cwd, stdio: "inherit" });

    if (result.status !== 0) {
      process.exit(result.status ?? 1);
    }
  }
}
