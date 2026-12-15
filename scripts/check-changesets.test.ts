import { describe, expect, it } from "vitest";

import { unversionedReleases } from "./check-changesets.ts";

describe("unversionedReleases", () => {
  const versioned = new Set(["published"]);

  it("accepts changesets that name published packages only", () => {
    expect(
      unversionedReleases(
        [{ id: "a", releases: [{ name: "published" }] }],
        versioned,
      ),
    ).toEqual([]);
  });

  it("reports a changeset that mixes a private package with a published one", () => {
    expect(
      unversionedReleases(
        [
          {
            id: "mixed",
            releases: [{ name: "published" }, { name: "private" }],
          },
        ],
        versioned,
      ),
    ).toEqual([
      expect.stringContaining(".changeset/mixed.md names private, which"),
    ]);
  });

  it("reports a changeset that names only a private package", () => {
    expect(
      unversionedReleases(
        [{ id: "only", releases: [{ name: "private" }] }],
        versioned,
      ),
    ).toHaveLength(1);
  });
});
