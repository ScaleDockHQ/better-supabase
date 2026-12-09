import { existsSync } from "node:fs";
import { posix } from "node:path";

import type {
  ApiConfig,
  ApiFile,
  EntityApiContext,
  EntityApiEmitter,
} from "./entity-api-shared.ts";

import { CliError } from "../core/errors.ts";
import { withSourceHash } from "../core/source-hash.ts";
import { MCP_TOOLS, NEXT_ROUTES } from "./entity-api-emitters.ts";
import { NEXT_OPENAPI_ROUTE, OPENAPI } from "./entity-api-openapi.ts";
import {
  invalid,
  LIST_QUERY,
  resolveApiEntities,
} from "./entity-api-shared.ts";

/**
 * Every emitter, by id. `next` also writes the OpenAPI route when `openapi`
 * runs.
 */
const ENTITY_API_EMITTERS: readonly EntityApiEmitter[] = [
  LIST_QUERY,
  NEXT_ROUTES,
  NEXT_OPENAPI_ROUTE,
  OPENAPI,
  MCP_TOOLS,
];

/** The emitter ids `gen.entityApi.emitters` takes. */
const ENTITY_API_TARGETS: readonly string[] = ["next", "openapi", "mcp"];

/** The emitters each target runs. */
function emittersFor(targets: readonly string[]): readonly EntityApiEmitter[] {
  const ids = new Set<string>();

  for (const target of targets) {
    if (!ENTITY_API_TARGETS.includes(target)) {
      throw invalid(
        `emitters: "${target}" is not one of ${ENTITY_API_TARGETS.join(", ")}.`,
      );
    }

    ids.add(target);
  }

  if (ids.has("next") || ids.has("mcp")) {
    ids.add("list");
  }

  if (ids.has("next") && ids.has("openapi")) {
    ids.add("next-openapi");
  }

  return ENTITY_API_EMITTERS.filter((emitter) => ids.has(emitter.id));
}

/** The context `gen api` renders with, from the config. */
export function entityApiContext(config: ApiConfig): EntityApiContext {
  const settings = config.gen.entityApi;

  if (settings === undefined) {
    throw new CliError(
      "config_invalid",
      'gen api needs `gen.entityApi` in the config: the block entities to serve, such as `{ entities: ["contracts.contract"] }`.',
    );
  }

  return {
    config,
    entities: resolveApiEntities(config),
    basePath: `/${(settings.basePath ?? "/api").replaceAll(/^\/+|\/+$/g, "")}`,
    dir: settings.dir ?? posix.join(posix.dirname(config.output), "api"),
    appDir:
      settings.appDir ??
      // The generated module's folder decides it too, so the first run, which
      // creates `src/`, picks the same folder as the next.
      (config.output.startsWith("src/") ||
      existsSync(posix.join(config.root, "src"))
        ? "src/app"
        : "app"),
    server: settings.server ?? {
      module: "@/lib/supabase/server",
      export: "bsb",
    },
    info: settings.info ?? { title: "Block API", version: "1.0.0" },
  };
}

/** Every file of `gen api`, editable files with their `@bsb-hash` line. */
export function emitEntityApi(context: EntityApiContext): readonly ApiFile[] {
  const targets = context.config.gen.entityApi?.emitters ?? ENTITY_API_TARGETS;

  return emittersFor(targets)
    .flatMap((emitter) => emitter.render(context))
    .map((file) =>
      file.editable
        ? { ...file, contents: withSourceHash(file.contents) }
        : file,
    );
}
