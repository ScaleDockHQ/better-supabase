import * as v from "valibot";
import { describe, expect, it } from "vitest";

import {
  contractChangesSchema,
  contractInputSchema,
  contractsBlock,
  contractsBinding,
  createContracts,
  obligationInputSchema,
} from "../../../src/blocks/contracts/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";
const PARTY = { type: "party", id: "p1" };

const FULL = {
  id: "k1",
  organizationId: "org-1",
  title: "Master services agreement",
  description: "Hosting and support",
  counterpartyType: "party",
  counterpartyId: "p1",
  ownerId: "u1",
  status: "active",
  value: "1200000",
  currency: "EUR",
  startsOn: "2026-01-01",
  endsOn: "2026-12-31",
  autoRenew: true,
  renewalMonths: 12,
  noticeDays: 30,
  noticeDeadline: "2026-12-01",
  renewedCount: 1,
  signatureRequestId: "s1",
  signedAt: AT,
  terminatedAt: AT,
  terminationReason: "Breach",
  createdBy: "u0",
  createdAt: AT,
  updatedAt: AT,
  fields: { region: "emea" },
};

const MINIMAL = {
  id: "k2",
  organizationId: "org-1",
  title: "NDA",
  status: "draft",
  renewalMonths: "12",
  noticeDays: null,
  createdAt: AT,
  updatedAt: AT,
};

