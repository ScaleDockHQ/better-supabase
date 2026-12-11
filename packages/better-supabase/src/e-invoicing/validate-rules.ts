import type { Checker, Tree } from "./ubl-tree.ts";
import type { EInvoiceRule } from "./validate.ts";

import { isRecord } from "../core/block-helpers.ts";
import { temporal } from "../core/temporal-required.ts";
import {
  abs,
  attribute,
  child,
  children,
  decimalOf,
  roundCents,
  SCALE,
  show,
  sum,
  text,
  textOf,
} from "./ubl-tree.ts";

/** A VAT category the validator checks, with its EN 16931 rule prefix. */
interface CategoryRules {
  readonly code: "S" | "Z" | "E" | "AE" | "K" | "G";
  readonly prefix: string;
  readonly name: string;
  /** The rate is above 0 (`S`) instead of 0. */
  readonly rated: boolean;
  /** The breakdown needs an exemption reason, instead of having none. */
  readonly reason: boolean;
  /** The seller VAT id the -02 rule takes: any tax id, or the VAT id only. */
  readonly seller: "tax" | "vat";
  /** What the -02 rule needs of the buyer. */
  readonly buyer?: "vat" | "vat-or-legal";
}

const CATEGORY_RULES: readonly CategoryRules[] = [
  {
    code: "S",
    prefix: "BR-S",
    name: "standard rated",
    rated: true,
    reason: false,
    seller: "tax",
  },
  {
    code: "Z",
    prefix: "BR-Z",
    name: "zero rated",
    rated: false,
    reason: false,
    seller: "tax",
  },
  {
    code: "E",
    prefix: "BR-E",
    name: "exempt",
    rated: false,
    reason: true,
    seller: "tax",
  },
  {
    code: "AE",
    prefix: "BR-AE",
    name: "reverse charge",
    rated: false,
    reason: true,
    seller: "tax",
    buyer: "vat-or-legal",
  },
  {
    code: "K",
    prefix: "BR-IC",
    name: "intra-community supply",
    rated: false,
    reason: true,
    seller: "vat",
    buyer: "vat",
  },
  {
    code: "G",
    prefix: "BR-G",
    name: "export",
    rated: false,
    reason: true,
    seller: "vat",
  },
];

function categoryRuleTexts(rules: CategoryRules): EInvoiceRule[] {
  const { prefix, name } = rules;

  const seller =
    rules.seller === "tax"
      ? "a seller VAT id, tax registration id or tax representative VAT id"
      : "a seller VAT id or tax representative VAT id";

  const buyer =
    rules.buyer === undefined
      ? ""
      : rules.buyer === "vat"
        ? " and a buyer VAT id"
        : " and a buyer VAT id or legal registration id";

  const rule = (id: string, text: string): EInvoiceRule => ({
    id: `${prefix}-${id}`,
    ruleSet: "en16931",
    text,
  });

  return [
    rule(
      "01",
      `an invoice with ${name} lines, allowances or charges has ${rules.code === "S" ? "at least" : "exactly"} one ${name} VAT breakdown`,
    ),
    rule("02", `an invoice with ${name} lines has ${seller}${buyer}`),
    rule("03", `an invoice with ${name} allowances has ${seller}${buyer}`),
    rule("04", `an invoice with ${name} charges has ${seller}${buyer}`),
    rule(
      "05",
      `a ${name} line has a VAT rate ${rules.rated ? "above 0" : "of 0"}`,
    ),
    rule(
      "06",
      `a ${name} allowance has a VAT rate ${rules.rated ? "above 0" : "of 0"}`,
    ),
    rule(
      "07",
      `a ${name} charge has a VAT rate ${rules.rated ? "above 0" : "of 0"}`,
    ),
    rule(
      "08",
      `the ${name} taxable amount is the sum of its line net amounts plus charges minus allowances${rules.rated ? ", per rate" : ""}`,
    ),
    rule(
      "09",
      rules.rated
        ? `the ${name} VAT amount is its taxable amount times its rate (within 1.00)`
        : `the ${name} VAT amount is 0`,
    ),
    rule(
      "10",
      rules.reason
        ? `the ${name} VAT breakdown has an exemption reason code or text`
        : `the ${name} VAT breakdown has no exemption reason`,
    ),
  ];
}

