import { describe, expect, it } from "vitest";

import {
  aggregateRatingJsonLd,
  jsonLdScript,
  offerJsonLd,
  orderJsonLd,
  productJsonLd,
} from "../../src/commerce/json-ld.ts";
import { money } from "../../src/commerce/money.ts";

describe("commerce JSON-LD", () => {
  it("writes a product with an offer and a rating", () => {
    const product = productJsonLd({
      name: "Chair",
      sku: "CH-1",
      gtin: "4006381333931",
      brand: "Acme",
      url: "https://shop.example/chair",
      imageUrls: ["https://shop.example/chair.png"],
      offers: offerJsonLd({
        price: money(4999n, "EUR"),
        availability: "InStock",
        condition: "NewCondition",
        priceValidUntil: Temporal.PlainDate.from("2026-12-31"),
      }),
      aggregateRating: aggregateRatingJsonLd({
        ratingValue: 4.5,
        reviewCount: 12,
      }),
    });

    expect(product).toEqual({
      "@context": "https://schema.org",
      "@type": "Product",
      "@id": "https://shop.example/chair#product",
      name: "Chair",
      sku: "CH-1",
      gtin14: "04006381333931",
      brand: { "@type": "Brand", name: "Acme" },
      url: "https://shop.example/chair",
      image: ["https://shop.example/chair.png"],
      offers: {
        "@type": "Offer",
        price: "49.99",
        priceCurrency: "EUR",
        availability: "https://schema.org/InStock",
        itemCondition: "https://schema.org/NewCondition",
        priceValidUntil: "2026-12-31",
      },
      aggregateRating: {
        "@type": "AggregateRating",
        ratingValue: 4.5,
        reviewCount: 12,
        bestRating: 5,
        worstRating: 1,
      },
    });
    expect(jsonLdScript(productJsonLd({ name: "</script>" }))).not.toContain(
      "</script>",
    );
  });

  it("refuses an invalid GTIN, a relative URL and a rating off its scale", () => {
    expect(() => productJsonLd({ name: "X", gtin: "123" })).toThrow(/GTIN/);
    expect(() => productJsonLd({ name: "X", url: "/chair" })).toThrow(
      /absolute URL/,
    );
    expect(() =>
      aggregateRatingJsonLd({ ratingValue: 6, reviewCount: 1 }),
    ).toThrow(/outside 1 to 5/);
    expect(() => aggregateRatingJsonLd({ ratingValue: 4 })).toThrow(
      /reviewCount or ratingCount/,
    );
  });

  it("writes an order with its accepted offers", () => {
    const order = orderJsonLd({
      orderNumber: "O-1",
      orderDate: Temporal.Instant.from("2026-12-10T10:00:00Z"),
      status: "OrderProcessing",
      seller: "Acme",
      customer: { name: "Ann" },
      items: [{ name: "Chair", quantity: 2, price: money(4999n, "EUR") }],
      total: money(9998n, "EUR"),
      url: "https://shop.example/orders/1",
    });

    expect(order).toMatchObject({
      "@id": "https://shop.example/orders/1#order",
      "@type": "Order",
      orderNumber: "O-1",
      orderDate: "2026-12-10T10:00:00Z",
      orderStatus: "https://schema.org/OrderProcessing",
      price: "99.98",
      priceCurrency: "EUR",
      acceptedOffer: [
        {
          "@type": "Offer",
          itemOffered: { "@type": "Product", name: "Chair" },
          price: "49.99",
          eligibleQuantity: { "@type": "QuantitativeValue", value: 2 },
        },
      ],
    });
  });
});
