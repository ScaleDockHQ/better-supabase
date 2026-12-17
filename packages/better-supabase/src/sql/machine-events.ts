import type { BlockSqlLayout } from "./module-types.ts";

import { moduleContext } from "./module-context.ts";
import { machines, otherRecorder } from "./modules/state-machine-options.ts";

/** The machines whose events the `state-machine` block records. */
export interface RecordedMachines {
  /** The machines that record `<name>.status_changed`. */
  readonly names: readonly string[];
  /** The ones with `lifecycle`, which also record pauses, resumes and flags. */
  readonly lifecycles: readonly string[];
}

/**
 * The machines of the config and the ones the installed blocks add, without
 * those whose entity's own block records the change itself.
 */
export function recordedMachines(
  layout: BlockSqlLayout,
  installed: readonly string[],
): RecordedMachines {
  if (!installed.includes("state-machine")) {
    return { names: [], lifecycles: [] };
  }

  const ctx = moduleContext("state-machine", layout, installed);

  if (ctx.mode === "custom") {
    return { names: [], lifecycles: [] };
  }

  const all = machines(ctx);

  return {
    names: all
      .filter((item) => otherRecorder(ctx, item) === undefined)
      .map((item) => item.name),
    lifecycles: all.filter((item) => item.lifecycle).map((item) => item.name),
  };
}