const OBLIGATION = {
  id: "o1",
  organizationId: "org-1",
  contractId: "k1",
  title: "Quarterly report",
  description: "Usage report",
  dueOn: "2026-11-01",
  ownerId: "u1",
  status: "done",
  overdue: false,
  completedAt: AT,
  completedBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const BARE_OBLIGATION = {
  id: "o2",
  organizationId: "org-1",
  contractId: "k1",
  title: "Kick-off",
  status: "open",
  overdue: true,
  dueOn: "",
  createdAt: AT,
  updatedAt: AT,
};

const Fields = v.object({ region: v.picklist(["emea", "amer"]) });

const validate = (
  schema: { "~standard": { validate: (value: unknown) => unknown } },
  value: unknown,
) => schema["~standard"].validate(value) as { issues?: unknown[] };

describe("createContracts", () => {
  it("creates a draft with every attribute and reads every column back", async () => {
    const t = fieldsTransport({ create_contract: () => FULL });
    const contracts = createContracts({ transport: t });

    const contract = await contracts
      .create({
        organizationId: "org-1",
        input: {
          title: "Master services agreement",
          description: "Hosting and support",
          counterparty: PARTY,
          ownerId: "u1",
          value: money(1_200_000n, "EUR"),
          startsOn: Temporal.PlainDate.from("2026-01-01"),
          endsOn: Temporal.PlainDate.from("2026-12-31"),
          autoRenew: true,
          renewalMonths: 12,
          noticeDays: 30,
        },
      })
      .orThrow();

    expect(t.calls).toEqual([
      [
        "create_contract",
        {
          tenant: "org-1",
          attrs: {
            title: "Master services agreement",
            description: "Hosting and support",
            counterpartyType: "party",
            counterpartyId: "p1",
            ownerId: "u1",
            value: "1200000",
            currency: "EUR",
            startsOn: "2026-01-01",
            endsOn: "2026-12-31",
            autoRenew: true,
            renewalMonths: 12,
            noticeDays: 30,
          },
        },
      ],
    ]);
    expect(contract).toMatchObject({
      id: "k1",
      counterparty: PARTY,
      value: money(1_200_000n, "EUR"),
      status: "active",
      autoRenew: true,
      renewedCount: 1,
      signatureRequestId: "s1",
      terminationReason: "Breach",
      createdBy: "u0",
      fields: { region: "emea" },
    });
    expect(contract.noticeDeadline?.toString()).toBe("2026-12-01");
    expect(contract.signedAt?.toString()).toBe(AT);
  });

  it("drafts a contract from a quote, with what the caller overrides", async () => {
    const t = fieldsTransport({ contract_from_quote: () => MINIMAL });
    const contracts = createContracts({ transport: t });

    expect((await contracts.fromQuote({ quoteId: "q1" }).orThrow()).id).toBe(
      "k2",
    );

    await contracts
      .fromQuote({ quoteId: "q1", input: { title: "NDA", noticeDays: 30 } })
      .orThrow();

    expect(t.calls).toEqual([
      ["contract_from_quote", { quote: "q1", attrs: {} }],
      [
        "contract_from_quote",
        { quote: "q1", attrs: { title: "NDA", noticeDays: 30 } },
      ],
    ]);
  });

  it("leaves out the columns a draft doesn't have", async () => {
    const t = fieldsTransport({ get_contract: () => MINIMAL });

    const contract = await createContracts({ transport: t })
      .get("k2")
      .orThrow();

    expect(Object.keys(contract).toSorted()).toEqual([
      "autoRenew",
      "createdAt",
      "fields",
      "id",
      "noticeDays",
      "organizationId",
      "renewalMonths",
      "renewedCount",
      "status",
      "title",
      "updatedAt",
    ]);
    expect(contract).toMatchObject({
      autoRenew: false,
      renewalMonths: 12,
      noticeDays: 0,
      renewedCount: 0,
    });
    expect(t.calls).toEqual([["get_contract", { contract_id: "k2" }]]);
  });

  it("writes and checks the extra fields on create and update", async () => {
    const t = fieldsTransport({
      create_contract: () => FULL,
      update_contract: () => FULL,
    });

    const contracts = createContracts({ transport: t, fields: Fields });

    const created = await contracts
      .create({
        organizationId: "org-1",
        input: { title: "MSA", fields: { region: "emea" } },
      })
      .orThrow();

    expect(created.fields.region).toBe("emea");
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      attrs: { title: "MSA" },
      fields: { region: "emea" },
    });

    const refused = await contracts.update({
      contractId: "k1",
      changes: {
        // SAFETY: a value the schema refuses, to prove the client checks it.
        fields: { region: "mars" } as unknown as { region: "emea" },
      },
    });

    expect(refused.ok ? undefined : refused.error.kind).toBe("validation");

    await contracts
      .update({ contractId: "k1", changes: { noticeDays: 60 } })
      .orThrow();
    await contracts
      .update({ contractId: "k1", changes: { fields: { region: "amer" } } })
      .orThrow();

    expect(t.calls[1]).toEqual([
      "update_contract",
      { contract_id: "k1", attrs: { noticeDays: 60 } },
    ]);
    expect(t.calls[2]?.[1]["fields"]).toEqual({ region: "amer" });
  });

  it("returns a validation error for a stored value the schema refuses", async () => {
    const t = fieldsTransport({
      get_contract: () => ({ ...FULL, fields: { region: "x" } }),
    });

    const read = await createContracts({ transport: t, fields: Fields }).get(
      "k1",
    );

    expect(read.ok ? undefined : read.error.kind).toBe("validation");
  });

  it("moves a contract through its lifecycle and out for signature", async () => {
    const t = fieldsTransport({
      transition_contract: () => FULL,
      send_contract_for_signature: () => FULL,
    });

    const contracts = createContracts({ transport: t });

    await contracts
      .transition({ contractId: "k1", action: "submit" })
      .orThrow();
    await contracts
      .transition({ contractId: "k1", action: "terminate", reason: "Breach" })
      .orThrow();
    await contracts
      .sendForSignature({ contractId: "k1", input: { signers: ["u1"] } })
      .orThrow();
    await contracts
      .sendForSignature({
        contractId: "k1",
        input: {
          signers: ["u1", "u2"],
          signOrder: "sequential",
          message: "Please sign",
        },
      })
      .orThrow();

    expect(t.calls).toEqual([
      [
        "transition_contract",
        { contract_id: "k1", action: "submit", reason: null },
      ],
      [
        "transition_contract",
        { contract_id: "k1", action: "terminate", reason: "Breach" },
      ],
      [
        "send_contract_for_signature",
        {
          contract_id: "k1",
          signers: ["u1"],
          sign_order: "parallel",
          message: null,
        },
      ],
      [
        "send_contract_for_signature",
        {
          contract_id: "k1",
          signers: ["u1", "u2"],
          sign_order: "sequential",
          message: "Please sign",
        },
      ],
    ]);
  });

  it("lists an organization's contracts and a counterparty's", async () => {
    const t = fieldsTransport({ list_contracts: () => [FULL, MINIMAL] });
    const contracts = createContracts({ transport: t });

    const listed = await contracts.list({ organizationId: "org-1" }).orThrow();

    await contracts
      .list({
        organizationId: "org-1",
        status: "active",
        ownerId: "u1",
        renewingBefore: Temporal.PlainDate.from("2027-01-01"),
        before: Temporal.Instant.from(AT),
        pageSize: 10,
      })
      .orThrow();
    await contracts.forCounterparty({ counterparty: PARTY }).orThrow();

    expect(listed.map((contract) => contract.id)).toEqual(["k1", "k2"]);
    expect(t.calls).toEqual([
      [
        "list_contracts",
        {
          tenant: "org-1",
          status: null,
          counterparty_type: null,
          counterparty_id: null,
          owner_id: null,
          renewing_before: null,
          before: null,
          before_id: null,
          page_size: null,
        },
      ],
      [
        "list_contracts",
        {
          tenant: "org-1",
          status: "active",
          counterparty_type: null,
          counterparty_id: null,
          owner_id: "u1",
          renewing_before: "2027-01-01",
          before: AT,
          before_id: null,
          page_size: 10,
        },
      ],
      [
        "list_contracts",
        {
          tenant: null,
          status: null,
          counterparty_type: "party",
          counterparty_id: "p1",
          owner_id: null,
          renewing_before: null,
          before: null,
          before_id: null,
          page_size: null,
        },
      ],
    ]);
  });

  it("runs the renewals", async () => {
    const t = fieldsTransport({
      run_contract_renewals: () => ({ renewed: 2, expired: "1" }),
    });

    const contracts = createContracts({ transport: t });

    expect(await contracts.runRenewals().orThrow()).toEqual({
      renewed: 2,
      expired: 1,
    });

    await contracts
      .runRenewals(Temporal.PlainDate.from("2026-12-31"))
      .orThrow();

    expect(t.calls).toEqual([
      ["run_contract_renewals", { as_of: null }],
      ["run_contract_renewals", { as_of: "2026-12-31" }],
    ]);
  });

  it("saves, settles, deletes and lists obligations", async () => {
    const t = fieldsTransport({
      upsert_contract_obligation: () => OBLIGATION,
      set_contract_obligation_status: () => OBLIGATION,
      delete_contract_obligation: () => BARE_OBLIGATION,
      page_contract_obligations: () => ({
        items: [OBLIGATION, BARE_OBLIGATION],
      }),
    });

    const contracts = createContracts({ transport: t });

    const saved = await contracts
      .saveObligation({
        contractId: "k1",
        input: {
          title: "Quarterly report",
          description: "Usage report",
          dueOn: Temporal.PlainDate.from("2026-11-01"),
          ownerId: "u1",
          obligationId: "o1",
        },
      })
      .orThrow();

    await contracts
      .saveObligation({ contractId: "k1", input: { title: "Kick-off" } })
      .orThrow();
    await contracts
      .setObligationStatus({ obligationId: "o1", status: "done" })
      .orThrow();

    const deleted = await contracts.deleteObligation("o2").orThrow();

    const listed = await contracts
      .obligationPage({ organizationId: "org-1" })
      .orThrow();

    await contracts
      .obligationPage({
        organizationId: "org-1",
        filters: {
          contractId: ["k1"],
          ownerId: ["u1"],
          status: ["open"],
          dueBefore: ["2026-12-01"],
        },
        limit: 5,
      })
      .orThrow();

    expect(saved).toMatchObject({
      status: "done",
      ownerId: "u1",
      completedBy: "u1",
      description: "Usage report",
    });
    expect(saved.dueOn?.toString()).toBe("2026-11-01");
    expect(saved.completedAt?.toString()).toBe(AT);
    expect(Object.keys(deleted).toSorted()).toEqual([
      "contractId",
      "createdAt",
      "id",
      "organizationId",
      "overdue",
      "status",
      "title",
      "updatedAt",
    ]);
    expect(deleted.overdue).toBe(true);
    expect(listed.items).toHaveLength(2);
    expect(t.calls).toEqual([
      [
        "upsert_contract_obligation",
        {
          contract_id: "k1",
          title: "Quarterly report",
          due_on: "2026-11-01",
          owner_id: "u1",
          description: "Usage report",
          obligation_id: "o1",
        },
      ],
      [
        "upsert_contract_obligation",
        {
          contract_id: "k1",
          title: "Kick-off",
          due_on: null,
          owner_id: null,
          description: null,
          obligation_id: null,
        },
      ],
      [
        "set_contract_obligation_status",
        { obligation_id: "o1", status: "done" },
      ],
      ["delete_contract_obligation", { obligation_id: "o2" }],
      [
        "page_contract_obligations",
        { tenant: "org-1", filters: { paged: true } },
      ],
      [
        "page_contract_obligations",
        {
          tenant: "org-1",
          filters: {
            contractId: ["k1"],
            ownerId: ["u1"],
            status: ["open"],
            dueBefore: ["2026-12-01"],
            limit: 5,
            paged: true,
          },
        },
      ],
    ]);
  });

  it("rejects malformed rows", async () => {
    const t = fieldsTransport({
      get_contract: () => ({ ...MINIMAL, status: "lost" }),
      delete_contract_obligation: () => ({
        ...BARE_OBLIGATION,
        status: "late",
      }),
      run_contract_renewals: () => [],
    });

    const contracts = createContracts({ transport: t });

    expect((await contracts.get("k2")).ok).toBe(false);
    expect((await contracts.deleteObligation("o2")).ok).toBe(false);
    expect((await contracts.runRenewals()).ok).toBe(false);
  });

  it("runs the hooks and logs through the logger", async () => {
    const seen: string[] = [];

    const contracts = createContracts({
      transport: fieldsTransport({ get_contract: () => MINIMAL }),
      logger: {
        error: () => undefined,
        warn: () => undefined,
        info: () => undefined,
        debug: () => undefined,
      },
      hooks: {
        get: {
          after: () => {
            seen.push("get");
          },
        },
      },
    });

    await contracts.get("k2").orThrow();

    expect(seen).toEqual(["get"]);
  });
});

