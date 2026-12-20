import type { BlockSqlContext } from "../context.ts";
import type { InviteTable } from "./invitations-tables.ts";

import { triggerGrant } from "../shared.ts";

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
    .map((logical) => `new.${c(logical)} is null`)
    .join(" and ");

  const revoke = t.has("revokedAt")
    ? `new.${c("revokedAt")} := now();`
    : `new.${c("expiresAt")} := least(new.${c("expiresAt")}, now());`;

  return `
create or replace function ${fn}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if ${open} then
    ${revoke}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${t.table};
create trigger ${trigger} before update of ${c("invitedBy")} on ${t.table}
  for each row when (old.${c("invitedBy")} is not null and new.${c("invitedBy")} is null)
  execute function ${fn}();
`;
}
