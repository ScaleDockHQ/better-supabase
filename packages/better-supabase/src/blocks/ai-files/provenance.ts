import type { C2paReading } from "../dam/c2pa.ts";

/**
 * The IPTC digital source type of media a trained model made, which
 * `files.store` and `files.markGenerated` record for a generated file.
 */
export const TRAINED_ALGORITHMIC_MEDIA =
  "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia";

/** An IPTC digital source type URI, the vocabulary C2PA actions use. */
export const IPTC_SOURCE_TYPE: RegExp =
  /^http:\/\/cv\.iptc\.org\/newscodes\/digitalsourcetype\/[A-Za-z]+$/;

/** What `set_ai_file_provenance` takes from a C2PA reading. */
export interface AiFileProvenance {
  readonly aiGenerated: boolean;
  readonly digitalSourceType: string | undefined;
  readonly c2paStatus: C2paReading["status"];
}

/**
 * The provenance a reading supports. The source type comes only from a valid
 * manifest, since an invalid one is not attributable to its signer; an invalid
 * manifest that says the media was generated still marks it generated.
 */
export function provenanceOf(reading: C2paReading): AiFileProvenance {
  const sourceType = reading.actions
    .map((action) => action.digitalSourceType)
    .find(
      (type): type is string =>
        type !== undefined && IPTC_SOURCE_TYPE.test(type),
    );

  return {
    aiGenerated: reading.aiGenerated,
    digitalSourceType: sourceType,
    c2paStatus: reading.status,
  };
}
