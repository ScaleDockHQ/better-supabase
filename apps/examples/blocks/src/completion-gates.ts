import {
  completionGateHooks,
  createDispatch,
} from "better-supabase/blocks/dispatch";

type Transport = Parameters<typeof createDispatch>[0]["transport"];

/** What the app knows about a work order's type and evidence. */
export interface EvidenceSource {
  workTypeOf(id: string): Promise<string | undefined>;
  photosOf(id: string): Promise<number>;
  formsOf(id: string): Promise<readonly string[]>;
  signedOf(id: string): Promise<boolean>;
}

/**
 * A dispatch client that refuses `done` on a boiler service without its
 * evidence.
 */
export function gatedDispatch(transport: Transport, source: EvidenceSource) {
  return createDispatch({
    transport,
    tenant: "org-1",
    hooks: completionGateHooks({
      gates: {
        boiler_service: [
          { kind: "photo", min: 2 },
          { kind: "form", formKey: "gas-safety" },
          { kind: "signature" },
        ],
      },
      resolve: async (id) => ({
        workType: await source.workTypeOf(id),
        evidence: {
          photos: await source.photosOf(id),
          forms: await source.formsOf(id),
          signed: await source.signedOf(id),
        },
      }),
    }),
  });
}
