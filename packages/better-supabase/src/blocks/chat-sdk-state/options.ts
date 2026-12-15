import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks["chat-sdk-state"].options`. */
export type ChatSdkStateSqlOptions = {
  /**
   * `"state-pg"` shapes the tables like `@chat-adapter/state-pg` (text values,
   * a `seq` key inside a composite primary key), so either adapter reads the
   * other's rows. Map `columns.lists.id` and `columns.queues.id` to `seq` with
   * it. Default `"block"`.
   */
  readonly storage?: "block" | "state-pg";
};

export const chatSdkStateSqlOptions: BlockOptionsSchema<ChatSdkStateSqlOptions> =
  blockOptions<ChatSdkStateSqlOptions>({
    storage: option.string<"block" | "state-pg">({ default: "block" }),
  });
