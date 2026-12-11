import { describe, expect, it } from "vitest";

import {
  canonicalLocale,
  localeArg,
} from "../../../src/blocks/content/locale.ts";

describe("canonicalLocale", () => {
  it("canonicalizes a tag and refuses a malformed one", () => {
    expect(canonicalLocale("EN-us")).toBe("en-US");
    expect(canonicalLocale(" zh-hant-tw ")).toBe("zh-Hant-TW");
    expect(canonicalLocale("not a tag")).toBeUndefined();
    expect(localeArg("not a tag")).toBe("not a tag");
    expect(localeArg(undefined)).toBeNull();
  });
});
