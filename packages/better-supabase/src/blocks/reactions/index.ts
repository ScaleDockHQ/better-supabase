export {
  createReactions,
  type CustomEmoji,
  type CustomEmojiInput,
  type ReactionActors,
  type ReactionCount,
  type Reactions,
  type ReactionsOptions,
  reactionsTopic,
  type ReactOptions,
  type VoteOptions,
  type VoteTally,
  type VoteValue,
} from "./reactions.ts";

export {
  EMOJI_SHORTCODE,
  isRgiEmoji,
  normalizeEmoji,
} from "../../text/emoji.ts";

export { EMOJI_UNICODE_VERSION } from "../../text/emoji-data.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport } from "../../core/block-transport.ts";

export { createReactionsController } from "./client.ts";

export type {
  ReactionsActions,
  ReactionsController,
  ReactionsControllerOptions,
  ReactionsSnapshot,
} from "./client.ts";

export { reactionsBlock } from "./manifest.ts";

export { reactionsEvents } from "./events.ts";

export type { ReactionsEvents } from "./events.ts";
