import { describe, expect, it } from "vitest";

import { berlinGroupFeed } from "../../src/blocks/banking/berlin-group.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`Berlin Group NextGenPSD2 ${SPEC_PINS.berlinGroupXs2a}`, () => {
  it("reads booked transactions with the headers the framework requires", async () => {
    const calls: { url: string; headers: Headers }[] = [];

    const feed = berlinGroupFeed({
      baseUrl: "https://bank.example/v1",
      consentId: "c-1",
      fetch: async (input: RequestInfo | URL, init?: RequestInit) => {
        calls.push({ url: String(input), headers: new Headers(init?.headers) });

        return Response.json({ transactions: { booked: [] } });
      },
    });

    await feed.transactions("a b", "2026-01-01");

    const url = new URL(calls[0]?.url ?? "https://none.invalid");

    expect(url.pathname).toBe("/v1/accounts/a%20b/transactions");
    expect(url.searchParams.get("bookingStatus")).toBe("booked");
    expect(url.searchParams.get("dateFrom")).toBe("2026-01-01");
    expect(calls[0]?.headers.get("consent-id")).toBe("c-1");
    expect(calls[0]?.headers.get("x-request-id")).toBeTruthy();
  });

  it(`reads the transactions of the V2 suite (Implementation Guidelines ${SPEC_PINS.berlinGroupXs2aV2}, 4.4.4)`, async () => {
    const urls: string[] = [];

    // Example 1 of section 4.4.4, with the optional references of the Data
    // Dictionary 2.4.1 added to the second transaction.
    const feed = berlinGroupFeed({
      version: "2",
      baseUrl: "https://api.testbank.com/psd2/v2",
      consentId: "123cons456",
      fetch: async (input: RequestInfo | URL) => {
        urls.push(String(input));

        return Response.json({
          account: { iban: "DE2310010010123456788" },
          transactions: {
            booked: [
              {
                transactionId: "1234567",
                creditor: { name: "John Miles" },
                creditorAccount: { iban: "DE67100100101306118605" },
                transactionAmount: { currency: "EUR", amount: "-256.67" },
                bookingDate: "2017-10-25",
                valueDate: "2017-10-26",
                remittanceInformationUnstructured: ["Example 1"],
              },
              {
                transactionId: "1234568",
                references: { endToEndId: "E2E-1" },
                debtor: { name: "Paul Simpson" },
                debtorAccount: { iban: "NL76RABO0359400371" },
                transactionAmount: { currency: "EUR", amount: "343.01" },
                bookingDate: "2017-10-25",
                valueDate: "2017-10-26",
                remittanceInformationStructured: [
                  {
                    creditorReferenceInformation: {
                      reference: "RF18539007547034",
                    },
                  },
                ],
              },
            ],
            _links: {
              account: { href: "/psd2/v2/accounts/3dc3d5b3" },
              ...(urls.length === 1
                ? {
                    next: {
                      href: "/psd2/v2/accounts/3dc3d5b3/transactions?page=2",
                    },
                  }
                : {}),
            },
          },
        });
      },
    });

    const transactions = await feed
      .transactions("3dc3d5b3", "2017-07-01")
      .orThrow();

    expect(urls).toEqual([
      "https://api.testbank.com/psd2/v2/accounts/3dc3d5b3/transactions?bookingStatus=booked&dateFrom=2017-07-01",
      "https://api.testbank.com/psd2/v2/accounts/3dc3d5b3/transactions?page=2",
    ]);
    expect(transactions.slice(0, 2)).toEqual([
      {
        externalId: "1234567",
        bookedOn: "2017-10-25",
        valueOn: "2017-10-26",
        amount: { amount: -25_667n, currency: "EUR" },
        counterpartyName: "John Miles",
        counterpartyIban: "DE67100100101306118605",
        remittance: "Example 1",
      },
      {
        externalId: "1234568",
        bookedOn: "2017-10-25",
        valueOn: "2017-10-26",
        amount: { amount: 34_301n, currency: "EUR" },
        counterpartyName: "Paul Simpson",
        counterpartyIban: "NL76RABO0359400371",
        structuredReference: "RF18539007547034",
        endToEndId: "E2E-1",
      },
    ]);
  });
});
