import type { AuthFn } from "eve/channels/auth";

import { httpBasic, localDev } from "eve/channels/auth";
import { eveChannel } from "eve/channels/eve";

const dev = localDev();
const basic = httpBasic({
  username: "eve-world",
  password: "eve-world-password",
});

// The subscription test sets EVE_WORLD_TENANT. Other suites leave it unset,
// and then this returns the resolver's result unchanged.
const withTenant =
  (auth: AuthFn): AuthFn =>
  async (request) => {
    const resolved = await auth(request);
    const tenant = process.env["EVE_WORLD_TENANT"];

    if (
      resolved === null ||
      resolved === undefined ||
      typeof resolved !== "object" ||
      tenant === undefined ||
      tenant === ""
    ) {
      return resolved;
    }

    return {
      ...resolved,
      attributes: { ...resolved.attributes, tenantId: tenant },
    };
  };

// `eve dev` accepts the local developer; a built server (`eve start`) needs the basic credential.
export default eveChannel({ auth: [withTenant(dev), withTenant(basic)] });
