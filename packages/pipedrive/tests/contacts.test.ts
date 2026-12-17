import { describe, expect, it } from "vitest";

import { mapContacts, mapOrganization, mapPerson } from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

describe("mapOrganization", () => {
  it("maps a company and its address, dropping a country name", () => {
    expect(mapOrganization({ ...fx.organization })).toEqual({
      party: {
        key: "organization:10",
        data: { kind: "company", displayName: "Acme BV" },
        sourceUpdatedAt: "2026-12-01T10:00:00Z",
      },
      location: {
        key: "organization:10:address",
        data: {
          kind: "other",
          line1: "Main 1",
          isPrimary: true,
          postalCode: "3511 AA",
          city: "Utrecht",
        },
        refs: { party: "organization:10" },
        sourceUpdatedAt: "2026-12-01T10:00:00Z",
      },
    });
  });

  it("keeps a two-letter country code", () => {
    const mapped = mapOrganization({
      ...fx.organization,
      address: { formatted_address: "Rue 1, Brussels", country: "be" },
    });

    expect(mapped.location?.data).toMatchObject({
      line1: "Rue 1, Brussels",
      country: "BE",
    });
  });

  it("skips an organization without a name", () => {
    expect(mapOrganization({ id: 1 })).toEqual({});
  });
});

describe("mapPerson", () => {
  it("maps a person, its channels and its organization link", () => {
    const mapped = mapPerson({ ...fx.person }, { region: "NL" });

    expect(mapped.party).toEqual({
      key: "person:20",
      data: {
        kind: "person",
        displayName: "Ada Lovelace",
        givenName: "Ada",
        lastName: "Lovelace",
        email: "ada@acme.test",
        phone: "06 12345678",
        region: "NL",
      },
      sourceUpdatedAt: "2026-12-02T10:00:00Z",
    });
    expect(mapped.methods.map((item) => [item.key, item.data])).toEqual([
      [
        "person:20:email:ada@acme.test",
        {
          partyKind: "person",
          channel: "email",
          address: "ada@acme.test",
          isPrimary: true,
          label: "work",
        },
      ],
      [
        "person:20:email:ada@home.test",
        {
          partyKind: "person",
          channel: "email",
          address: "ada@home.test",
          isPrimary: false,
          label: "home",
        },
      ],
      [
        "person:20:mobile:06 12345678",
        {
          partyKind: "person",
          channel: "mobile",
          address: "06 12345678",
          isPrimary: true,
          label: "mobile",
          region: "NL",
        },
      ],
    ]);
    expect(mapped.link).toEqual({
      key: "organization:10:person:20",
      data: { isPrimary: false },
      refs: { company: "organization:10", person: "person:20" },
      sourceUpdatedAt: "2026-12-02T10:00:00Z",
    });
  });

  it("reads a v1 update time and a v1 org link object", () => {
    const mapped = mapPerson({
      id: 3,
      name: "Bo",
      org_id: { value: 7, name: "Beta" },
      update_time: "2026-12-02 10:00:00",
    });

    expect(mapped.party?.sourceUpdatedAt).toBe("2026-12-02T10:00:00Z");
    expect(mapped.link?.refs).toEqual({
      company: "organization:7",
      person: "person:3",
    });
  });
});

describe("mapContacts", () => {
  it("puts persons and organizations in one party entity", () => {
    const items = mapContacts([{ ...fx.person }], [{ ...fx.organization }]);

    expect(items.party.map((item) => item.key)).toEqual([
      "organization:10",
      "person:20",
    ]);
    expect(items.party_contact).toHaveLength(1);
    expect(items.contact_method).toHaveLength(3);
    expect(items.party_location).toHaveLength(1);
  });

  it("drops a channel a person lists twice", () => {
    const items = mapContacts(
      [
        {
          id: 1,
          name: "A",
          emails: [{ value: "a@x.test" }, { value: "A@x.test" }],
        },
      ],
      [],
    );

    expect(items.contact_method).toHaveLength(1);
  });
});
