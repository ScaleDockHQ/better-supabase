import type { CommandSpec } from "./command-spec.ts";

/** The `skills` commands of `COMMANDS`. */
export const SKILLS_SPEC: CommandSpec = {
  name: "skills",
  description:
    "Installs the Agent Skills that ship with this version of better-supabase",
  group: "setup",
  docs: "/docs/for-ai-agents",
  effects: [{ kind: "files" }],
  subcommands: [
    {
      name: "list",
      description:
        "Lists the skills that ship with this version and the version of each installed copy",
      docs: "/docs/for-ai-agents",
      effects: [],
    },
    {
      name: "install",
      description:
        "Copies the skills into each agent's skills folder and brings existing copies to this version, in the project or the home folder with --global",
      docs: "/docs/for-ai-agents",
      effects: [{ kind: "files" }],
    },
    {
      name: "steps",
      description:
        "Lists what an app has to change between two versions, one step per breaking release",
      docs: "/docs/for-ai-agents#upgrade-step-by-step",
      examples: [
        {
          command: "better-supabase skills steps --from 0.114.0",
          description:
            "Lists the steps from 0.114 to this version, with the file that explains each",
        },
      ],
      effects: [],
    },
  ],
};
