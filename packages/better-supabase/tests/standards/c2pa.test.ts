import { describe, expect, it } from "vitest";

import {
  C2PA_AI_SOURCE_TYPES,
  c2paIsAiGenerated,
} from "../../src/blocks/dam/c2pa.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`C2PA ${SPEC_PINS.c2pa}`, () => {
  it("treats the IPTC digital source types of generated media as AI", () => {
    expect(SPEC_PINS.c2pa).toBe("2.5");
    expect(
      C2PA_AI_SOURCE_TYPES.every((iri) =>
        /^http:\/\/(?:cv\.iptc\.org\/newscodes|c2pa\.org)\/digitalsourcetype\//.test(
          iri,
        ),
      ),
    ).toBe(true);

    for (const digitalSourceType of C2PA_AI_SOURCE_TYPES) {
      expect(
        c2paIsAiGenerated({
          valid: true,
          validationErrors: [],
          ingredients: [],
          actions: [{ action: "c2pa.created", digitalSourceType }],
        }),
      ).toBe(true);
    }

    expect(
      c2paIsAiGenerated({
        valid: true,
        validationErrors: [],
        ingredients: [],
        actions: [
          {
            action: "c2pa.created",
            digitalSourceType:
              "http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture",
          },
        ],
      }),
    ).toBe(false);
  });

  it("reads an AI disclosure as generated content (2.4, c2pa.ai-disclosure)", () => {
    expect(
      c2paIsAiGenerated({
        valid: true,
        validationErrors: [],
        ingredients: [],
        actions: [{ action: "c2pa.created" }],
        aiDisclosures: [
          {
            modelType: "c2pa.types.model",
            humanOversightLevel: "prompt_guided",
          },
        ],
      }),
    ).toBe(true);
  });
});
