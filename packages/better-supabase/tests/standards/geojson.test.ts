import { describe, expect, it } from "vitest";

import { checkGeoArea, orientGeoArea } from "../../src/core/geojson.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

const square = (ring: readonly (readonly [number, number])[]) => ({
  type: "Polygon",
  coordinates: [ring],
});

describe(`RFC 7946 GeoJSON (${SPEC_PINS.rfc7946})`, () => {
  it("needs closed linear rings of at least four positions (3.1.6)", () => {
    expect(
      checkGeoArea(
        square([
          [0, 0],
          [1, 0],
          [1, 1],
          [0, 0],
        ]),
      ),
    ).toEqual([]);
    expect(
      checkGeoArea(
        square([
          [0, 0],
          [1, 0],
          [1, 1],
        ]),
      ).length,
    ).toBeGreaterThan(0);
  });

  it("winds exterior rings counter-clockwise (3.1.6)", () => {
    const clockwise = square([
      [0, 0],
      [0, 1],
      [1, 1],
      [1, 0],
      [0, 0],
    ]);

    const [ring = []] = (orientGeoArea(clockwise)["coordinates"] ??
      []) as readonly (readonly (readonly number[])[])[];

    const area = ring
      .slice(1)
      .reduce(
        (sum, [x = 0, y = 0], index) =>
          sum + ((ring[index]?.[0] ?? 0) * y - x * (ring[index]?.[1] ?? 0)),
        0,
      );

    expect(area).toBeGreaterThan(0);
  });
});
