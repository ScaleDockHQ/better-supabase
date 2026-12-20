import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.messaging.options`. */
export type MessagingSqlOptions = {
  /** The Realtime topic prefix: pings go to `<topic>:<conversation id>`. */
  readonly topic?: string;
  /** `1` keeps threads one level deep; `unlimited` nests replies. */
  readonly threadDepth?: 1 | "unlimited";
  readonly maxBodyLength?: number;
  /** Seconds an author may edit a message; `0` for always. */
  readonly editWindow?: number;
  /** The jobs queue that sends scheduled messages. */
  readonly scheduleQueue?: string;
  /**
   * `false` sends no `message.mentioned`, `message.direct` or `message.replied`
   * notification.
   */
  readonly notify?: boolean;
  /**
   * An app function `"schema.function"`, `(document jsonb) returns boolean`.
   * `sendMessage` and `editMessage` refuse a document it doesn't answer true
   * for with `MESSAGING_DOCUMENT_INVALID`. Without it a document is any JSON.
   */
  readonly documentCheck?: string;
};

export const messagingSqlOptions: BlockOptionsSchema<MessagingSqlOptions> =
  blockOptions<MessagingSqlOptions>({
    topic: option.string({ default: "messages", client: true }),
    threadDepth: option.unknown(),
    maxBodyLength: option.number({ default: 40_000 }),
    editWindow: option.number({ default: 0 }),
    scheduleQueue: option.string({ default: "messaging" }),
    notify: option.boolean({ default: true }),
    documentCheck: option.string(),
  });
