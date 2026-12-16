/**
 * One release of an official validation artefact set (Schematron and code
 * lists).
 */
export interface EInvoiceArtefactSet {
  /** The release name, as its publisher writes it. */
  readonly version: string;
  /** Who publishes it. */
  readonly publisher: string;
  /** When it was published, `YYYY-MM-DD`. */
  readonly published: string;
  /** When networks start to enforce it, when the publisher says. */
  readonly mandatoryFrom?: string;
  /**
   * When the publisher's next set is due by its release rhythm (OpenPeppol and
   * the NPa publish each May and November, KoSIT at the end of January and
   * August). Doctor rule BS740 warns from this day until better-supabase pins a
   * newer set.
   */
  readonly nextDue: string;
  readonly url: string;
}

/**
 * The validation artefact sets `coreRulesValidator`'s rule texts and the access
 * point checks follow, also pinned in `SPEC_PINS` (`peppolBisArtefacts`,
 * `nlciusArtefacts`, `xrechnungArtefacts`). Bump them together when a new set
 * is published, and recheck `E_INVOICE_RULES` against its release notes.
 */
export const E_INVOICE_ARTEFACTS: {
  readonly peppolBis: EInvoiceArtefactSet;
  readonly nlcius: EInvoiceArtefactSet;
  readonly xrechnung: EInvoiceArtefactSet;
} = {
  peppolBis: {
    version: "3.0.22-hotfix",
    publisher: "OpenPeppol",
    published: "2026-10-28",
    nextDue: "2027-05-15",
    url: "https://docs.peppol.eu/poacc/billing/3.0/release-notes/",
  },
  nlcius: {
    version: "2026-05",
    publisher: "Nederlandse Peppol Autoriteit (NPa)",
    published: "2026-05-20",
    mandatoryFrom: "2026-08-17",
    nextDue: "2027-05-15",
    url: "https://github.com/peppolautoriteit-nl/validation",
  },
  xrechnung: {
    version: "2026-08-31",
    publisher: "KoSIT",
    published: "2026-09-02",
    nextDue: "2027-02-15",
    url: "https://github.com/itplr-kosit/validator-configuration-xrechnung",
  },
};
