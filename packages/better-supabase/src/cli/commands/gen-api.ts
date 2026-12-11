import type { ResolvedConfig } from "../../config/index.ts";
import type { AnyCommand } from "../core/command.ts";
import type { FilePlan, PlanFlags } from "../core/files.ts";
import type { CommandResult } from "../core/io.ts";

import { defineCliCommand } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import { APP_EDITED, applyPlan, PLAN_ARGS, planResult } from "../core/files.ts";
import { commandMeta } from "../core/manifest.ts";
import { sameSource } from "../core/source-hash.ts";
import { entityApiOpenApi } from "../gen/entity-api-openapi.ts";
import { emitEntityApi, entityApiContext } from "../gen/entity-api.ts";
import { validateDocument } from "../spec/validate.ts";

const ARGS: typeof PLAN_ARGS = PLAN_ARGS;

/** The flags `runGenApi` reads. */
export type GenApiValues = Pick<PlanFlags, "check" | "dry-run" | "force">;

/**
 * Writes the REST routes, the OpenAPI document and the MCP tools of the block
 * entities in `gen.entityApi` (ADR 1333). The document is checked against the
 * OpenAPI 3.2 schema before anything is written.
 */
export async function runGenApi(
  config: ResolvedConfig,
  args: GenApiValues,
): Promise<CommandResult> {
  const context = entityApiContext(config);
  const files = emitEntityApi(context);

  const invalid = (
    await validateDocument("openapi", "3.2", entityApiOpenApi(context))
  ).filter((diagnostic) => diagnostic.severity === "error");

  if (invalid.length > 0) {
    throw new CliError(
      "config_invalid",
      `gen api built an OpenAPI document that does not validate: ${invalid
        .map(
          (each) =>
            `${each.message}${each.pointer ? ` at ${each.pointer}` : ""}`,
        )
        .join("; ")}`,
    );
  }

  const plan: FilePlan = {
    root: config.root,
    regenerate: "better-supabase gen api",
    files: files.map((file) => ({
      path: file.path,
      contents: file.contents,
      ...(file.editable
        ? { policy: "editable" as const, same: sameSource }
        : { policy: "generated" as const }),
    })),
  };

  const applied = await applyPlan(plan, args);

  const kept = applied.changes.filter(({ reason }) => reason === APP_EDITED);

  return planResult(plan, applied, {
    ...(kept.length === 0
      ? {}
      : {
          summary: `Kept ${kept.length === 1 ? "1 file" : `${String(kept.length)} files`} the app edited. Delete one to write it again.`,
        }),
    data: {
      entities: context.entities.map((entity) => ({
        entity: entity.entity,
        path: `${context.basePath}/${entity.path}`,
        operations: entity.operations,
      })),
    },
  });
}

export const genApiCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("gen api"),
  args: ARGS,
  run: (args, { config }) => runGenApi(config, args),
});
