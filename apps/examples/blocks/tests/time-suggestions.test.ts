import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { planningSuggestions } from "../src/time-suggestions.ts";

describe("planningSuggestions", () => {
  it("saves a planned day only after approval", async () => {
    const saved: unknown[] = [];

    const port = planningSuggestions(
      [{ userId: "u", on: "2026-04-13", minutes: 480 }],
      async (entry) => {
        saved.push(entry);
      },
    );

    const { suggestions } = await port.suggest({
      userId: "u",
      on: Temporal.PlainDate.from("2026-04-13"),
    });

    expect(saved).toEqual([]);

    await port.approve({
      suggestionId: suggestions[0]?.id ?? "",
      approvedBy: "boss",
    });

    expect(saved).toHaveLength(1);
  });
});
