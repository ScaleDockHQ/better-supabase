/** The part of the page's `document` that visibility checks use. */
export interface PageDocument {
  readonly visibilityState: string;
  addEventListener(type: "visibilitychange", listener: () => void): void;
  removeEventListener(type: "visibilitychange", listener: () => void): void;
}

function isPageDocument(value: unknown): value is PageDocument {
  return (
    typeof value === "object" &&
    value !== null &&
    "addEventListener" in value &&
    "removeEventListener" in value &&
    "visibilityState" in value
  );
}

/**
 * The page's `document`, or `undefined` outside a browser. Typed without the
 * DOM lib, so projects that compile this source for Node or React Native still
 * type-check.
 */
export function pageDocument(): PageDocument | undefined {
  const scope: object = globalThis;
  const value = "document" in scope ? scope.document : undefined;

  return isPageDocument(value) ? value : undefined;
}
