import type { BlockSqlContext } from "../context.ts";

import { fail, SERVICE_CALLER } from "../shared.ts";

/**
 * The values the API roles may not write, as checks for the profile guard. A
 * reserved username, on an app's table, which has no username check of the
 * block's. An avatar path that is a URL or climbs out of its folder: it names a
 * Storage object, and an app that turns it into an image URL would load any
 * host for every viewer.
 */
export function valueChecks(
  ctx: BlockSqlContext,
  checked: {
    readonly reserved: string | undefined;
    readonly avatarPath: boolean;
  },
): string {
  const api = `current_user in ('authenticated', 'anon') and not (${SERVICE_CALLER})`;
  const checks: string[] = [];

  if (checked.reserved !== undefined) {
    const u = ctx.col("profiles", "username");

    checks.push(`
  if ${api} and new.${u} is distinct from old.${u}
    and lower(new.${u}) = any (${checked.reserved}) then
    ${fail("PROFILE_USERNAME_RESERVED", "This username is reserved", "22023")}
  end if;`);
  }

  if (checked.avatarPath) {
    const a = ctx.col("profiles", "avatarPath");

    checks.push(`
  if ${api} and new.${a} is distinct from old.${a}
    and (new.${a} ~ '^[a-zA-Z][a-zA-Z0-9+.-]*:' or new.${a} ~ '^[/\\\\]' or new.${a} ~ '(^|[/\\\\])\\.\\.([/\\\\]|$)') then
    ${fail("PROFILE_AVATAR_PATH_INVALID", "avatar_path is a Storage object path, not a URL", "22023")}
  end if;`);
  }

  return checks.join("");
}
