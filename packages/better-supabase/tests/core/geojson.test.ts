import { describe, expect, it } from "vitest";

import {
  checkGeoArea,
  checkGeoPoint,
  orientGeoArea,
  toGeoJson,
} from "../../src/core/geojson.ts";

// A unit square, once clockwise and once counterclockwise.
const CLOCKWISE = [
  [0, 0],
  [0, 1],
  [1, 1],
  [1, 0],
  [0, 0],
];

const COUNTERCLOCKWISE = CLOCKWISE.toReversed();

const HOLE_CCW = [
  [0.2, 0.2],
  [0.8, 0.2],
  [0.8, 0.8],
  [0.2, 0.8],
  [0.2, 0.2],
];

describe("checkGeoPoint", () => {
  it("accepts a WGS 84 point and refuses one out of range", () => {
    expect(checkGeoPoint({ latitude: 52.37, longitude: 4.9 })).toEqual([]);
    expect(checkGeoPoint({ latitude: 91, longitude: 181 })).toEqual([
      "latitude must be from -90 to 90",
      "longitude must be from -180 to 180",
    ]);
  });
});

describe("checkGeoArea", () => {
  it("accepts a Polygon and a MultiPolygon of closed rings", () => {
    expect(checkGeoArea({ type: "Polygon", coordinates: [CLOCKWISE] })).toEqual(
      [],
    );
    expect(
      checkGeoArea({ type: "MultiPolygon", coordinates: [[CLOCKWISE]] }),
    ).toEqual([]);
  });

  it("names what is wrong with an area", () => {
    expect(checkGeoArea({ type: "Point", coordinates: [0, 0] })).toEqual([
      "an area must be a GeoJSON Polygon or MultiPolygon",
    ]);
    expect(
      checkGeoArea({ type: "Polygon", coordinates: [CLOCKWISE.slice(0, 4)] }),
    ).toEqual(["the polygon exterior ring must end where it starts"]);
    expect(
      checkGeoArea({
        type: "Polygon",
        coordinates: [
          [
            [0, 0],
            [1, 0],
            [0, 0],
          ],
        ],
      }),
    ).toEqual(["the polygon exterior ring needs at least 4 positions"]);
    expect(
      checkGeoArea({
        type: "Polygon",
        coordinates: [CLOCKWISE.map(([x = 0, y = 0]) => [x + 200, y])],
      }),
    ).toEqual(["the polygon exterior ring has a position outside WGS 84"]);
    expect(checkGeoArea("nope")).toEqual(["an area must be a GeoJSON object"]);
  });
});

describe("orientGeoArea", () => {
  it("turns exterior rings counterclockwise and holes clockwise", () => {
    const oriented = orientGeoArea({
      type: "Polygon",
      coordinates: [CLOCKWISE, HOLE_CCW],
    });

    expect(oriented["coordinates"]).toEqual([
      COUNTERCLOCKWISE,
      HOLE_CCW.toReversed(),
    ]);
  });

  it("keeps a ring that already runs the right way", () => {
    expect(
      orientGeoArea({
        type: "MultiPolygon",
        coordinates: [[COUNTERCLOCKWISE]],
      })["coordinates"],
    ).toEqual([[COUNTERCLOCKWISE]]);
  });

  it("throws on an invalid area", () => {
    expect(() => orientGeoArea({ type: "Polygon", coordinates: [] })).toThrow(
      TypeError,
    );
  });
});

describe("toGeoJson", () => {
  it("writes points as [longitude, latitude] and areas oriented", () => {
    expect(
      toGeoJson([
        {
          id: "l1",
          name: "Depot",
          kind: "site",
          point: { latitude: 52.37, longitude: 4.9 },
        },
        {
          id: "l2",
          area: { type: "Polygon", coordinates: [CLOCKWISE] },
          point: { latitude: 0.5, longitude: 0.5 },
          properties: { assets: 3 },
        },
        { id: "w1" },
      ]),
    ).toEqual({
      type: "FeatureCollection",
      features: [
        {
          type: "Feature",
          id: "l1",
          geometry: { type: "Point", coordinates: [4.9, 52.37] },
          properties: { name: "Depot", kind: "site" },
        },
        {
          type: "Feature",
          id: "l2",
          geometry: { type: "Polygon", coordinates: [COUNTERCLOCKWISE] },
          properties: { assets: 3 },
        },
        { type: "Feature", id: "w1", geometry: null, properties: {} },
      ],
    });
  });
});
