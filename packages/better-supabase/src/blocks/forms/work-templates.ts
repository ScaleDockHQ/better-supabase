import type {
  FormDefinition,
  FormOption,
} from "../../core/contracts/form-definition.ts";

/** A ready-made form definition for field work, to publish as a form. */
export interface FormTemplate {
  /** A stable key, such as `fgas-leak-check`. */
  readonly slug: string;
  readonly title: string;
  readonly description: string;
  readonly definition: FormDefinition;
}

/**
 * A refrigerant's global warming potential: the CO2 equivalent of one kilogram.
 * These are the IPCC fourth assessment values the F-gas Regulation (EU)
 * 517/2014 lists in Annex IV; check the regulation in force for your
 * refrigerant, and pass your own `gwp` when it differs.
 */
export const REFRIGERANT_GWP: Readonly<Record<string, number>> = {
  R32: 675,
  R125: 3500,
  R134a: 1430,
  R404A: 3922,
  R407C: 1774,
  R410A: 2088,
  R290: 3,
  R600a: 3,
  R717: 0,
  R744: 1,
};

/**
 * The CO2 equivalent of a charge in tonnes, rounded to 0.001: `kg * gwp /
 * 1000`.
 */
export function co2Equivalent(chargeKg: number, gwp: number): number {
  if (!(chargeKg >= 0 && gwp >= 0)) {
    throw new RangeError("charge and GWP must be zero or more");
  }

  return Math.round(chargeKg * gwp) / 1000;
}

/**
 * How often an F-gas installation needs a leak check, in months, by its charge
 * in tonnes of CO2 equivalent (Regulation (EU) 517/2014, Article 4): under 5
 * tonnes none, 5 or more every 12 months, 50 or more every 6 months, 500 or
 * more every 3 months. A hermetically sealed system of 10 tonnes or less is
 * exempt; an installation with a leak detection system doubles the interval.
 * Returns `undefined` when no check is required.
 */
export function leakCheckIntervalMonths(
  co2Tonnes: number,
  options: {
    readonly hermetic?: boolean;
    readonly leakDetection?: boolean;
  } = {},
): number | undefined {
  if (co2Tonnes < 5 || (options.hermetic === true && co2Tonnes < 10)) {
    return undefined;
  }

  const months = co2Tonnes >= 500 ? 3 : co2Tonnes >= 50 ? 6 : 12;

  return options.leakDetection === true ? months * 2 : months;
}

/** Gives every field without a type the `text` type, so definitions stay short. */
function typed(definition: FormDefinition): FormDefinition {
  return {
    ...definition,
    steps: definition.steps.map((step) => ({
      ...step,
      fields: step.fields.map((field) => ({
        ...field,
        type: field.type ?? "text",
      })),
    })),
  };
}

const yesNo: readonly FormOption[] = [
  { value: "yes", label: "Yes" },
  { value: "no", label: "No" },
  { value: "na", label: "Not applicable" },
];

const refrigerants: readonly FormOption[] = [
  ...Object.keys(REFRIGERANT_GWP).map((value) => ({ value, label: value })),
  { value: "other", label: "Other" },
];

/** The F-gas leak check and refrigerant log of a cooling or heat pump system. */
export const FGAS_LEAK_CHECK: FormTemplate = {
  slug: "fgas-leak-check",
  title: "F-gas leak check",
  description:
    "Leak check and refrigerant log of a system with fluorinated gases: charge, GWP, CO2 equivalent, leaks found and gas added or recovered.",
  definition: typed({
    steps: [
      {
        key: "system",
        title: "System",
        fields: [
          { key: "location", label: "Location of the system", required: true },
          { key: "serialNumber", label: "Serial number of the system" },
          {
            key: "performedOn",
            label: "Date of the check",
            type: "date",
            required: true,
          },
          {
            key: "refrigerant",
            label: "Refrigerant",
            type: "option",
            options: refrigerants,
            required: true,
          },
          {
            key: "chargeKg",
            label: "Charge in kg",
            type: "number",
            min: 0,
            required: true,
          },
          {
            key: "gwp",
            label: "Global warming potential (GWP)",
            type: "number",
            min: 0,
            required: true,
            help: "Kilograms of CO2 per kilogram of refrigerant. See REFRIGERANT_GWP.",
          },
          {
            key: "co2EquivalentTonnes",
            label: "CO2 equivalent in tonnes",
            type: "number",
            min: 0,
            required: true,
            help: "Charge in kg times GWP, divided by 1000. Use co2Equivalent.",
          },
          {
            key: "hermetic",
            label: "Hermetically sealed system",
            type: "bool",
          },
          {
            key: "leakDetection",
            label: "Leak detection system fitted",
            type: "bool",
          },
        ],
      },
      {
        key: "check",
        title: "Check",
        fields: [
          {
            key: "leakFound",
            label: "Leak found",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "leakLocation",
            label: "Where the leak is",
            type: "textarea",
            required: true,
            showIf: { field: "leakFound", equals: "yes" },
          },
          {
            key: "leakRepairedOn",
            label: "Leak repaired on",
            type: "date",
            showIf: { field: "leakFound", equals: "yes" },
          },
          {
            key: "addedKg",
            label: "Refrigerant added in kg",
            type: "number",
            min: 0,
          },
          {
            key: "recoveredKg",
            label: "Refrigerant recovered in kg",
            type: "number",
            min: 0,
          },
          { key: "recoveredTo", label: "Recovered refrigerant handed to" },
          { key: "nextCheckOn", label: "Next leak check due", type: "date" },
        ],
      },
      {
        key: "technician",
        title: "Technician",
        fields: [
          {
            key: "technicianName",
            label: "Name of the certified technician",
            required: true,
          },
          {
            key: "certificateNumber",
            label: "Certificate number",
            required: true,
          },
          {
            key: "signed",
            label: "I performed this check",
            type: "consent",
            required: true,
          },
        ],
      },
    ],
  }),
};