/** The amounts EN 16931 states with at most two decimals (BR-DEC-*). */
const DECIMAL_RULES: readonly { readonly id: string; readonly text: string }[] =
  [
    { id: "BR-DEC-01", text: "a document allowance has at most 2 decimals" },
    { id: "BR-DEC-05", text: "a document charge has at most 2 decimals" },
    {
      id: "BR-DEC-09",
      text: "the sum of line net amounts has at most 2 decimals",
    },
    { id: "BR-DEC-10", text: "the allowance total has at most 2 decimals" },
    { id: "BR-DEC-11", text: "the charge total has at most 2 decimals" },
    { id: "BR-DEC-12", text: "the total without VAT has at most 2 decimals" },
    { id: "BR-DEC-13", text: "the VAT total has at most 2 decimals" },
    { id: "BR-DEC-14", text: "the total with VAT has at most 2 decimals" },
    { id: "BR-DEC-16", text: "the paid amount has at most 2 decimals" },
    { id: "BR-DEC-17", text: "the rounding amount has at most 2 decimals" },
    { id: "BR-DEC-18", text: "the amount due has at most 2 decimals" },
    {
      id: "BR-DEC-19",
      text: "a VAT category taxable amount has at most 2 decimals",
    },
    {
      id: "BR-DEC-20",
      text: "a VAT category tax amount has at most 2 decimals",
    },
    { id: "BR-DEC-23", text: "a line net amount has at most 2 decimals" },
    { id: "BR-DEC-24", text: "a line allowance has at most 2 decimals" },
    { id: "BR-DEC-27", text: "a line charge has at most 2 decimals" },
  ];

/** The rules of the VAT categories `checkCategories` checks. */
export const VAT_CATEGORY_RULES: readonly EInvoiceRule[] = [
  ...CATEGORY_RULES.flatMap(categoryRuleTexts),
  {
    id: "BR-IC-11",
    ruleSet: "en16931",
    text: "an intra-community supply has an actual delivery date or an invoice period",
  },
  {
    id: "BR-IC-12",
    ruleSet: "en16931",
    text: "an intra-community supply has a deliver to country code",
  },
];

/** The decimal rules `checkDecimals` checks. */
export const DECIMAL_RULE_TEXTS: readonly EInvoiceRule[] = DECIMAL_RULES.map(
  (rule) => ({ ...rule, ruleSet: "en16931" }),
);

/** The decimals of a number as written, or `undefined` when it is none. */
function decimalsOf(value: string | undefined): number | undefined {
  const match =
    value === undefined ? null : /^[+-]?\d+(?:\.(\d*))?$/.exec(value.trim());

  return match === null ? undefined : (match[1] ?? "").length;
}

export function checkDecimals(
  root: Tree,
  credit: boolean,
  check: Checker,
): void {
  const tooMany = (rule: string, value: string | undefined, at?: string) => {
    const decimals = decimalsOf(value);

    if (decimals !== undefined && decimals > 2) {
      check.fatal(rule, at === undefined ? value : `${at}: ${value}`);
    }
  };

  for (const part of children(root, "AllowanceCharge")) {
    tooMany(
      text(part, "ChargeIndicator") === "true" ? "BR-DEC-05" : "BR-DEC-01",
      text(part, "Amount"),
    );
  }

  const totals = child(root, "LegalMonetaryTotal");

  for (const [rule, key] of [
    ["BR-DEC-09", "LineExtensionAmount"],
    ["BR-DEC-10", "AllowanceTotalAmount"],
    ["BR-DEC-11", "ChargeTotalAmount"],
    ["BR-DEC-12", "TaxExclusiveAmount"],
    ["BR-DEC-14", "TaxInclusiveAmount"],
    ["BR-DEC-16", "PrepaidAmount"],
    ["BR-DEC-17", "PayableRoundingAmount"],
    ["BR-DEC-18", "PayableAmount"],
  ] as const) {
    tooMany(rule, text(totals, key));
  }

  for (const total of children(root, "TaxTotal")) {
    tooMany("BR-DEC-13", text(total, "TaxAmount"));

    for (const subtotal of children(total, "TaxSubtotal")) {
      tooMany("BR-DEC-19", text(subtotal, "TaxableAmount"));
      tooMany("BR-DEC-20", text(subtotal, "TaxAmount"));
    }
  }

  for (const [index, line] of children(
    root,
    credit ? "CreditNoteLine" : "InvoiceLine",
  ).entries()) {
    const at = `line ${text(line, "ID") ?? index + 1}`;

    tooMany("BR-DEC-23", text(line, "LineExtensionAmount"), at);

    for (const part of children(line, "AllowanceCharge")) {
      tooMany(
        text(part, "ChargeIndicator") === "true" ? "BR-DEC-27" : "BR-DEC-24",
        text(part, "Amount"),
        at,
      );
    }
  }
}

/** A line, allowance or charge with its VAT category and rate. */
interface Taxed {
  readonly source: "line" | "allowance" | "charge";
  readonly at: string;
  readonly category: string | undefined;
  readonly percent: bigint | undefined;
  /** The net amount, an allowance negative. */
  readonly amount: bigint;
}