describe("contracts block", () => {
  it("loads a counterparty's contracts on its record page", async () => {
    const t = fieldsTransport({ list_contracts: () => [MINIMAL] });
    const contracts = createContracts({ transport: t });

    const loaded = await contractsBinding.get(contracts, PARTY, undefined);

    expect(loaded.ok ? loaded.data.map((row) => row.id) : []).toEqual(["k2"]);
    expect(t.calls[0]?.[1]).toMatchObject({
      tenant: null,
      counterparty_type: "party",
      counterparty_id: "p1",
    });
    expect(contractsBlock.name).toBe("contracts");
  });

  it("validates the inputs", () => {
    expect(
      validate(contractInputSchema, {
        title: "MSA",
        value: { amount: 100n, currency: "EUR" },
        noticeDays: 30,
      }).issues,
    ).toBeUndefined();
    expect(validate(contractInputSchema, { title: "" }).issues).toBeDefined();
    expect(
      validate(contractChangesSchema, { renewalMonths: 0 }).issues,
    ).toBeDefined();
    expect(validate(contractChangesSchema, {}).issues).toBeUndefined();
    expect(
      validate(obligationInputSchema, { title: "Report", dueOn: "soon" })
        .issues,
    ).toBeDefined();
  });
});

describe("contracts page", () => {
  it("maps the rows of a page", async () => {
    const t = fieldsTransport({
      page_contracts: () => ({
        items: [MINIMAL],
        hasMore: false,
        nextCursor: null,
      }),
    });

    const page = await createContracts({ transport: t })
      .page({ organizationId: "o" })
      .orThrow();

    expect(page.items).toHaveLength(1);
  });
});

