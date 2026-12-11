import { describe, expect, it } from "vitest";

import {
  IPTC_SOURCE_TYPE,
  TRAINED_ALGORITHMIC_MEDIA,
} from "../../src/blocks/ai-files/provenance.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`IPTC digital source type (${SPEC_PINS.iptcDigitalSourceType})`, () => {
  it("marks generated media with the NewsCodes URI", () => {
    expect(TRAINED_ALGORITHMIC_MEDIA).toBe(
      "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia",
    );
    expect(IPTC_SOURCE_TYPE.test(TRAINED_ALGORITHMIC_MEDIA)).toBe(true);
    expect(IPTC_SOURCE_TYPE.test("trainedAlgorithmicMedia")).toBe(false);
  });
});
