import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.maintenance.options`. */
export type MaintenanceSqlOptions = {
  /**
   * What a due plan opens: a dispatch work order (`"dispatch"`, the default) or
   * a task of the tasks block (`"tasks"`), through `generateTasks`.
   */
  readonly workItems?: "dispatch" | "tasks";
  /**
   * Whether the qualifications a plan requires are checked again when its work
   * is completed: the technician of a work order, or the person who completes a
   * task. Needs the `qualifications` block. Default `false`, which checks a
   * technician only on assignment.
   */
  readonly requalifyOnCompletion?: boolean;
};

export const maintenanceSqlOptions: BlockOptionsSchema<MaintenanceSqlOptions> =
  blockOptions<MaintenanceSqlOptions>({
    workItems: option.string<"dispatch" | "tasks">({ default: "dispatch" }),
    requalifyOnCompletion: option.boolean({ default: false }),
  });
