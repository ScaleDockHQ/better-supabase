import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  E_INVOICE_ARTEFACTS,
  E_INVOICE_RULES,
  fromUbl,
  XRECHNUNG_CUSTOMIZATION,
  xrechnungValidator,
} from "../../src/e-invoicing/index.ts";

const official = (name: string): string =>
  readFileSync(
    new URL(`schemas/xrechnung-3.0.2-${name}-ubl.xml`, import.meta.url),
    "utf-8",
  );

describe(`XRechnung ${SPEC_PINS.xrechnung}, KoSIT artefacts ${SPEC_PINS.xrechnungArtefacts}`, () => {
  it("pins the specification identifier and the artefact set (BR-DE-21)", () => {
    expect(XRECHNUNG_CUSTOMIZATION).toBe(
      `urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_${SPEC_PINS.xrechnung}`,
    );
    expect(E_INVOICE_ARTEFACTS.xrechnung.version).toBe(
      SPEC_PINS.xrechnungArtefacts,
    );
  });

  it("lists its rules under the official ids", () => {
    const ids = E_INVOICE_RULES.filter(
      (rule) => rule.ruleSet === "xrechnung",
    ).map((rule) => rule.id);

    expect(ids.length).toBeGreaterThan(25);
    expect(ids.every((id) => /^BR-(?:DE|TMP)-\d+(?:-[ab])?$/.test(id))).toBe(
      true,
    );
  });

  it.each(["01.01a", "01.10a"])(
    "accepts KoSIT's example %s and reads it back",
    async (name) => {
      const xml = official(name);

      const result = await xrechnungValidator().validate({
        type: "Invoice",
        id: name,
        xml,
      });

      expect(result).toEqual({
        valid: true,
        assertions: [],
        validator: "xrechnung",
      });
      expect((await fromUbl(xml)).seller.endpoint.id).not.toBe("");
    },
  );
});
