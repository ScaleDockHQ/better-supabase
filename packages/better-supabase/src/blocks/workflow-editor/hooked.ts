import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  BuilderOptions,
  RunInput,
  TestRunInput,
  WorkflowBuilderHooks,
  WorkflowEditor,
} from "./types.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";

/**
 * The builder with `options.hooks` around `run`, `test` and each group's
 * methods.
 */
export function hooked<F extends object>(
  builder: WorkflowEditor<F>,
  options: Pick<BuilderOptions<StandardSchemaV1 | undefined>, "logger"> & {
    readonly hooks?: WorkflowBuilderHooks<F>;
  },
): WorkflowEditor<F> {
  const hooks = options.hooks;

  if (hooks === undefined) {
    return builder;
  }

  const logger = options.logger ? { logger: options.logger } : {};

  const block = (group: string) => ({
    block: `workflow-editor.${group}`,
    ...logger,
  });

  const top = withBlockHooks(
    {
      run: (input: RunInput) => builder.run(input),
      test: (input: TestRunInput) => builder.test(input),
    },
    {
      ...(hooks.run === undefined ? {} : { run: hooks.run }),
      ...(hooks.test === undefined ? {} : { test: hooks.test }),
    },
    { block: "workflow-editor", ...logger },
  );

  const triggers = withBlockHooks(
    builder.triggers,
    hooks.triggers,
    block("triggers"),
  );

  return {
    ...builder,
    run: top.run,
    test: top.test,
    definitions: withBlockHooks(
      builder.definitions,
      hooks.definitions,
      block("definitions"),
    ),
    versions: withBlockHooks(
      builder.versions,
      hooks.versions,
      block("versions"),
    ),
    triggers,
    credentials: withBlockHooks(
      builder.credentials,
      hooks.credentials,
      block("credentials"),
    ),
    steps: withBlockHooks(builder.steps, hooks.steps, block("steps")),
    nodeKinds: withBlockHooks(
      builder.nodeKinds,
      hooks.nodeKinds,
      block("nodeKinds"),
    ),
    nodeRuns: withBlockHooks(
      builder.nodeRuns,
      hooks.nodeRuns,
      block("nodeRuns"),
    ),
    alerts: withBlockHooks(builder.alerts, hooks.alerts, block("alerts")),
    starters: withBlockHooks(
      builder.starters,
      hooks.starters,
      block("starters"),
    ),
  };
}
