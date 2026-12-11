import { defineBlockList } from "@/lib/block-list-url";

/** `/settings/flags?q=state=&sort=&after=`. */
export const flagList = defineBlockList({
  facets: ["state"],
  sorts: ["newest", "oldest"],
  defaultSort: "newest",
  pageSize: 25,
});

/** One row as the overview and the list route send it. */
export interface FlagRow {
  readonly id: string;
  readonly key: string;
  readonly description: string | null;
  readonly defaultVariant: string;
  /** The rollout share in basis points, 10000 is 100 percent. */
  readonly rolloutBps: number | null;
  readonly state: "on" | "off" | "archived";
  readonly createdAt: string;
}
