import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { AnyCommand, CliValues } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";

import { defineCliCommand } from "../core/command.ts";
import { applyPlan, changeLines } from "../core/files.ts";
import { display } from "../core/io.ts";
import { commandMeta } from "../core/manifest.ts";
import {
  readSupabaseConfig,
  supabaseDir,
  tomlGet,
} from "../supabase-config.ts";

const ARGS = {
  out: {
    type: "string",
    description: "Defaults to keys.output, then supabase/signing_keys.json",
    valueHint: "file",
  },
  rotate: {
    type: "boolean",
    description:
      "Put a new key first (it signs) and keep the old ones (they still verify)",
  },
  force: { type: "boolean", description: "Replace the file" },
  "if-missing": {
    type: "boolean",
    description:
      "Create the file only when it is absent and exit 0 without a change when it exists",
  },
  "dry-run": {
    type: "boolean",
    description: "Print what would change and write nothing",
  },
} as const;

export type KeysOptions = CliValues<typeof ARGS>;

interface SigningKey {
  readonly kty: "EC";
  readonly kid: string;
  readonly use: "sig";
  readonly key_ops: readonly string[];
  readonly alg: "ES256";
  readonly ext: true;
  readonly crv: string;
  readonly x: string;
  readonly y: string;
  readonly d: string;
}

async function createSigningKey(): Promise<SigningKey> {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );

  const jwk = await crypto.subtle.exportKey("jwk", pair.privateKey);

  return {
    kty: "EC",
    kid: crypto.randomUUID(),
    use: "sig",
    key_ops: ["sign", "verify"],
    alg: "ES256",
    ext: true,
    crv: jwk.crv!,
    x: jwk.x!,
    y: jwk.y!,
    d: jwk.d!,
  };
}

async function runKeys(
  config: ResolvedConfig,
  args: KeysOptions,
): Promise<CommandResult> {
  const dir = supabaseDir(config.root);
  const out = args.out ?? config.keys.file ?? `${dir}/signing_keys.json`;
  const path = resolve(config.root, out);
  const rotate = args.rotate === true;
  const exists = existsSync(path);

  if (exists && args["if-missing"] === true && !rotate && args.force !== true) {
    return {
      code: 0,
      output: `${display(config.root, out)} exists. Nothing to do.`,
      data: { file: display(config.root, out), files: [], created: false },
    };
  }

  if (exists && !rotate && args.force !== true) {
    return {
      code: 1,
      error: `${display(config.root, out)} exists. Use --rotate to add a key or --force to replace it.`,
    };
  }

  // SAFETY: the keys file is a JSON list that this command writes.
  const previous: unknown[] =
    exists && rotate
      ? (JSON.parse(await readFile(path, "utf-8")) as unknown[])
      : [];

  if (!Array.isArray(previous)) {
    return {
      code: 1,
      errorCode: "invalid_input",
      error: `${display(config.root, out)} is not a JSON array of keys.`,
    };
  }

  const key = await createSigningKey();

  const applied = await applyPlan(
    {
      // The supabase folder can sit above the package in a monorepo.
      root:
        args.out === undefined && config.keys.file === undefined
          ? resolve(config.root, dir, "..")
          : config.root,
      base: config.root,
      regenerate: "better-supabase dev keys --rotate",
      files: [
        {
          path,
          contents: `${JSON.stringify([key, ...previous], null, 2)}\n`,
          mode: 0o600,
          secret: true,
          note: `key ${key.kid}${previous.length > 0 ? `, ${previous.length} older key${previous.length === 1 ? "" : "s"} kept for verification` : ""}`,
        },
      ],
    },
    { "dry-run": args["dry-run"] },
  );

  const lines = changeLines(applied);

  const project = await readSupabaseConfig(config.root);

  const configured =
    project !== undefined &&
    tomlGet(project.document, ["auth", "signing_keys_path"]) !== undefined;

  if (!configured) {
    const relativeToSupabase = out.startsWith(`${dir}/`)
      ? `./${out.slice(dir.length + 1)}`
      : out;

    lines.push(
      "",
      `Add it to ${project?.path ?? `${dir}/config.toml`} and restart the stack:`,
      ...((project?.format ?? "toml") === "toml"
        ? ["  [auth]", `  signing_keys_path = "${relativeToSupabase}"`]
        : [`  "auth": { "signing_keys_path": "${relativeToSupabase}" }`]),
    );
  }

  const gitignored = [
    resolve(config.root, ".gitignore"),
    resolve(config.root, dir, ".gitignore"),
  ];

  let ignored = false;

  for (const file of gitignored) {
    if (
      existsSync(file) &&
      (await readFile(file, "utf-8")).includes("signing_keys")
    ) {
      ignored = true;
    }
  }

  if (!ignored) {
    lines.push(
      "",
      `Warning: add ${out} to .gitignore; it holds a private key.`,
    );
  }

  return {
    code: 0,
    output: lines.join("\n"),
    data: {
      file: display(config.root, out),
      files: applied.changes,
      kid: key.kid,
      created: true,
      kept: previous.length,
      configured,
      gitignored: ignored,
    },
  };
}

export const keysCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("dev keys"),
  args: ARGS,
  run: (args, { config }) => runKeys(config, args),
});
