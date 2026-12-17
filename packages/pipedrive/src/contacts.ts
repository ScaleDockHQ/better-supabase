import type { SourceItem } from "better-supabase/blocks/imports";

import type { Json } from "./client.ts";

import { obj, str } from "./client.ts";

/**
 * The key of a party in the record map. Persons and organizations share the
 * `party` entity, so the key says which one it is.
 */
export const personKey = (id: string): string => `person:${id}`;

export const organizationKey = (id: string): string => `organization:${id}`;

/** Options that change how persons and organizations map. */
export interface PipedriveContactOptions {
  /**
   * The ISO 3166-1 region phone numbers are read in when they have no country
   * prefix, such as `NL`. The contacts block normalizes them with it.
   */
  readonly region?: string;
}

/** A Pipedrive `update_time` as ISO 8601. v1 sent `YYYY-MM-DD HH:MM:SS` UTC. */
export function timeOf(value: unknown): string | undefined {
  const text = str(value);

  if (text === undefined) {
    return undefined;
  }

  const iso = /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/u.test(text)
    ? `${text.replace(" ", "T")}Z`
    : text;

  return Number.isNaN(Date.parse(iso)) ? undefined : iso;
}

/** The id of a row, or of a nested `{ value }` that v1 sent for links. */
export const idOf = (value: unknown): string | undefined =>
  str(value) ?? str(obj(value)["value"]) ?? str(obj(value)["id"]);

const stamp = (row: Json): { readonly sourceUpdatedAt?: string } => {
  const at = timeOf(row["update_time"]);

  return at === undefined ? {} : { sourceUpdatedAt: at };
};

interface Channel {
  readonly value: string;
  readonly label?: string;
  readonly primary: boolean;
}

/** The `emails` or `phones` of a person: `{ value, label, primary }[]`. */
function channelsOf(value: unknown): readonly Channel[] {
  const list: readonly unknown[] = Array.isArray(value) ? value : [];

  return list.flatMap((entry): Channel[] => {
    const fields = obj(entry);
    const address = str(fields["value"]);
    const label = str(fields["label"]);

    return address === undefined
      ? []
      : [
          {
            value: address,
            primary: fields["primary"] === true,
            ...(label === undefined ? {} : { label }),
          },
        ];
  });
}

const primaryOf = (channels: readonly Channel[]): string | undefined =>
  (channels.find((channel) => channel.primary) ?? channels[0])?.value;

/** The staged rows that become contacts targets. */
export interface ContactItems {
  readonly party: readonly SourceItem[];
  readonly party_contact: readonly SourceItem[];
  readonly contact_method: readonly SourceItem[];
  readonly party_location: readonly SourceItem[];
}

/**
 * An organization becomes a `party` of kind `company`, and its address a
 * `party_location`. The address's `country` is a country name in Pipedrive, so
 * it is passed on only when it is already a two-letter code.
 */
export function mapOrganization(row: Json): {
  readonly party?: SourceItem;
  readonly location?: SourceItem;
} {
  const id = idOf(row["id"]);
  const name = str(row["name"]);

  if (id === undefined || name === undefined) {
    return {};
  }

  const key = organizationKey(id);

  const party: SourceItem = {
    key,
    data: { kind: "company", displayName: name },
    ...stamp(row),
  };

  const address = obj(row["address"]);

  const street = [str(address["route"]), str(address["street_number"])]
    .filter((part) => part !== undefined)
    .join(" ");

  const line1 =
    street.length > 0
      ? street
      : (str(address["formatted_address"]) ?? str(address["value"]));

  if (line1 === undefined) {
    return { party };
  }

  const country = str(address["country"]);
  const postalCode = str(address["postal_code"]);
  const city = str(address["locality"]);

  return {
    party,
    location: {
      key: `${key}:address`,
      data: {
        kind: "other",
        line1,
        isPrimary: true,
        ...(postalCode === undefined ? {} : { postalCode }),
        ...(city === undefined ? {} : { city }),
        ...(country !== undefined && /^[A-Za-z]{2}$/u.test(country)
          ? { country: country.toUpperCase() }
          : {}),
      },
      refs: { party: key },
      ...stamp(row),
    },
  };
}

