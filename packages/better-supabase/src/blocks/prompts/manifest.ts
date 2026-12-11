import type { BlockOf } from "../define-block.ts";
import type { PromptsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { promptsEvents } from "./events.ts";
import { promptListSurface } from "./lists.ts";
import { promptsSqlOptions } from "./options.ts";
import { createPrompts } from "./prompts.ts";

/** The `prompts` block's manifest (ADR 0029). */
export const promptsBlock: BlockOf<
  "prompts",
  typeof createPrompts,
  PromptsEvents
> = defineBlock({
  name: "prompts",
  sql: ["prompts"],
  options: { prompts: promptsSqlOptions },
  events: promptsEvents,
  create: createPrompts,
  category: "ai",
  entities: { prompt: { ...promptListSurface, mutability: "read-only" } },
  description:
    "Versioned prompt templates by name, per tenant or for the whole system, with labels such as production that point at one version; a label that moves records prompt_label.changed. Only the service role reads and writes them.",
});