/** The periodic safety check of a gas boiler. */
export const GASKETEL_INSPECTION: FormTemplate = {
  slug: "gasketel-inspection",
  title: "Gas boiler inspection",
  description:
    "Periodic inspection of a gas boiler: flue gas, safety devices, gas tightness and the verdict.",
  definition: typed({
    steps: [
      {
        key: "boiler",
        title: "Boiler",
        fields: [
          {
            key: "location",
            label: "Address of the installation",
            required: true,
          },
          { key: "make", label: "Make and type", required: true },
          { key: "serialNumber", label: "Serial number" },
          {
            key: "inspectedOn",
            label: "Date of the inspection",
            type: "date",
            required: true,
          },
        ],
      },
      {
        key: "checks",
        title: "Checks",
        fields: [
          {
            key: "gasTight",
            label: "Gas supply is tight",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "flueClear",
            label: "Flue and air supply are clear",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "safetyDevices",
            label: "Safety devices work",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "coPpm",
            label: "CO in the flue gas, ppm",
            type: "number",
            min: 0,
            required: true,
          },
          {
            key: "co2Percent",
            label: "CO2 in the flue gas, percent",
            type: "number",
            min: 0,
            max: 100,
          },
          { key: "remarks", label: "Remarks", type: "textarea" },
        ],
      },
      {
        key: "verdict",
        title: "Verdict",
        fields: [
          {
            key: "result",
            label: "Result",
            type: "option",
            required: true,
            options: [
              { value: "approved", label: "Approved" },
              {
                value: "approved_with_remarks",
                label: "Approved with remarks",
              },
              { value: "rejected", label: "Rejected, do not use" },
            ],
          },
          {
            key: "nextInspectionOn",
            label: "Next inspection due",
            type: "date",
          },
          { key: "inspector", label: "Inspector", required: true },
          {
            key: "signed",
            label: "I performed this inspection",
            type: "consent",
            required: true,
          },
        ],
      },
    ],
  }),
};

/** The site safety checklist a VCA-certified contractor keeps per job. */
export const VCA_SITE_CHECK: FormTemplate = {
  slug: "vca-site-check",
  title: "VCA site safety check",
  description:
    "Last-minute risk analysis and site safety checklist for a job: risks, protective equipment, permits and findings.",
  definition: typed({
    steps: [
      {
        key: "job",
        title: "Job",
        fields: [
          { key: "site", label: "Site and client", required: true },
          { key: "checkedOn", label: "Date", type: "date", required: true },
          { key: "supervisor", label: "Supervisor on site", required: true },
          {
            key: "riPresent",
            label: "Risk inventory and plan (RI&E, TRA) is on site",
            type: "option",
            options: yesNo,
            required: true,
          },
        ],
      },
      {
        key: "lmra",
        title: "Last minute risk analysis",
        fields: [
          {
            key: "hazardsKnown",
            label: "Hazards of today's work are known and discussed",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "workArea",
            label: "Work area is safe and marked off",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "ppeWorn",
            label: "Protective equipment is worn",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "permits",
            label:
              "Work permits are in place (hot work, confined space, heights)",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "emergencyKnown",
            label: "Emergency exits, first aid and assembly point are known",
            type: "option",
            options: yesNo,
            required: true,
          },
          {
            key: "stopWork",
            label: "Work was stopped for an unsafe situation",
            type: "bool",
          },
          {
            key: "stopWorkReason",
            label: "What was unsafe and what was done",
            type: "textarea",
            required: true,
            showIf: { field: "stopWork", equals: true },
          },
        ],
      },
      {
        key: "findings",
        title: "Findings",
        fields: [
          { key: "findings", label: "Findings and actions", type: "textarea" },
          {
            key: "signed",
            label: "I checked the site",
            type: "consent",
            required: true,
          },
        ],
      },
    ],
  }),
};

/** The attendance and topic record of a toolbox meeting. */
export const TOOLBOX_MEETING: FormTemplate = {
  slug: "toolbox-meeting",
  title: "Toolbox meeting",
  description:
    "Short safety meeting on site: topic, hazards discussed, who attended and what was agreed.",
  definition: typed({
    steps: [
      {
        key: "meeting",
        title: "Meeting",
        fields: [
          { key: "heldOn", label: "Date", type: "date", required: true },
          { key: "site", label: "Site or project", required: true },
          { key: "presenter", label: "Presented by", required: true },
          { key: "topic", label: "Topic", required: true },
          {
            key: "hazards",
            label: "Hazards and measures discussed",
            type: "textarea",
            required: true,
          },
          {
            key: "attendees",
            label: "Attendees",
            type: "textarea",
            required: true,
            help: "One name per line.",
          },
          {
            key: "attendeeCount",
            label: "Number of attendees",
            type: "integer",
            min: 1,
            required: true,
          },
          { key: "actions", label: "Agreements and actions", type: "textarea" },
          {
            key: "signed",
            label: "The attendees were present",
            type: "consent",
            required: true,
          },
        ],
      },
    ],
  }),
};

/** Every field work template. */
export const FIELD_FORM_TEMPLATES: readonly FormTemplate[] = [
  FGAS_LEAK_CHECK,
  GASKETEL_INSPECTION,
  VCA_SITE_CHECK,
  TOOLBOX_MEETING,
];