/**
 * A person becomes a `party` of kind `person`, each email and phone a
 * `contact_method`, and the link to its organization a `party_contact`.
 */
export function mapPerson(
  row: Json,
  options: PipedriveContactOptions = {},
): {
  readonly party?: SourceItem;
  readonly methods: readonly SourceItem[];
  readonly link?: SourceItem;
} {
  const id = idOf(row["id"]);
  const name = str(row["name"]);
  const givenName = str(row["first_name"]);
  const lastName = str(row["last_name"]);

  if (id === undefined || (name ?? givenName ?? lastName) === undefined) {
    return { methods: [] };
  }

  const key = personKey(id);
  const emails = channelsOf(row["emails"] ?? row["email"]);
  const phones = channelsOf(row["phones"] ?? row["phone"]);
  const email = primaryOf(emails);
  const phone = primaryOf(phones);
  const region = options.region === undefined ? {} : { region: options.region };

  const party: SourceItem = {
    key,
    data: {
      kind: "person",
      ...(name === undefined ? {} : { displayName: name }),
      ...(givenName === undefined ? {} : { givenName }),
      ...(lastName === undefined ? {} : { lastName }),
      ...(email === undefined ? {} : { email }),
      ...(phone === undefined ? {} : { phone }),
      ...(phone === undefined ? {} : region),
    },
    ...stamp(row),
  };

  const method = (
    channel: string,
    entry: Channel,
    primary: string | undefined,
  ): SourceItem => ({
    // The address in the key keeps it stable when Pipedrive reorders the list.
    key: `${key}:${channel}:${entry.value.toLowerCase()}`,
    data: {
      partyKind: "person",
      channel,
      address: entry.value,
      isPrimary: entry.value === primary,
      ...(entry.label === undefined ? {} : { label: entry.label }),
      ...(channel === "email" ? {} : region),
    },
    refs: { party: key },
    ...stamp(row),
  });

  const methods = [
    ...emails.map((entry) => method("email", entry, email)),
    ...phones.map((entry) =>
      method(entry.label === "mobile" ? "mobile" : "phone", entry, phone),
    ),
  ];

  const org = idOf(row["org_id"]);

  return {
    party,
    methods,
    ...(org === undefined
      ? {}
      : {
          link: {
            key: `${organizationKey(org)}:${key}`,
            data: { isPrimary: false },
            refs: { company: organizationKey(org), person: key },
            ...stamp(row),
          },
        }),
  };
}

/** Maps every person and organization to the contacts targets. */
export function mapContacts(
  persons: readonly Json[],
  organizations: readonly Json[],
  options: PipedriveContactOptions = {},
): ContactItems {
  const party: SourceItem[] = [];
  const locations: SourceItem[] = [];
  const methods: SourceItem[] = [];
  const links: SourceItem[] = [];

  for (const row of organizations) {
    const mapped = mapOrganization(row);

    if (mapped.party !== undefined) {
      party.push(mapped.party);
    }

    if (mapped.location !== undefined) {
      locations.push(mapped.location);
    }
  }

  for (const row of persons) {
    const mapped = mapPerson(row, options);

    if (mapped.party !== undefined) {
      party.push(mapped.party);
    }

    methods.push(...mapped.methods);

    if (mapped.link !== undefined) {
      links.push(mapped.link);
    }
  }

  return {
    party,
    party_contact: links,
    contact_method: dedupe(methods),
    party_location: locations,
  };
}

/** Keeps the first item of each key: a person may list one address twice. */
function dedupe(items: readonly SourceItem[]): readonly SourceItem[] {
  const seen = new Set<string>();

  return items.filter((item) => {
    if (seen.has(item.key)) {
      return false;
    }

    seen.add(item.key);

    return true;
  });
}
