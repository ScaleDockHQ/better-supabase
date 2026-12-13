import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.organizations.options`. */
export type OrganizationsSqlOptions = {
  readonly assignmentGuard?: string;
  /**
   * The columns your schema files add to the organizations table, which are
   * attributes by default. Columns listed here stay out of
   * `create_organization`, `update_organization` and `list_my_organizations`.
   */
  readonly attributesExclude?: readonly string[];
  readonly attributes?: readonly string[];
  readonly deleteMode?: string;
  readonly formerOwnerRole?: string;
  /**
   * Keys `create_organization` and `update_organization` accept in `attrs`
   * without a column, for a `before_organization_*` hook that reads them. Any
   * other key that is not an attribute column fails with
   * `ORGANIZATION_ATTRIBUTE_UNKNOWN`.
   */
  readonly hookAttributes?: readonly string[];
  readonly ownerInvariant?: boolean;
  readonly ownerRole?: string;
  readonly reservedSlugs?: readonly string[];
  readonly slugCitext?: boolean;
  readonly slugMaxLength?: number;
  readonly slugMinLength?: number;
  readonly slugPattern?: string;
  /**
   * The permission key that lets a caller ask `sole_owned_organizations` about
   * another member, such as `person.update` for offboarding run by HR. Default:
   * the remove-members key (`permissions.removeMember`).
   */
  readonly soleOwnedPermission?: string;
  readonly transferOwnershipRoles?: readonly string[];
  readonly transferOwnershipSignedInWithin?: string;
};

export const organizationsSqlOptions: BlockOptionsSchema<OrganizationsSqlOptions> =
  blockOptions<OrganizationsSqlOptions>({
    assignmentGuard: option.string({ default: "module" }),
    attributes: option.strings({ default: [] }),
    attributesExclude: option.strings({ default: [] }),
    deleteMode: option.string({ default: "hard" }),
    formerOwnerRole: option.string({ default: "admin" }),
    hookAttributes: option.strings({ default: [] }),
    ownerInvariant: option.boolean({ default: true }),
    ownerRole: option.string({ default: "owner" }),
    reservedSlugs: option.strings({ default: [] }),
    slugCitext: option.boolean({ default: false }),
    slugMaxLength: option.number({ default: 48 }),
    slugMinLength: option.number({ default: 2 }),
    slugPattern: option.string(),
    soleOwnedPermission: option.string(),
    transferOwnershipRoles: option.strings({ default: [] }),
    transferOwnershipSignedInWithin: option.string(),
  });

/**
 * `platformRoles`: the platform roles a provider keeps outside the tenant,
 * which an invitation can grant.
 */
export interface PlatformRolesOption {
  /** `schema.table` of the platform role grants. */
  readonly table: string;
  /** The user column. */
  readonly user: string;
  /** The role column. */
  readonly role: string;
  /** Where the role name lives when `role` holds an id. */
  readonly through?: {
    readonly table: string;
    readonly id: string;
    readonly column: string;
    /** A condition on the roles row `{row}`. */
    readonly where?: string;
  };
  /** A SQL template that holds when the caller may grant `{role}`. */
  readonly canAssign?: string;
  /** The same check for another user, `{user}`. */
  readonly canAssignFor?: string;
}

/** `blocks.invitations.options`. */
export type InvitationsSqlOptions = {
  readonly maxValidFor?: string;
  readonly platformRoles?: PlatformRolesOption;
  readonly prefill?: boolean;
  readonly previewColumns?: readonly string[];
  readonly requireConfirmedEmail?: boolean;
  readonly tokenBytes?: number;
  readonly tokenStorage?: string;
  readonly validFor?: string;
  /** The role `create_invitation` and `invite_member` use when none is named. */
  readonly defaultRole?: string;
  /** Extra roles and teams an invitation grants on accept. */
  readonly onAccept?: { readonly roles?: boolean; readonly teams?: boolean };
};

export const invitationsSqlOptions: BlockOptionsSchema<InvitationsSqlOptions> =
  blockOptions<InvitationsSqlOptions>({
    maxValidFor: option.string({ default: "30 days" }),
    platformRoles: option.unknown<PlatformRolesOption>(),
    prefill: option.boolean({ default: false }),
    previewColumns: option.strings({ default: ["name"] }),
    requireConfirmedEmail: option.boolean({ default: true }),
    tokenBytes: option.number({ default: 24 }),
    tokenStorage: option.string({ default: "sha256" }),
    validFor: option.string({ default: "7 days" }),
    defaultRole: option.string({ default: "member" }),
    onAccept: option.unknown<{
      readonly roles?: boolean;
      readonly teams?: boolean;
    }>(),
  });
