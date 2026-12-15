import type { JsonLd } from "../blocks/content/json-ld.ts";
import type { Money } from "./money.ts";

import { nodeId } from "../blocks/content/json-ld.ts";
import { parseGtin } from "./gs1.ts";
import { toDecimal } from "./money.ts";

export {
  type JsonLd,
  jsonLdGraph,
  jsonLdScript,
} from "../blocks/content/json-ld.ts";

const SCHEMA = "https://schema.org";

/** An absolute URL as its normalized text; a relative one is refused. */
function absoluteUrl(url: string, caller: string): string {
  if (!URL.canParse(url)) {
    throw new TypeError(`${caller}: "${url}" is not an absolute URL`);
  }

  return new URL(url).href;
}

/** The keys of `entries` whose value is set. */
const defined = (entries: Readonly<Record<string, unknown>>): JsonLd =>
  Object.fromEntries(
    Object.entries(entries).filter(([, value]) => value !== undefined),
  );

/** Schema.org `ItemAvailability` values. */
export type OfferAvailability =
  | "InStock"
  | "OutOfStock"
  | "PreOrder"
  | "BackOrder"
  | "Discontinued"
  | "LimitedAvailability"
  | "OnlineOnly"
  | "InStoreOnly"
  | "SoldOut";

/** Schema.org `OfferItemCondition` values. */
export type OfferCondition =
  | "NewCondition"
  | "UsedCondition"
  | "RefurbishedCondition"
  | "DamagedCondition";

export interface OfferJsonLdInput {
  /** The node's `@id`, for an offer other nodes refer to. Default none. */
  readonly id?: string;
  /** The price, written as a decimal with its ISO 4217 currency. */
  readonly price: Money;
  readonly availability?: OfferAvailability;
  readonly condition?: OfferCondition;
  readonly url?: string;
  /** The last day the price holds. */
  readonly priceValidUntil?: Temporal.PlainDate;
  readonly sku?: string;
  /** The seller's name. */
  readonly seller?: string;
}

/** Schema.org `Offer` structured data. */
export function offerJsonLd(input: OfferJsonLdInput): JsonLd {
  return defined({
    "@type": "Offer",
    ...nodeId(input.id, undefined, "offer"),
    price: toDecimal(input.price),
    priceCurrency: input.price.currency,
    availability:
      input.availability === undefined
        ? undefined
        : `${SCHEMA}/${input.availability}`,
    itemCondition:
      input.condition === undefined
        ? undefined
        : `${SCHEMA}/${input.condition}`,
    url:
      input.url === undefined
        ? undefined
        : absoluteUrl(input.url, "offerJsonLd"),
    priceValidUntil: input.priceValidUntil?.toString(),
    sku: input.sku,
    seller:
      input.seller === undefined
        ? undefined
        : { "@type": "Organization", name: input.seller },
  });
}

export interface AggregateRatingJsonLdInput {
  /** The average rating, between `worstRating` and `bestRating`. */
  readonly ratingValue: number;
  /** How many reviews, with text, the average counts. */
  readonly reviewCount?: number;
  /** How many ratings the average counts. */
  readonly ratingCount?: number;
  /** Default 5. */
  readonly bestRating?: number;
  /** Default 1. */
  readonly worstRating?: number;
}

/**
 * Schema.org `AggregateRating` structured data. Throws a `TypeError` when the
 * rating is outside its scale or no review or rating is counted.
 */
export function aggregateRatingJsonLd(
  input: AggregateRatingJsonLdInput,
): JsonLd {
  const best = input.bestRating ?? 5;
  const worst = input.worstRating ?? 1;

  if (
    !Number.isFinite(input.ratingValue) ||
    input.ratingValue < worst ||
    input.ratingValue > best
  ) {
    throw new TypeError(
      `aggregateRatingJsonLd: the rating ${input.ratingValue} is outside ${worst} to ${best}`,
    );
  }

  if ((input.reviewCount ?? 0) <= 0 && (input.ratingCount ?? 0) <= 0) {
    throw new TypeError(
      "aggregateRatingJsonLd: an aggregate rating needs a reviewCount or ratingCount above 0",
    );
  }

  return defined({
    "@type": "AggregateRating",
    ratingValue: input.ratingValue,
    reviewCount: input.reviewCount,
    ratingCount: input.ratingCount,
    bestRating: best,
    worstRating: worst,
  });
}

