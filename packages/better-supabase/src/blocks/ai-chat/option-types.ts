// Types of the ai-chat block options, in their own file so the options
// registry reaches no block client.

/** `blocks.ai-chat.options.messages`: how the message table is keyed and shaped. */
export interface AiChatMessageStorage {
  /**
   * `uuid` keys messages by uuid; client ids must then be uuids. Default
   * `text`.
   */
  readonly key?: "text" | "uuid";
  /**
   * `false` keeps one linear list per chat. Default: a tree when `parent_id`
   * exists.
   */
  readonly tree?: boolean;
  /** `native` stores the SDK's own parts. Default `canonical`. */
  readonly parts?: "canonical" | "native";
}
