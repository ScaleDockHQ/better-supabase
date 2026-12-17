import { describe, expect, it } from "vitest";

import type { UblCataloguePrice } from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import { toUblCatalogue } from "../../src/e-invoicing/index.ts";
import { at, buyer, day, itemOf, seller, tagsOf } from "./trade-fixtures.ts";

interface Price extends UblCataloguePrice {
  readonly variantId: string;
}

const base = {
  id: "CAT-1",
  provider: seller,
  receiver: buyer,
  issuedAt: at,
  valid: { start: day("2027-01-01"), end: day("2027-12-31") },
  item: (price: Price) => itemOf(price),
};

const price = (over: Partial<Price> = {}): Price => ({
  variantId: "v1",
  amount: money(1250n, "EUR"),
  ...over,
});

describe("toUblCatalogue", () => {
  it("writes a line per price, each in its own currency", () => {
    const document = toUblCatalogue(
      {
        name: "Spring",
        prices: [
          price({
            minimumQuantity: 5,
            maximumQuantity: 100,
            valid: { start: day("2027-01-05") },
          }),
          price({ variantId: "v2", amount: money(399n, "USD") }),
        ],
      },
      { ...base, action: "Update", version: "2" },
    );

    const tags = tagsOf(document.xml);

    expect(document).toMatchObject({ type: "Catalogue", id: "CAT-1" });
    expect(tags("cbc:ActionCode")).toEqual(["Update"]);
    expect(tags("cbc:Name")[0]).toBe("Spring");
    expect(tags("cbc:PriceAmount")).toEqual(["12.50", "3.99"]);
    expect(document.xml).toContain('currencyID="USD">3.99<');
    expect(tags("cbc:MinimumOrderQuantity")).toEqual(["5"]);
    expect(tags("cbc:MaximumOrderQuantity")).toEqual(["100"]);
    expect(tags("cbc:OrderableUnit")).toEqual(["C62", "KGM"]);
    expect(tags("cbc:Percent")).toEqual(["21", "9"]);
  });

  it("writes no action unless asked, which Peppol reads as Replace", () => {
    expect(toUblCatalogue({ prices: [price()] }, base).xml).not.toContain(
      "ActionCode",
    );
  });

  it.each<[string, () => unknown, RegExp]>([
    ["no prices", () => toUblCatalogue({ prices: [] }, base), /one line/],
    [
      "a catalogue without a period",
      () => toUblCatalogue({ prices: [price()] }, { ...base, valid: {} }),
      /first or a last day/,
    ],
    [
      "a price that ends after the catalogue",
      () =>
        toUblCatalogue(
          { prices: [price({ valid: { end: day("2028-01-01") } })] },
          base,
        ),
      /PEPPOL-T19-R011/,
    ],
    [
      "a maximum below the minimum",
      () =>
        toUblCatalogue(
          { prices: [price({ minimumQuantity: 5, maximumQuantity: 1 })] },
          base,
        ),
      /PEPPOL-T19-R010/,
    ],
    [
      "a negative price",
      () =>
        toUblCatalogue(
          { prices: [price({ amount: money(-1n, "EUR") })] },
          base,
        ),
      /negative price/,
    ],
    [
      "an item nobody can look up",
      () =>
        toUblCatalogue(
          { prices: [price()] },
          { ...base, item: () => ({ name: "X" }) },
        ),
      /needs a sellersId or a standardId/,
    ],
  ])("refuses %s", (_name, write, message) => {
    expect(write).toThrow(message);
  });
});
