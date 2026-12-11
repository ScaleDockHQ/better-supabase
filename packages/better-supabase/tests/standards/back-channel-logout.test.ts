import { describe, expect, it } from "vitest";

import {
  BACK_CHANNEL_LOGOUT_EVENT,
  LOGOUT_TOKEN_TYP,
} from "../../src/blocks/security-events/back-channel-logout.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`OpenID Connect Back-Channel Logout ${SPEC_PINS.backChannelLogout}`, () => {
  it("names the logout event and token type (2.4)", () => {
    expect(BACK_CHANNEL_LOGOUT_EVENT).toBe(
      "http://schemas.openid.net/event/backchannel-logout",
    );
    expect(LOGOUT_TOKEN_TYP).toBe("logout+jwt");
  });
});