function taxedOf(root: Tree, credit: boolean): Taxed[] {
  const lines = children(root, credit ? "CreditNoteLine" : "InvoiceLine").map(
    (line, index): Taxed => {
      const category = child(child(line, "Item"), "ClassifiedTaxCategory");

      return {
        source: "line",
        at: `line ${text(line, "ID") ?? index + 1}`,
        category: text(category, "ID"),
        percent: decimalOf(text(category, "Percent")),
        amount: decimalOf(text(line, "LineExtensionAmount")) ?? 0n,
      };
    },
  );

  const parts = children(root, "AllowanceCharge").map((part, index): Taxed => {
    const charge = text(part, "ChargeIndicator") === "true";
    const category = child(part, "TaxCategory");
    const amount = decimalOf(text(part, "Amount")) ?? 0n;

    return {
      source: charge ? "charge" : "allowance",
      at: `${charge ? "charge" : "allowance"} ${index + 1}`,
      category: text(category, "ID"),
      percent: decimalOf(text(category, "Percent")),
      amount: charge ? amount : -amount,
    };
  });

  return [...lines, ...parts];
}

/** Whether a party has a tax scheme id, the VAT one only when `vatOnly`. */
function hasTaxId(party: Tree | undefined, vatOnly: boolean): boolean {
  return children(party, "PartyTaxScheme").some(
    (scheme) =>
      text(scheme, "CompanyID") !== undefined &&
      (!vatOnly || text(child(scheme, "TaxScheme"), "ID") === "VAT"),
  );
}

/** The EN 16931 rules of the VAT categories `S`, `Z`, `E`, `AE`, `K` and `G`. */
export function checkCategories(
  root: Tree,
  credit: boolean,
  check: Checker,
): void {
  const taxed = taxedOf(root, credit);
  const seller = child(child(root, "AccountingSupplierParty"), "Party");
  const buyer = child(child(root, "AccountingCustomerParty"), "Party");
  const representative = child(root, "TaxRepresentativeParty");
  const currency = text(root, "DocumentCurrencyCode");

  const subtotals = children(root, "TaxTotal")
    .filter(
      (total) =>
        currency === undefined ||
        attribute(total, "TaxAmount", "currencyID") === currency,
    )
    .flatMap((total) => children(total, "TaxSubtotal"));

  for (const rules of CATEGORY_RULES) {
    const id = (number: string): string => `${rules.prefix}-${number}`;
    const own = taxed.filter((item) => item.category === rules.code);

    const breakdowns = subtotals.filter(
      (subtotal) => text(child(subtotal, "TaxCategory"), "ID") === rules.code,
    );

    if (
      own.length > 0 &&
      (rules.code === "S" ? breakdowns.length === 0 : breakdowns.length !== 1)
    ) {
      check.fatal(id("01"), `${breakdowns.length} breakdowns`);
    }

    const sellerOk =
      hasTaxId(seller, rules.seller === "vat") ||
      hasTaxId(representative, true);

    const buyerOk =
      rules.buyer === undefined ||
      hasTaxId(buyer, true) ||
      (rules.buyer === "vat-or-legal" &&
        text(child(buyer, "PartyLegalEntity"), "CompanyID") !== undefined);

    for (const [source, number] of [
      ["line", "02"],
      ["allowance", "03"],
      ["charge", "04"],
    ] as const) {
      if (
        own.some((item) => item.source === source) &&
        !(sellerOk && buyerOk)
      ) {
        check.fatal(id(number));
      }
    }

    for (const item of own) {
      const number =
        item.source === "line"
          ? "05"
          : item.source === "allowance"
            ? "06"
            : "07";

      const ok =
        item.percent !== undefined &&
        (rules.rated ? item.percent > 0n : item.percent === 0n);

      if (!ok) {
        check.fatal(
          id(number),
          `${item.at}: ${item.percent === undefined ? "none" : show(item.percent)}`,
        );
      }
    }

    for (const subtotal of breakdowns) {
      const category = child(subtotal, "TaxCategory");
      const percent = decimalOf(text(category, "Percent"));
      const taxable = decimalOf(text(subtotal, "TaxableAmount"));
      const tax = decimalOf(text(subtotal, "TaxAmount"));

      const expected = sum(
        own
          .filter((item) => !rules.rated || item.percent === percent)
          .map((item) => item.amount),
      );

      if (taxable !== undefined && taxable !== expected) {
        check.fatal(id("08"), `${show(taxable)} against ${show(expected)}`);
      }

      if (taxable !== undefined && tax !== undefined) {
        if (rules.rated) {
          if (percent !== undefined) {
            const counted = roundCents((taxable * percent) / (100n * SCALE));

            if (abs(counted - tax) > SCALE) {
              check.fatal(id("09"), `${show(tax)} against ${show(counted)}`);
            }
          }
        } else if (tax !== 0n) {
          check.fatal(id("09"), show(tax));
        }
      }

      const reason =
        text(category, "TaxExemptionReasonCode") !== undefined ||
        text(category, "TaxExemptionReason") !== undefined;

      if (reason !== rules.reason) {
        check.fatal(id("10"));
      }
    }
  }

  if (
    subtotals.some(
      (subtotal) => text(child(subtotal, "TaxCategory"), "ID") === "K",
    )
  ) {
    const delivery = child(root, "Delivery");
    const period = child(root, "InvoicePeriod");

    if (
      text(delivery, "ActualDeliveryDate") === undefined &&
      text(period, "StartDate") === undefined &&
      text(period, "EndDate") === undefined
    ) {
      check.fatal("BR-IC-11");
    }

    if (
      text(
        child(child(child(delivery, "DeliveryLocation"), "Address"), "Country"),
        "IdentificationCode",
      ) === undefined
    ) {
      check.fatal("BR-IC-12");
    }
  }
}