export interface ProductJsonLdInput {
  /** The node's `@id`. Default `url` with `#product`. */
  readonly id?: string;
  readonly name: string;
  readonly description?: string;
  readonly sku?: string;
  /** Any GTIN length; checked and written as GTIN-14. */
  readonly gtin?: string;
  readonly brand?: string;
  readonly category?: string;
  readonly url?: string;
  readonly imageUrls?: readonly string[];
  /** From `offerJsonLd`. */
  readonly offers?: JsonLd | readonly JsonLd[];
  /** From `aggregateRatingJsonLd`. */
  readonly aggregateRating?: JsonLd;
}

/**
 * Schema.org `Product` structured data for a catalog product. Pass it to
 * `jsonLdScript` for a `<script type="application/ld+json">` element. Throws a
 * `TypeError` for an invalid GTIN or a relative URL.
 */
export function productJsonLd(input: ProductJsonLdInput): JsonLd {
  const gtin = input.gtin === undefined ? undefined : parseGtin(input.gtin);

  if (input.gtin !== undefined && gtin === undefined) {
    throw new TypeError(`productJsonLd: "${input.gtin}" is not a valid GTIN`);
  }

  return defined({
    "@context": SCHEMA,
    "@type": "Product",
    ...nodeId(input.id, input.url, "product"),
    name: input.name,
    description: input.description,
    sku: input.sku,
    gtin14: gtin,
    brand:
      input.brand === undefined
        ? undefined
        : { "@type": "Brand", name: input.brand },
    category: input.category,
    url:
      input.url === undefined
        ? undefined
        : absoluteUrl(input.url, "productJsonLd"),
    image: input.imageUrls?.map((url) => absoluteUrl(url, "productJsonLd")),
    offers: input.offers,
    aggregateRating: input.aggregateRating,
  });
}

/** Schema.org `OrderStatus` values. */
export type OrderJsonLdStatus =
  | "OrderCancelled"
  | "OrderDelivered"
  | "OrderInTransit"
  | "OrderPaymentDue"
  | "OrderPickupAvailable"
  | "OrderProblem"
  | "OrderProcessing"
  | "OrderReturned";

export interface OrderJsonLdInput {
  /** The node's `@id`. Default `url` with `#order`. */
  readonly id?: string;
  readonly orderNumber: string;
  readonly orderDate: Temporal.Instant | Temporal.PlainDate;
  readonly status?: OrderJsonLdStatus;
  /** The seller's name. */
  readonly seller: string;
  readonly customer?: { readonly name: string; readonly email?: string };
  readonly items: readonly {
    readonly name: string;
    readonly sku?: string;
    readonly quantity: number;
    /** The price of one unit. */
    readonly price: Money;
  }[];
  readonly total?: Money;
  readonly url?: string;
}

/**
 * Schema.org `Order` structured data, such as for an order confirmation email:
 * each line is an accepted `Offer` of its product.
 */
export function orderJsonLd(input: OrderJsonLdInput): JsonLd {
  return defined({
    "@context": SCHEMA,
    "@type": "Order",
    ...nodeId(input.id, input.url, "order"),
    orderNumber: input.orderNumber,
    orderDate: input.orderDate.toString(),
    orderStatus:
      input.status === undefined ? undefined : `${SCHEMA}/${input.status}`,
    seller: { "@type": "Organization", name: input.seller },
    customer:
      input.customer === undefined
        ? undefined
        : defined({
            "@type": "Person",
            name: input.customer.name,
            email: input.customer.email,
          }),
    acceptedOffer: input.items.map((item) => ({
      "@type": "Offer",
      itemOffered: defined({
        "@type": "Product",
        name: item.name,
        sku: item.sku,
      }),
      price: toDecimal(item.price),
      priceCurrency: item.price.currency,
      eligibleQuantity: { "@type": "QuantitativeValue", value: item.quantity },
    })),
    ...(input.total === undefined
      ? {}
      : { price: toDecimal(input.total), priceCurrency: input.total.currency }),
    url:
      input.url === undefined
        ? undefined
        : absoluteUrl(input.url, "orderJsonLd"),
  });
}
