import * as v from "valibot";
import { describe, expect, it } from "vitest";

import { defineEvents, event, mergeEvents } from "../../src/core/event-map.ts";

const sent = v.object({ id: v.string() });

describe("defineEvents", () => {
  it("keeps only the types of plain events", () => {
    expect(
      defineEvents({ "note.created": event<{ id: string }>() }),
    ).toStrictEqual({ types: ["note.created"] });
  });

  it("keeps the version past 1, the schema and the public mark", () => {
    expect(
      defineEvents({
        "note.created": event<{ id: string }>({ version: 1 }),
        "note.moved": event<{ id: string }>({ version: 2, public: true }),
        "note.sent": event(sent, { version: 3 }),
      }),
    ).toStrictEqual({
      types: ["note.created", "note.moved", "note.sent"],
      public: ["note.moved"],
      versions: { "note.moved": 2, "note.sent": 3 },
      schemas: { "note.sent": sent },
    });
  });

  it("types an event by the output of its schema", () => {
    const events = defineEvents({ "note.sent": event(sent) });
    const map: NonNullable<(typeof events)["~map"]>["note.sent"] = { id: "1" };

    expect(map.id).toBe("1");
  });
});

describe("mergeEvents", () => {
  it("keeps versions and schemas of every map", () => {
    expect(
      mergeEvents(
        defineEvents({ "note.moved": event<{ id: string }>({ version: 2 }) }),
        defineEvents({ "note.sent": event(sent) }),
      ),
    ).toStrictEqual({
      types: ["note.moved", "note.sent"],
      versions: { "note.moved": 2 },
      schemas: { "note.sent": sent },
    });
  });
});
