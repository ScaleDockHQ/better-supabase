import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import {
  dueArtefacts,
  E_INVOICE_ARTEFACT_RULES,
} from "../../../src/cli/doctor/e-invoice-artefacts.ts";
import { RULES } from "../../../src/cli/doctor/rules.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { E_INVOICE_ARTEFACTS } from "../../../src/e-invoicing/index.ts";

type Blocks = NonNullable<Parameters<typeof resolveConfig>[0]["blocks"]>;

// SAFETY: the rule reads only `config`.
const context = (blocks: Blocks) =>
  ({
    config: resolveConfig({ blocks }, "/project"),
  }) as unknown as DoctorContext;

describe("BS740", () => {
  it("is quiet before the next set is due", () => {
    expect(
      dueArtefacts(
        context(["invoices"]),
        E_INVOICE_ARTEFACTS.peppolBis.published,
      ),
    ).toEqual([]);
  });

  it("names each set whose next release is due", () => {
    const found = dueArtefacts(context(["invoices"]), "2099-01-01");

    expect(found.map((finding) => finding.target)).toEqual([
      "e-invoicing.peppolBis",
      "e-invoicing.nlcius",
      "e-invoicing.xrechnung",
    ]);
    expect(found[0]?.message).toContain("3.0.22-hotfix");
    expect(found[0]?.message).toContain("channelValidator");
  });

  it("is quiet without invoices or with e-invoice delivery off", () => {
    expect(dueArtefacts(context(["contacts"]), "2099-01-01")).toEqual([]);
    expect(
      dueArtefacts(
        context([
          {
            block: "invoices",
            tables: { eDeliveries: null, eEndpoints: null },
          },
        ]),
        "2099-01-01",
      ),
    ).toEqual([]);
  });

  it("is a registered warning that checks against today", () => {
    expect(RULES.map((rule) => rule.code)).toContain("BS740");

    const rule = E_INVOICE_ARTEFACT_RULES[0]!;

    expect(rule.severity).toBe("warning");
    expect(Array.isArray(rule.check(context(["invoices"])))).toBe(true);
  });
});
