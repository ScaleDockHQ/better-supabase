import type { BlockSqlScope } from "../scope.ts";

import { recordGuard } from "../record-guard.ts";
import { fail, SERVICE_CALLER } from "../shared.ts";

/** The names `partyGuard` reads from the contacts block's names. */
interface PartyGuardNames {
  readonly scope: BlockSqlScope;
  readonly read: string;
}

/**
 * The guard after a lookup by id: a caller who can't read companies and people
 * in `tenant` gets `missing`, and one without `permission` gets
 * `PARTY_FORBIDDEN` with `message`.
 */
export function partyGuard(
  names: PartyGuardNames,
  tenant: string,
  missing: string,
  permission: string,
  message?: string,
): string {
  return recordGuard({
    scope: names.scope,
    tenant,
    read: names.read,
    write: permission,
    missing,
    forbidden:
      message === undefined
        ? fail("PARTY_FORBIDDEN", "not allowed to change companies and people")
        : fail("PARTY_FORBIDDEN", message),
    service: SERVICE_CALLER,
  });
}