const COVERAGE = {
  id: "cov-1",
  organizationId: "org-1",
  source: "contract",
  coversLabour: true,
  coversParts: false,
  coversTravel: true,
  priceRule: "rate",
  timeZone: "Europe/Brussels",
  priority: "2",
  version: 3,
  status: "draft",
  contractId: "k1",
  assetId: "a1",
  label: "Gold plan",
  discountBps: 1000,
  rateAmount: "9000",
  rateCurrency: "EUR",
  days: [1, 2, 3, 4, 5],
  hoursFrom: "08:00",
  hoursTo: "18:00",
  slaPolicyId: "sla-1",
  startsOn: "2026-01-01",
  endsOn: "2026-12-31",
};

const WARRANTY = {
  id: "cov-2",
  organizationId: "org-1",
  source: "warranty",
  coversLabour: true,
  coversParts: true,
  coversTravel: false,
  priceRule: "included",
  timeZone: "UTC",
  priority: 1,
  version: 1,
  status: "active",
  discountBps: null,
  rateAmount: null,
  days: null,
};

describe("contract coverage and entitlements", () => {
  it("saves a coverage with every attribute and reads every column back", async () => {
    const t = fieldsTransport({ save_contract_coverage: () => COVERAGE });

    const coverage = await createContracts({ transport: t })
      .saveCoverage({
        organizationId: "org-1",
        input: {
          contractId: "k1",
          source: "contract",
          assetId: "a1",
          label: "Gold plan",
          coversLabour: true,
          coversParts: false,
          coversTravel: true,
          priceRule: "rate",
          discountBps: 1000,
          rate: money(9000n, "EUR"),
          days: [1, 2, 3, 4, 5],
          hoursFrom: "08:00",
          hoursTo: "18:00",
          timeZone: "Europe/Brussels",
          slaPolicyId: "sla-1",
          priority: 2,
          startsOn: Temporal.PlainDate.from("2026-01-01"),
          endsOn: Temporal.PlainDate.from("2026-12-31"),
        },
      })
      .orThrow();

    expect(t.calls).toEqual([
      [
        "save_contract_coverage",
        {
          tenant: "org-1",
          coverage_id: null,
          attrs: {
            contractId: "k1",
            source: "contract",
            assetId: "a1",
            label: "Gold plan",
            coversLabour: true,
            coversParts: false,
            coversTravel: true,
            priceRule: "rate",
            discountBps: 1000,
            rateAmount: "9000",
            rateCurrency: "EUR",
            days: [1, 2, 3, 4, 5],
            hoursFrom: "08:00",
            hoursTo: "18:00",
            timeZone: "Europe/Brussels",
            slaPolicyId: "sla-1",
            priority: 2,
            startsOn: "2026-01-01",
            endsOn: "2026-12-31",
          },
        },
      ],
    ]);
    expect(coverage).toMatchObject({
      id: "cov-1",
      source: "contract",
      priceRule: "rate",
      priority: 2,
      version: 3,
      rate: money(9000n, "EUR"),
      days: [1, 2, 3, 4, 5],
      slaPolicyId: "sla-1",
    });
    expect(coverage.startsOn?.toString()).toBe("2026-01-01");
    expect(coverage.endsOn?.toString()).toBe("2026-12-31");
  });

  it("moves a coverage through review and leaves out absent columns", async () => {
    const t = fieldsTransport({
      save_contract_coverage: () => WARRANTY,
      revise_contract_coverage: () => ({ ...WARRANTY, status: "draft" }),
      approve_contract_coverage: () => ({ ...WARRANTY, status: "approved" }),
      activate_contract_coverage: () => WARRANTY,
    });

    const contracts = createContracts({ transport: t });

    const saved = await contracts
      .saveCoverage({ organizationId: "org-1", coverageId: "cov-2", input: {} })
      .orThrow();

    const revised = await contracts.reviseCoverage("cov-2").orThrow();
    const approved = await contracts.approveCoverage("cov-2").orThrow();
    const active = await contracts.activateCoverage("cov-2").orThrow();

    expect(Object.keys(saved).toSorted()).toEqual([
      "coversLabour",
      "coversParts",
      "coversTravel",
      "id",
      "organizationId",
      "priceRule",
      "priority",
      "source",
      "status",
      "timeZone",
      "version",
    ]);
    expect([revised.status, approved.status, active.status]).toEqual([
      "draft",
      "approved",
      "active",
    ]);
    expect(t.calls.slice(1)).toEqual([
      ["revise_contract_coverage", { coverage_id: "cov-2" }],
      ["approve_contract_coverage", { coverage_id: "cov-2" }],
      ["activate_contract_coverage", { coverage_id: "cov-2" }],
    ]);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      coverage_id: "cov-2",
      attrs: {},
    });
  });

  it("grants a warranty and lists coverages", async () => {
    const t = fieldsTransport({
      grant_warranty: () => WARRANTY,
      list_contract_coverages: () => [COVERAGE, WARRANTY],
    });

    const contracts = createContracts({ transport: t });

    await contracts
      .grantWarranty({
        organizationId: "org-1",
        assetId: "a1",
        months: 24,
        startsOn: Temporal.PlainDate.from("2026-02-01"),
        slaPolicyId: "sla-1",
        label: "Factory warranty",
      })
      .orThrow();
    await contracts
      .grantWarranty({ organizationId: "org-1", assetId: "a1", months: 12 })
      .orThrow();

    const listed = await contracts
      .coverages({
        organizationId: "org-1",
        contractId: "k1",
        assetId: "a1",
        status: "active",
        pageSize: 10,
      })
      .orThrow();

    await contracts.coverages({ organizationId: "org-1" }).orThrow();

    expect(listed.map((each) => each.id)).toEqual(["cov-1", "cov-2"]);
    expect(t.calls).toEqual([
      [
        "grant_warranty",
        {
          tenant: "org-1",
          asset_id: "a1",
          months: 24,
          starts_on: "2026-02-01",
          attrs: { slaPolicyId: "sla-1", label: "Factory warranty" },
        },
      ],
      [
        "grant_warranty",
        {
          tenant: "org-1",
          asset_id: "a1",
          months: 12,
          starts_on: null,
          attrs: {},
        },
      ],
      [
        "list_contract_coverages",
        {
          tenant: "org-1",
          contract_id: "k1",
          asset_id: "a1",
          status: "active",
          page_size: 10,
        },
      ],
      [
        "list_contract_coverages",
        {
          tenant: "org-1",
          contract_id: null,
          asset_id: null,
          status: null,
          page_size: null,
        },
      ],
    ]);
  });

  it("resolves an entitlement with or without a coverage", async () => {
    const t = fieldsTransport({
      resolve_entitlement: (args) =>
        args["line"] === "parts"
          ? {
              source: "none",
              covered: false,
              warning: "not_covered",
              reason: "No coverage for parts",
              outranked: null,
            }
          : {
              source: "warranty",
              covered: true,
              warning: "none",
              reason: "Warranty covers labour",
              outranked: ["cov-1"],
              coverageId: "cov-2",
              contractId: "k1",
              slaPolicyId: "sla-1",
            },
    });

    const contracts = createContracts({ transport: t });

    const covered = await contracts
      .resolveEntitlement({
        organizationId: "org-1",
        subject: { type: "work_order", id: "w1" },
        assetId: "a1",
        at: Temporal.Instant.from(AT),
        line: "labour",
      })
      .orThrow();

    const none = await contracts
      .resolveEntitlement({ organizationId: "org-1", line: "parts" })
      .orThrow();

    expect(covered).toEqual({
      source: "warranty",
      covered: true,
      warning: "none",
      reason: "Warranty covers labour",
      outranked: ["cov-1"],
      coverageId: "cov-2",
      contractId: "k1",
      slaPolicyId: "sla-1",
    });
    expect(none).toEqual({
      source: "none",
      covered: false,
      warning: "not_covered",
      reason: "No coverage for parts",
      outranked: [],
    });
    expect(t.calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      subject_type: "work_order",
      subject_id: "w1",
      asset_id: "a1",
      line: "labour",
    });
    expect(t.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      subject_type: null,
      subject_id: null,
      asset_id: null,
      at: null,
      line: "parts",
    });
  });

  it("prices a line against its entitlement", async () => {
    const t = fieldsTransport({
      entitlement_price: (args) =>
        args["override"] === "billable"
          ? {
              price: "12000",
              listPrice: "12000",
              covered: false,
              source: "none",
              warning: "expired",
              reason: "Overridden to billable",
              overridden: true,
            }
          : {
              price: "0",
              listPrice: "12000",
              covered: true,
              source: "contract",
              warning: "none",
              reason: "Included",
              overridden: false,
              coverageId: "cov-1",
              contractId: "k1",
            },
    });

    const contracts = createContracts({ transport: t });

    const included = await contracts
      .entitlementPrice({
        organizationId: "org-1",
        line: "labour",
        listPrice: money(12_000n, "EUR"),
      })
      .orThrow();

    const billable = await contracts
      .entitlementPrice({
        organizationId: "org-1",
        line: "labour",
        listPrice: money(12_000n, "EUR"),
        override: "billable",
      })
      .orThrow();

    expect(included).toEqual({
      price: money(0n, "EUR"),
      listPrice: money(12_000n, "EUR"),
      covered: true,
      source: "contract",
      warning: "none",
      reason: "Included",
      overridden: false,
      coverageId: "cov-1",
      contractId: "k1",
    });
    expect(billable).toMatchObject({ source: "none", overridden: true });
    expect(t.calls[0]?.[1]).toMatchObject({
      line: "labour",
      list_price: "12000",
      currency: "EUR",
      override: null,
    });
  });

  it("rejects a coverage or entitlement with an unknown enum value", async () => {
    const t = fieldsTransport({
      save_contract_coverage: () => ({ ...COVERAGE, status: "archived" }),
      resolve_entitlement: () => ({
        source: "contract",
        covered: true,
        warning: "maybe",
        reason: "x",
      }),
      entitlement_price: () => ({
        price: "0",
        listPrice: "1",
        source: "lease",
        warning: "none",
        reason: "x",
      }),
    });

    const contracts = createContracts({ transport: t });

    expect(
      (await contracts.saveCoverage({ organizationId: "org-1", input: {} })).ok,
    ).toBe(false);
    expect(
      (await contracts.resolveEntitlement({ organizationId: "org-1" })).ok,
    ).toBe(false);
    expect(
      (
        await contracts.entitlementPrice({
          organizationId: "org-1",
          line: "parts",
          listPrice: money(1n, "EUR"),
        })
      ).ok,
    ).toBe(false);
  });
});
