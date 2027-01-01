/** The shape of one command in the manifest, and the effects most share. */

export type CommandGroup =
  | "setup"
  | "generate"
  | "local"
  | "inspect"
  | "maintain"
  | "account";

/** Services a command contacts over the network. */
type NetworkTarget = "supabase-api" | "github" | "cloud";

export type CommandEffect = (
  | { readonly kind: "files" }
  | { readonly kind: "database"; readonly access: "read" | "write" }
  | { readonly kind: "network"; readonly target: NetworkTarget }
  | { readonly kind: "process" }
  | { readonly kind: "stacks"; readonly access: "read" | "write" }
) & {
  /** The flag that turns the effect on, when the command doesn't always have it. */
  readonly when?: string;
};

export interface CommandExample {
  readonly command: string;
  readonly description: string;
}

export interface CommandSpec {
  readonly name: string;
  readonly description: string;
  /** Root help lists commands without a group under Other commands. */
  readonly group?: CommandGroup;
  /** Path under https://bettersupabase.com, with its anchor. */
  readonly docs?: string;
  readonly examples?: readonly CommandExample[];
  /**
   * What the command changes or contacts; unset for commands from outside the
   * manifest.
   */
  readonly effects?: readonly CommandEffect[];
  readonly subcommands?: readonly CommandSpec[];
}

export const FILES: CommandEffect = { kind: "files" };

export const READS_DATABASE: CommandEffect = {
  kind: "database",
  access: "read",
};

export const MANAGEMENT_API: CommandEffect = {
  kind: "network",
  target: "supabase-api",
  when: "--project-ref",
};