/** Every `currencyID` under `tree` that is not `currency`, by element name. */
function otherCurrencies(
  tree: unknown,
  currency: string | undefined,
  name: string,
): string[] {
  if (Array.isArray(tree)) {
    return tree.flatMap((item) => otherCurrencies(item, currency, name));
  }

  if (!isRecord(tree)) {
    return [];
  }

  const own = textOf(tree["@currencyID"]);
  const found = own !== undefined && own !== currency ? [`${name} ${own}`] : [];

  return [
    ...found,
    ...Object.entries(tree)
      .filter(([key]) => !key.startsWith("@") && key !== "#text")
      .flatMap(([key, value]) => otherCurrencies(value, currency, key)),
  ];
}

/** Every element whose name ends in `Date`, with its text. */
function datesOf(tree: unknown, name = ""): [string, string | undefined][] {
  if (Array.isArray(tree)) {
    return tree.flatMap((item) => datesOf(item, name));
  }

  const own: [string, string | undefined][] = name.endsWith("Date")
    ? [[name, textOf(tree)]]
    : [];

  if (!isRecord(tree)) {
    return own;
  }

  return [
    ...own,
    ...Object.entries(tree)
      .filter(([key]) => !key.startsWith("@") && key !== "#text")
      .flatMap(([key, value]) => datesOf(value, key)),
  ];
}

const isIsoDate = (value: string | undefined): boolean => {
  if (value === undefined || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    return false;
  }

  // Outside the try, so a runtime without Temporal throws instead of
  // reporting every date as invalid.
  const { PlainDate } = temporal();

  try {
    PlainDate.from(value, { overflow: "reject" });

    return true;
  } catch {
    return false;
  }
};

export function checkPeppolDocument(root: Tree, check: Checker): void {
  if (
    text(root, "BuyerReference") === undefined &&
    text(child(root, "OrderReference"), "ID") === undefined
  ) {
    check.fatal("PEPPOL-EN16931-R003");
  }

  const currency = text(root, "DocumentCurrencyCode");
  const taxCurrency = text(root, "TaxCurrencyCode");

  // The VAT total in the tax currency (BT-111) is the one exception.
  const others = Object.entries(root)
    .filter(([key]) => !key.startsWith("@") && key !== "#text")
    .flatMap(([key, value]) =>
      key === "TaxTotal"
        ? (Array.isArray(value) ? value : [value]).flatMap((total) =>
            isRecord(total) &&
            children(total, "TaxSubtotal").length === 0 &&
            taxCurrency !== undefined &&
            attribute(total, "TaxAmount", "currencyID") === taxCurrency
              ? []
              : otherCurrencies(total, currency, key),
          )
        : otherCurrencies(value, currency, key),
    );

  if (others.length > 0) {
    check.fatal("PEPPOL-EN16931-R051", others.join(", "));
  }

  const withSubtotals = children(root, "TaxTotal").filter(
    (total) => children(total, "TaxSubtotal").length > 0,
  );

  if (withSubtotals.length !== 1) {
    check.fatal("PEPPOL-EN16931-R053", `${withSubtotals.length} found`);
  }

  for (const [name, value] of datesOf(root)) {
    if (!isIsoDate(value)) {
      check.fatal("PEPPOL-EN16931-F001", `${name} ${value ?? "empty"}`);
    }
  }
}
