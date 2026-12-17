/**
 * Trading lifecycle preset for a mapped assets table (B11).
 *
 * Returns `initial`, `transitions` and `actions` (`prepare`, `list`, `reserve`,
 * `release`, `sell`) for `blocks["state-machine"].options.machines.asset`.
 * `reserve` places an H1 hold of kind `sale` when holds are enabled.
 */
export interface TradingLifecyclePreset {
  readonly initial: string;
  readonly transitions: Readonly<Record<string, readonly string[]>>;
  readonly actions: Readonly<
    Record<
      string,
      {
        readonly from: readonly string[];
        readonly to: string;
        readonly label: string;
        readonly permission: string;
      }
    >
  >;
}

export interface TradingLifecycleOptions {
  /** Override the default status names (`intake`, `preparing`, `listed`, `reserved`, `sold`). */
  readonly statuses?: {
    readonly intake?: string;
    readonly preparing?: string;
    readonly listed?: string;
    readonly reserved?: string;
    readonly sold?: string;
  };
  /** Permission key required for trading transitions (default `"assets.assign"`). */
  readonly permission?: string;
}

/**
 * Returns the trading lifecycle state machine preset for `asset` records.
 */
export function tradingLifecycle(
  options: TradingLifecycleOptions = {},
): TradingLifecyclePreset {
  const intake = options.statuses?.intake ?? "intake";
  const preparing = options.statuses?.preparing ?? "preparing";
  const listed = options.statuses?.listed ?? "listed";
  const reserved = options.statuses?.reserved ?? "reserved";
  const sold = options.statuses?.sold ?? "sold";
  const permission = options.permission ?? "assets.assign";

  return {
    initial: intake,
    transitions: {
      [intake]: [preparing, listed],
      [preparing]: [listed],
      [listed]: [reserved, sold],
      [reserved]: [listed, sold],
      [sold]: [],
    },
    actions: {
      prepare: {
        from: [intake],
        to: preparing,
        label: "Prepare",
        permission,
      },
      list: {
        from: [intake, preparing],
        to: listed,
        label: "List for sale",
        permission,
      },
      reserve: {
        from: [listed],
        to: reserved,
        label: "Reserve",
        permission,
      },
      release: {
        from: [reserved],
        to: listed,
        label: "Release reservation",
        permission,
      },
      sell: {
        from: [listed, reserved],
        to: sold,
        label: "Mark sold",
        permission,
      },
    },
  };
}
