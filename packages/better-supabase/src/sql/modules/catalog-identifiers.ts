import { fail } from "../shared.ts";

/** The identifier types `product_identifiers.type` accepts. */
export const IDENTIFIER_TYPES = [
  "ean",
  "gtin",
  "supplier",
  "manufacturer",
  "other",
] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** The type and value validation shared by the function and the import. */
export const checks = (
  value: string,
  type: string,
): string => `if ${type} is null or ${type} not in (${list(IDENTIFIER_TYPES)}) then
    ${fail("CATALOG_IDENTIFIER_TYPE_INVALID", `the type must be one of ${IDENTIFIER_TYPES.join(", ")}`, "22023")}
  end if;
  if ${value} is null or length(${value}) not between 1 and 100 then
    ${fail("CATALOG_IDENTIFIER_INVALID", "the value must be 1 to 100 characters", "22023")}
  end if;
  if ${type} = 'ean' and ${value} !~ '^([0-9]{8}|[0-9]{12,14})$' then
    ${fail("CATALOG_IDENTIFIER_INVALID", "an EAN has 8, 12, 13 or 14 digits", "22023")}
  end if;
  if ${type} = 'gtin' then
    if ${value} !~ '^([0-9]{8}|[0-9]{12,14})$' then
      ${fail("CATALOG_IDENTIFIER_INVALID", "a GTIN has 8, 12, 13 or 14 digits", "22023")}
    end if;
    -- GS1 General Specifications 7.9.1: the mod-10 check digit, stored as GTIN-14.
    ${value} := lpad(${value}, 14, '0');
    if (10 - (select sum(substr(${value}, g, 1)::integer * (case when g % 2 = 1 then 3 else 1 end)) from generate_series(1, 13) g) % 10) % 10 <> substr(${value}, 14, 1)::integer then
      ${fail("CATALOG_IDENTIFIER_INVALID", "the GTIN's check digit is wrong", "22023")}
    end if;
  end if;`;
