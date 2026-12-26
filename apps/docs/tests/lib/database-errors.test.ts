import { dbError } from "better-supabase";
import { toErrorEnvelope } from "better-supabase/error-envelope";
import { describe, expect, it } from "vitest";

import { CODE_ERRORS, KIND_ERRORS } from "../../lib/database-errors";

describe("database errors", () => {
  it("gives every entry one anchor", () => {
    const ids = [...KIND_ERRORS, ...CODE_ERRORS].map(({ id }) => id);

    expect(new Set(ids).size).toBe(ids.length);
  });

  it("anchors the page an envelope links to", () => {
    const { docsUrl } = toErrorEnvelope(dbError("foreign_key", "Missing"));

    expect(
      KIND_ERRORS.map(
        ({ id }) => `https://bettersupabase.com/docs/database-errors#${id}`,
      ),
    ).toContain(docsUrl);
  });

  it("lists only codes that say more than their kind", () => {
    const generic = new Map(
      KIND_ERRORS.map(({ id, envelope }) => [id, envelope.why]),
    );

    const same = CODE_ERRORS.filter(
      ({ envelope }) =>
        envelope.why === generic.get(String(envelope.meta["kind"])),
    );

    expect(same).toEqual([]);
  });
});
