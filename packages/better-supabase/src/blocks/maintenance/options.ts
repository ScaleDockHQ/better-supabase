import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.maintenance.options`. */
export type MaintenanceSqlOptions = {
  /**
   * What a due plan opens: a dispatch work order (`"dispatch"`, the default) or
   * a task of the tasks block (`"tasks"`), through `generateTasks`.
   */
  readonly workItems?: "dispatch" | "tasks";
};

export const maintenanceSqlOptions: BlockOptionsSchema<MaintenanceSqlOptions> =
  blockOptions<MaintenanceSqlOptions>({
    workItems: option.string<"dispatch" | "tasks">({ default: "dispatch" }),
  });
