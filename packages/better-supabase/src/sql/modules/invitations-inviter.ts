import type { BlockSqlContext } from "../context.ts";
import type { InviteTable } from "./invitations-tables.ts";

import { triggerGrant } from "../shared.ts";

/**
 * Revokes the open invitations of an inviter whose account is deleted. The
 * foreign key sets `invited_by` to null, and accepting re-checks only a named
 * inviter's authority, so the invitee would join without that check. With
 * `revokedAt` mapped to null the invitation expires instead. `""` when the
 * table has no inviter column.
 */
export function inviterRemovedSql(
  ctx: BlockSqlContext,
  t: InviteTable,
  name: "invitation" | "platform_invitation",
): string {
  if (!t.has("invitedBy")) {
    return "";
  }

  const c = (logical: string): string => t.col(logical);
  const fn = ctx.fn(`revoke_orphaned_${name}`);
  const trigger = ctx.trigger(`${name}_inviter_removed`);

  const open = ["acceptedAt", "declinedAt", "revokedAt"]
    .filter((logical) => t.has(logical))
    .map((logical) => ` and new.${c(logical)} is null`)
    .join("");

  const revoke = t.has("revokedAt")
    ? `new.${c("revokedAt")} := now();`
    : `new.${c("expiresAt")} := least(new.${c("expiresAt")}, now());`;

  return `
-- An open invitation whose inviter's account is deleted is revoked, so the
-- accept-time re-check of the inviter's authority is never skipped.
create or replace function ${fn}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.${c("invitedBy")} is not null and new.${c("invitedBy")} is null${open} then
    ${revoke}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${t.table};
create trigger ${trigger} before update of ${c("invitedBy")} on ${t.table}
  for each row execute function ${fn}();
`;
}
