import { describe, expect, it } from "vitest";

import { attributionFrom } from "../../../src/blocks/forms/attribution.ts";

describe("attributionFrom", () => {
  it("reads the UTM parameters, click ids, referrer and landing page", () => {
    expect(
      attributionFrom(
        "https://example.com/contact?utm_source=newsletter&utm_medium=email&utm_campaign=spring&gclid=abc&other=1",
        "https://search.example/",
      ),
    ).toEqual({
      utmSource: "newsletter",
      utmMedium: "email",
      utmCampaign: "spring",
      gclid: "abc",
      referrer: "https://search.example/",
      landingPage: "https://example.com/contact",
    });
  });

  it("leaves out empty values and clips long ones", () => {
    const long = "x".repeat(600);

    const attribution = attributionFrom(
      new URL(`https://example.com/?utm_source=%20&utm_term=${long}`),
      "",
    );

    expect(attribution).toEqual({
      utmTerm: "x".repeat(500),
      landingPage: "https://example.com/",
    });
  });
});
