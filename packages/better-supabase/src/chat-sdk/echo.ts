/** How long a post's id is remembered, so its echo from the platform is skipped. */
export const ECHO_TTL_MS: number = 24 * 60 * 60 * 1000;

/** The Chat state key that marks a platform message as the bot's own post. */
export const echoKey = (adapter: string, id: string): string =>
  `better-supabase:inbox:echo:${adapter}:${id}`;
