import { describe, expect, it } from "vitest";

import { breakingChanges } from "../../src/event-catalog/compatible.ts";

const data = (
  properties: Record<string, object>,
  required: readonly string[] = [],
) => ({ type: "object", properties, required });

const id = { type: "string" };

describe("breakingChanges", () => {
  it("accepts a new key, a new required key and a new enum value", () => {
    expect(
      breakingChanges(
        data({ id, kind: { enum: ["a"] } }, ["id"]),
        data({ id, kind: { enum: ["a", "b"] }, total: id }, ["id", "total"]),
      ),
    ).toStrictEqual([]);
  });

  it("refuses a key that is gone, optional now or of another type", () => {
    expect(
      breakingChanges(
        data({ id, total: id, note: id }, ["id", "note"]),
        data({ total: { type: "number" }, note: id }, []),
      ),
    ).toStrictEqual([
      "data.id is no longer required",
      "data.note is no longer required",
      "data.id is gone",
      "data.total can now be number",
    ]);
  });

  it("refuses null where there was none, also inside a list", () => {
    expect(
      breakingChanges(
        data({ lines: { type: "array", items: data({ id }) } }),
        data({
          lines: {
            type: "array",
            items: data({ id: { type: ["string", "null"] } }),
          },
        }),
      ),
    ).toStrictEqual(["data.lines[].id can now be string or null"]);
  });

  it("accepts a value that can no longer be null", () => {
    expect(
      breakingChanges(data({ id: { type: ["string", "null"] } }), data({ id })),
    ).toStrictEqual([]);
  });
});
