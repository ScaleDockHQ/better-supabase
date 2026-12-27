import { subscribe } from "node:diagnostics_channel";
import { afterEach } from "vitest";

import type { ResultEvent } from "../../src/cli/core/trace.ts";

import { RESULT_CHANNEL } from "../../src/cli/core/trace.ts";

/** What the commands of the running test answered, as `--json` prints it. */
const answers: { readonly command: string; readonly data: string }[] = [];

subscribe(RESULT_CHANNEL, (message) => {
  // SAFETY: run.ts publishes only ResultEvent objects on RESULT_CHANNEL.
  const { command, data } = message as ResultEvent;

  if (data !== undefined) {
    answers.push({ command, data: JSON.stringify(data) });
  }
});

// Holds every answer a test gets from a built-in command against the schema
// that `--help --json` publishes for it. The schemas load on the first answer,
// so a file that runs no command does not pay for them.
afterEach(async () => {
  if (answers.length === 0) {
    return;
  }

  const { dataProblems } = await import("../cli/data-validator.ts");

  const found = answers
    .splice(0)
    .flatMap(({ command, data }) => dataProblems(command, JSON.parse(data)));

  if (found.length > 0) {
    throw new Error(found.join("\n"));
  }
});
