/**
 * GeoJSON (RFC 7946) for places: a point in WGS 84 degrees, an area as a
 * Polygon or MultiPolygon, and the Feature collections `toGeoJson` writes.
 * Positions are `[longitude, latitude]`, an exterior ring runs counterclockwise
 * and a hole clockwise (RFC 7946 section 3.1.6).
 */

/** A point in WGS 84 degrees, as assets and dispatch store it. */
export interface GeoJsonPoint {
  readonly latitude: number;
  readonly longitude: number;
}

/** A GeoJSON Polygon or MultiPolygon. */
export type GeoJsonArea = Readonly<Record<string, unknown>>;

/** A place `toGeoJson` writes as one Feature. */
export interface GeoJsonPlace {
  /** The Feature `id`. */
  readonly id?: string;
  readonly point?: GeoJsonPoint;
  /** The outline; it wins over `point` as the Feature's geometry. */
  readonly area?: GeoJsonArea;
  readonly name?: string;
  readonly kind?: string;
  /** More Feature properties. `name` and `kind` are added when set. */
  readonly properties?: Readonly<Record<string, unknown>>;
}

/** A GeoJSON Feature. */
export interface GeoJsonFeature {
  readonly type: "Feature";
  readonly id?: string;
  readonly geometry: Readonly<Record<string, unknown>> | null;
  readonly properties: Readonly<Record<string, unknown>>;
}

/** A GeoJSON FeatureCollection. */
export interface GeoJsonFeatureCollection {
  readonly type: "FeatureCollection";
  readonly features: readonly GeoJsonFeature[];
}

type Position = readonly [number, number];

type Ring = readonly Position[];

const isPosition = (value: unknown): value is Position =>
  Array.isArray(value) &&
  value.length >= 2 &&
  value.length <= 3 &&
  value.every((item) => typeof item === "number" && Number.isFinite(item));

/** The problems of a point, empty when it is a WGS 84 position. */
export function checkGeoPoint(point: GeoJsonPoint): readonly string[] {
  const problems: string[] = [];

  if (
    !Number.isFinite(point.latitude) ||
    point.latitude < -90 ||
    point.latitude > 90
  ) {
    problems.push("latitude must be from -90 to 90");
  }

  if (
    !Number.isFinite(point.longitude) ||
    point.longitude < -180 ||
    point.longitude > 180
  ) {
    problems.push("longitude must be from -180 to 180");
  }

  return problems;
}

function ringProblems(ring: unknown, where: string): string[] {
  if (!Array.isArray(ring) || !ring.every(isPosition)) {
    return [`${where} must be a list of [longitude, latitude] positions`];
  }

  const problems: string[] = [];

  if (ring.length < 4) {
    problems.push(`${where} needs at least 4 positions`);
  }

  const first = ring[0];
  const last = ring.at(-1);

  if (
    first === undefined ||
    last === undefined ||
    first[0] !== last[0] ||
    first[1] !== last[1]
  ) {
    problems.push(`${where} must end where it starts`);
  }

  if (
    ring.some(
      ([longitude, latitude]) =>
        longitude < -180 || longitude > 180 || latitude < -90 || latitude > 90,
    )
  ) {
    problems.push(`${where} has a position outside WGS 84`);
  }

  return problems;
}

function polygonProblems(rings: unknown, where: string): string[] {
  if (!Array.isArray(rings) || rings.length === 0) {
    return [`${where} needs an exterior ring`];
  }

  return rings.flatMap((ring, index) =>
    ringProblems(
      ring,
      index === 0 ? `${where} exterior ring` : `${where} hole ${index}`,
    ),
  );
}

/**
 * The problems of an area, empty when it is a GeoJSON Polygon or MultiPolygon
 * of closed rings in WGS 84. Self-intersection is left to PostGIS, which the
 * assets block checks with `ST_IsValid`.
 */
export function checkGeoArea(area: unknown): readonly string[] {
  if (typeof area !== "object" || area === null || Array.isArray(area)) {
    return ["an area must be a GeoJSON object"];
  }

  // SAFETY: area is a non-null object that is not an array, checked above.
  const { type, coordinates } = area as Readonly<Record<string, unknown>>;

  if (type === "Polygon") {
    return polygonProblems(coordinates, "the polygon");
  }

  if (type === "MultiPolygon") {
    if (!Array.isArray(coordinates) || coordinates.length === 0) {
      return ["a MultiPolygon needs at least one polygon"];
    }

    return coordinates.flatMap((polygon, index) =>
      polygonProblems(polygon, `polygon ${index + 1}`),
    );
  }

  return ["an area must be a GeoJSON Polygon or MultiPolygon"];
}

/** Twice the signed area of a ring: positive when it runs counterclockwise. */
function signedArea(ring: Ring): number {
  let sum = 0;

  for (let index = 0; index < ring.length - 1; index += 1) {
    const [x1, y1] = ring[index] ?? [0, 0];
    const [x2, y2] = ring[index + 1] ?? [0, 0];
    sum += x1 * y2 - x2 * y1;
  }

  return sum;
}

function orient(ring: Ring, counterclockwise: boolean): Ring {
  return signedArea(ring) > 0 === counterclockwise ? ring : ring.toReversed();
}

function orientPolygon(rings: readonly Ring[]): readonly Ring[] {
  return rings.map((ring, index) => orient(ring, index === 0));
}

/**
 * The area with its exterior rings counterclockwise and its holes clockwise, as
 * RFC 7946 wants. Throws a `TypeError` naming the first problem `checkGeoArea`
 * finds.
 */
export function orientGeoArea(area: GeoJsonArea): GeoJsonArea {
  const problem = checkGeoArea(area)[0];

  if (problem !== undefined) {
    throw new TypeError(problem);
  }

  // SAFETY: checkGeoArea proved the coordinates are rings of positions.
  const coordinates = area["coordinates"];

  return area["type"] === "Polygon"
    ? {
        ...area,
        // SAFETY: a checked Polygon holds rings of positions.
        coordinates: orientPolygon(coordinates as readonly Ring[]),
      }
    : {
        ...area,
        // SAFETY: a checked MultiPolygon holds polygons of rings.
        coordinates: (coordinates as readonly (readonly Ring[])[]).map(
          orientPolygon,
        ),
      };
}

function featureOf(place: GeoJsonPlace): GeoJsonFeature {
  const geometry =
    place.area === undefined
      ? place.point === undefined
        ? null
        : {
            type: "Point",
            coordinates: [place.point.longitude, place.point.latitude],
          }
      : orientGeoArea(place.area);

  return {
    type: "Feature",
    ...(place.id === undefined ? {} : { id: place.id }),
    geometry,
    properties: {
      ...(place.name === undefined ? {} : { name: place.name }),
      ...(place.kind === undefined ? {} : { kind: place.kind }),
      ...place.properties,
    },
  };
}

/**
 * Places as a GeoJSON FeatureCollection (RFC 7946), for a map or a GIS export:
 * asset locations and assets with their `point` or `area`, or dispatch stops
 * with their `RoutePoint`. A place without either gets a null geometry.
 */
export function toGeoJson(
  places: readonly GeoJsonPlace[],
): GeoJsonFeatureCollection {
  return { type: "FeatureCollection", features: places.map(featureOf) };
}
