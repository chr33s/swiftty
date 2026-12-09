/**
 * Swiftty Terminal Embedded Automation Engine API
 */

export interface Color {
  red: number;    // 0.0 - 1.0
  green: number;  // 0.0 - 1.0
  blue: number;   // 0.0 - 1.0
  alpha?: number; // 0.0 - 1.0 (defaults to 1.0)
}

export interface StatusItemRenderResult {
  text: string;
  color?: string | Color;
  backgroundColor?: string | Color;
}

export interface StatusItemOptions {
  /** Screen alignment: "left" or "right" */
  align: "left" | "right";
  /** Optional polling interval in seconds. If omitted, only renders on manual refresh. */
  refreshInterval?: number;
  /** Function returning content to render in the status line */
  render: () => StatusItemRenderResult | string;
}

export interface StreamFilter {
  /**
   * Registers a filter on stdout byte chunks received from the PTY.
   * Return a modified string to alter the terminal buffer, or null/undefined to pass unchanged.
   */
  onStdout(callback: (chunk: string) => string | null | void): void;

  /**
   * Registers a filter on stdin byte chunks sent from the keyboard/input to the PTY.
   */
  onStdin(callback: (chunk: string) => string | null | void): void;
}

export interface UIController {
  /** Set dock badge text or emoji (empty string clears badge) */
  setBadge(badge: string): void;

  /** Set the active tab title icon or text */
  setTabIcon(icon: string): void;

  /**
   * Pick the source pane's program icon by name from Swiftty's built-in
   * set ("git", "claude", "python", "terminal", ...); an empty string or
   * an unknown name returns it to automatic detection.
   */
  setPaneIcon(name: string): void;

  /** Display a native macOS system notification */
  notify(title: string, message: string): void;

  /** Register an item in the terminal status bar */
  registerStatusItem(id: string, options: StatusItemOptions): void;

  /** Force a re-render of an existing status bar item */
  refreshStatusItem(id: string): void;
}

/** Workspace actions, named as in `keybindings` (README "Workspace actions"). */
export type WorkspaceAction =
  | "new_tab" | "close_tab" | "next_tab" | "previous_tab"
  | "split_right" | "split_down" | "close_pane" | "zoom_pane"
  | "float_pane" | "dock_pane"
  | "focus_left" | "focus_right" | "focus_up" | "focus_down"
  | "resize_left" | "resize_right" | "resize_up" | "resize_down";

export interface LayerBounds { x: number; y: number; w: number; h: number; }

export interface PaneController {
  readonly id: string;

  /** Write raw text or ANSI sequences directly to this pane's PTY */
  write(text: string): void;

  /**
   * Perform a workspace action on this pane, by the name key bindings use.
   * Splits return the new pane.
   */
  action(name: "split_right" | "split_down"): PaneController;
  /** Lift this pane into a floating layer; bounds are fractions of the tab, origin top left. */
  action(name: "float_pane", options?: {bounds?: LayerBounds}): void;
  /**
   * Put this pane back into the tiled tree beside `beside` (default: the
   * first tiled pane), splitting `right` (default) or `down`.
   */
  action(name: "dock_pane", options?: {beside?: string; direction?: "right" | "down"}): void;
  action(name: WorkspaceAction): void;
}

/** Validated OSC 7501 record. Empty id denotes the pane's root record. */
export interface ProgramStatus {
  id: string;
  state: "idle" | "working" | "done" | "blocked" | "error";
  kind?: "permission" | "question" | "auth";
  progress?: number;
  app?: string;
  /** Plain program-supplied text; never interpret as code or markup. */
  title?: string;
  message?: string;
  /** Decimal UInt64, represented as a string without numeric precision loss. */
  revision: string;
}

export interface StatusChangeSource {
  paneId: string;
  /** Changes on terminal reset; record ids are scoped to this epoch. */
  terminalEpoch: string;
}

export type ProgramStatusChange = StatusChangeSource & (
  | { type: "report"; record: ProgramStatus }
  | { type: "removed"; ids: string[] }
  | { type: "reset" }
  | { type: "sync"; records: ProgramStatus[] }
);

/** OSC 9;4 progress. `removed` clears it; `percent` is 0–100 when given. */
export interface ProgressReport {
  state: "removed" | "set" | "error" | "indeterminate" | "paused";
  percent?: number;
}

export interface WorkspaceEvent { workspaceId: string; }
export interface NamedWorkspaceEvent extends WorkspaceEvent { name: string; }
export interface LayoutEvent extends WorkspaceEvent {
  /** Decimal UInt64 layout revision. */
  revision: string;
}
export interface TabEvent extends WorkspaceEvent { tabId: string; }
export interface NamedTabEvent extends TabEvent { name: string; }
export interface PaneEvent extends TabEvent { paneId: string; }
export type AttachmentRole = "controller" | "observer";
export interface AttachmentEvent extends WorkspaceEvent {
  clientId: string;
  role: AttachmentRole;
}
export interface ProcessInfo {
  pid: number;
  name: string;
  /** Only the foreground process reports its working directory. */
  cwd?: string;
}
export interface ForegroundProcessChange {
  /** Decimal UInt64; increases with each change in this pane. */
  generation: string;
  /** Null when the pane has no readable foreground process group. */
  foreground: ProcessInfo | null;
  /** The foreground process's parents, up to the pane's own program. */
  ancestors: ProcessInfo[];
}
export interface ClientState extends ClientConnection {
  /** The client's current attachment; null when it holds none. */
  workspaceId: string | null;
  role: AttachmentRole | null;
}
export interface RoamingConnectionChange {
  sessionId: string;
  workspaceId: string;
  /** `detached` is a lost connection; `attached` is one restored. */
  state: "reserved" | "attached" | "detached" | "exited" | "terminated";
}
export interface ClientConnection {
  clientId: string;
  frontend: "terminal" | "native" | "control";
  build: string;
  /** Bridged from the roaming transport rather than local XPC. */
  remote: boolean;
}

export interface LifecycleHooks {
  /**
   * Validated OSC 7501 status changes, including clear, eviction and reset.
   * Callbacks run with currentPane bound to the source pane. A sync event
   * replaces the entire cached status set after journal overflow.
   */
  onStatusChanged(callback: (change: ProgramStatusChange) => void): void;

  /** Triggered when OSC 133 command completion marker is encountered */
  onCommandFinished(callback: (command: string, exitCode: number) => void): void;

  /** Triggered when the current working directory changes via OSC 7 */
  onDirectoryChanged(callback: (newPath: string) => void): void;

  // Pane events: currentPane is the source pane.

  /** The pane's title changed (OSC 0/2), as sanitized for display. */
  onTitleChanged(callback: (title: string) => void): void;

  /** The pane rang the bell (BEL). */
  onBell(callback: () => void): void;

  /** The program asked for a desktop notification (OSC 9 / OSC 777;notify). */
  onNotification(callback: (title: string, body: string) => void): void;

  /** The program reported progress (OSC 9;4). */
  onProgressChanged(callback: (progress: ProgressReport) => void): void;

  /**
   * The pane's program exited. `exitCode` is 128 + signal when a signal
   * ended it, and -1 when the status was not collected.
   */
  onProcessExited(callback: (exitCode: number) => void): void;

  /** The pane's foreground process changed (checked at most every 250 ms). */
  onForegroundProcessChanged(callback: (change: ForegroundProcessChange) => void): void;

  /** The frontend completed a program's clipboard write (kitty OSC 5522). */
  onClipboardWritten(callback: (text: string) => void): void;

  // Workspace events. Existing workspaces are reported as created once,
  // after config.js loads. A paneCreated callback has currentPane bound to it.

  onWorkspaceCreated(callback: (event: NamedWorkspaceEvent) => void): void;
  onWorkspaceClosed(callback: (event: WorkspaceEvent) => void): void;
  onWorkspaceRenamed(callback: (event: NamedWorkspaceEvent) => void): void;
  /** Any layout change: tabs, splits, zoom, focus or exit. */
  onLayoutChanged(callback: (event: LayoutEvent) => void): void;
  onTabCreated(callback: (event: NamedTabEvent) => void): void;
  onTabClosed(callback: (event: TabEvent) => void): void;
  onTabRenamed(callback: (event: NamedTabEvent) => void): void;
  onActiveTabChanged(callback: (event: TabEvent) => void): void;
  onPaneCreated(callback: (event: PaneEvent) => void): void;
  onPaneClosed(callback: (event: PaneEvent) => void): void;
  /** A client took the lease (controller) or began observing a workspace. */
  onClientAttached(callback: (event: AttachmentEvent & { frontend: string }) => void): void;
  onClientDetached(callback: (event: AttachmentEvent) => void): void;
  /** A roaming device's connection to its session was lost or restored. */
  onClientConnectionChanged(callback: (change: RoamingConnectionChange) => void): void;

  // Service events.

  /** A client completed its handshake with the service. */
  onClientConnected(callback: (client: ClientConnection) => void): void;
  onClientDisconnected(callback: (client: { clientId: string }) => void): void;
  /** A connected client's attachment (workspace or role) changed. */
  onClientChanged(callback: (client: ClientState) => void): void;
  /** Whether the service accepts new workspaces, tabs and panes. */
  onAdmissionChanged(callback: (change: { accepting: boolean; reason: "update" | "migration" | null }) => void): void;
  /** The settings file's contents changed on disk (polled every 2 s). */
  onConfigurationChanged(callback: (change: { generation: string; hash: string; path: string }) => void): void;
  /** Swiftty Macs advertising Connect a Device on the local network. */
  onHostsChanged(callback: (change: { hosts: { name: string }[]; hash: string }) => void): void;
  /** Tailscale's tunnel came up, went down, or changed address. */
  onTailscaleStatusChanged(callback: (status: { running: boolean; addresses: string[] }) => void): void;

  /**
   * Register the handler a config.jsonc key binding runs with the action
   * `js:<name>` (for example `{"trigger": "cmd+shift+e", "action": "js:split-below"}`).
   * Names are 1-128 letters, digits, `_`, `-` or `.`; registering a name again
   * replaces its handler. `currentPane` is the pane the key was pressed in.
   */
  registerKeybinding(name: string, callback: () => void): void;
}

/** JSON values parsed as data, never evaluated as JavaScript. */
export type JSONValue = null | boolean | number | string | JSONValue[] | { [key: string]: JSONValue };

export interface JSONCReader {
  /** Parse comments and trailing commas. SyntaxError includes original line/byte column. */
  parse(text: string): JSONValue;
  /**
   * Read a UTF-8 JSONC file (up to 1 MiB). Relative paths resolve beside config.js;
   * absolute paths and ~ are supported. Reads are synchronous: load settings at startup.
   * Uses JavaScript number precision, just like JSON.parse. No terminal schema is applied.
   */
  read(path: string): JSONValue;
}

// BEGIN SETTINGS (generated from schema.json by Scripts/generate-settings-types.py)
/** Settings for `swiftty.configure`: config.jsonc's keys (schema.json). */
export interface Settings {
  font?: {
    family?: string;
    size?: number;
    /** Cell height multiplier. */
    line_height?: number;
    /** Cell width multiplier. */
    cell_width?: number;
    /** Family for the bold face; omitted derives it from family. */
    family_bold?: string;
    /** Family for the italic face; omitted derives it from family. */
    family_italic?: string;
    /** Family for the bold-italic face; omitted derives it from family. */
    family_bold_italic?: string;
    /** The regular face by style name (it cannot be disabled). */
    style?: string;
    /** The bold face: A face of the family by style name ("default" is the family's own); false uses the regular face instead. */
    style_bold?: string | boolean;
    /** The italic face: A face of the family by style name ("default" is the family's own); false uses the regular face instead. */
    style_italic?: string | boolean;
    /** The bold-italic face: A face of the family by style name ("default" is the family's own); false uses the regular face instead. */
    style_bold_italic?: string | boolean;
    /** OpenType feature settings: a four-character tag, optionally prefixed by + or - or followed by =on, =off or =N. The last setting of a tag wins. */
    features?: string[];
    /** Variable-font axis values by four-character tag. */
    variations?: { [key: string]: number };
    /** Synthesize a bold face the family lacks. */
    synthetic_bold?: boolean;
    /** Synthesize a italic face the family lacks. */
    synthetic_italic?: boolean;
    /** Synthesize a bold-italic face the family lacks. */
    synthetic_bold_italic?: boolean;
  };
  window?: {
    opacity?: number;
    blur?: boolean;
    padding?: number;
    /** Initial window content dimension in points. */
    width?: number | null;
    /** Initial window content dimension in points. */
    height?: number | null;
    /** Where workspace tabs show: in the toolbar (top) or a sidebar (left). */
    tabs?: "top" | "left";
  };
  terminal?: {
    /** Executable path; null uses the default login shell. */
    shell?: string | null;
    /** Maximum history rows; the existing byte budget also applies. */
    scrollback_limit?: number;
    /** Kitty graphics image bytes per screen; null uses the platform default (320 MB on macOS, 128 MB on iOS and iPadOS) and 0 disables images. */
    image_storage_limit?: number | null;
    /** Roaming images on cellular and other expensive paths; null uses reduced. Low Data Mode always uses reduced images. */
    images_on_cellular?: "full" | "reduced" | "off" | null;
    /** Shell for new sessions; null retains the existing command or terminal.shell route. */
    preferred_shell?: "system" | "bash" | "zsh" | "swsh" | "custom" | null;
    /** Saved launch settings. Arguments are passed literally; login and interactive flags are explicit. */
    shell_profiles?: {
      system?: {
        arguments?: string[];
        environment?: { [key: string]: string };
        working_directory?: string;
      };
      bash?: {
        executable?: string;
        arguments?: string[];
        environment?: { [key: string]: string };
        working_directory?: string;
      };
      zsh?: {
        executable?: string;
        arguments?: string[];
        environment?: { [key: string]: string };
        working_directory?: string;
      };
      swsh?: {
        executable?: string;
        arguments?: string[];
        environment?: { [key: string]: string };
        working_directory?: string;
      };
      custom?: {
        executable: string;
        arguments?: string[];
        environment?: { [key: string]: string };
        working_directory?: string;
      };
    };
    /** History byte budget per screen; 0 disables history. SwiftMux panes use the service's own limits. */
    scrollback_limit_bytes?: number;
    /** Compress idle history where supported. */
    scrollback_compression?: boolean;
    /** Directory of new workspaces: an absolute or ~/ path, home, or inherit (the launching process's). Omitted: home for the app. */
    working_directory?: string;
    /** Answer DECRQCRA rectangle checksum requests. Off by default: a program could read the screen back one cell at a time. */
    rectangle_checksum_report?: boolean;
  };
  keybindings?: ({
    trigger: string;
    /** A terminal action (copy_to_clipboard, increase_font_size:N, scroll_page_lines:N, jump_to_prompt:N, start_search, clear_screen, reset, text:…, csi:…, esc:…, ignore, unbind, …) or a workspace action: new_tab, close_tab, next_tab, previous_tab, split_right, split_down, close_pane, zoom_pane, float_pane, dock_pane, focus_left, focus_right, focus_up, focus_down, resize_left, resize_right, resize_up, resize_down; or js:NAME, the handler config.js registers with swiftty.events.registerKeybinding(NAME, callback). */
    action: string;
  })[];
  /** Theme name or light:A,dark:B selection. */
  theme?: string | null;
  copy_on_select?: boolean;
  /** The swmux terminal frontend. Keys after the prefix come from the workspace action table. */
  multiplexer?: {
    /** The prefix key, C-<letter>. */
    prefix?: string;
    /** How long a lone ESC waits for the rest of a key sequence. */
    escape_delay_ms?: number;
    /** Keep a pane's final screen after its process exits. */
    remain_on_exit?: boolean;
    /** History rows swmux writes into a guest host's own scrollback (VS Code, Zed) when output outruns the screen or a terminal reattaches. */
    guest_scrollback_rows?: number;
    /** End a workspace swmux open created once nothing has been attached to it for this many hours. Unset never ends one. */
    guest_detached_ttl_hours?: number;
  };
  /** Ordinary SSH recovery and transport options of the direct (Remote Hosts) client. */
  connection?: {
    /** Open a new shell automatically after an ordinary SSH connection drops. */
    auto_reconnect?: boolean;
    attempts_per_burst?: number;
    /** Probe the connection while a shell is shown. */
    health_checks?: boolean;
    /** Seconds between health checks. */
    probe_interval?: number;
    /** TCP keepalive on every SSH connection. */
    keep_alive?: boolean;
    force_ipv4?: boolean;
  };
  /** Updates from GitHub Releases (Developer ID macOS app). Off by default; Check for Updates… works either way. */
  updates?: {
    /** Check for a newer release in the background, about once a day. */
    check?: boolean;
    /** Download, verify and stage updates automatically; they install on the next relaunch. Requires check. */
    install?: boolean;
    /** stable: published releases; preview: prereleases too. */
    channel?: "stable" | "preview";
  };
  mouse_hide_while_typing?: boolean;
  /** Lines scrolled per mouse-wheel notch. Trackpad scrolling is unaffected, and apps that report the mouse get one wheel event per notch. */
  mouse_scroll_multiplier?: number;
  cursor_style?: null | "block" | "bar" | "underline" | "block_hollow";
  cursor_style_blink?: boolean | null;
  cursor_opacity?: number;
  /** Option-click (macOS) or tap (iOS) moves the shell's cursor on the prompt line. */
  cursor_click_to_move?: boolean;
  /** Detect URLs in terminal text so they can be opened. */
  link_url?: boolean;
  /** Colors over the theme's, with a theme file's keys. */
  colors?: {
    /** #rrggbb, rrggbb, #rgb or a basic color name (black, white, red, green, blue, yellow, cyan, magenta, gray). */
    foreground?: string;
    /** #rrggbb, rrggbb, #rgb or a basic color name (black, white, red, green, blue, yellow, cyan, magenta, gray). */
    background?: string;
    /** #rrggbb, rrggbb, #rgb or a basic color name (black, white, red, green, blue, yellow, cyan, magenta, gray). */
    cursor?: string;
    /** #rrggbb, rrggbb, #rgb or a basic color name (black, white, red, green, blue, yellow, cyan, magenta, gray). */
    cursor_text?: string;
    /** #rrggbb, rrggbb, #rgb or a basic color name (black, white, red, green, blue, yellow, cyan, magenta, gray). */
    selection_foreground?: string;
    /** #rrggbb, rrggbb, #rgb or a basic color name (black, white, red, green, blue, yellow, cyan, magenta, gray). */
    selection_background?: string;
    /** Indexed colors by number, "0" through "255". */
    palette?: { [key: string]: string };
  };
  /** WCAG contrast ratio text keeps against its background; 1 leaves colors as programs set them. */
  minimum_contrast?: number;
  /** Metal post-processing shader source file (an absolute or ~/ path). */
  custom_shader?: string;
  /** Remote (RST/1) clients of the durable SwiftMux gateway, which reads this at launch: restart it after a change. Present enables roaming. Keys and certificates stay in the state directory. */
  roaming?: {
    /** Local address the QUIC/UDP listener binds: 0.0.0.0, a LAN or VPN address. */
    bind_address: string;
    /** UDP port. */
    port?: number;
    /** Host name or address clients connect to, placed in their grants. A literal address avoids .local names some networks resolve poorly. */
    advertised_host: string;
    /** Owner-only directory for the control socket and host keys; relative paths resolve against this file's directory. Omitted: ~/Library/Application Support/SwiftMux/roaming. */
    state_directory?: string;
  };
}
// END SETTINGS

export interface SwifttyContext {
  /**
   * Supply the terminal's settings from this script instead of config.jsonc
   * (the same keys, checked the same way). The last call wins. Every
   * Swiftty process runs config.js for its settings, so compute them at the
   * top level, not in callbacks, and do not vary them by `env`. When the
   * script never calls this, fails, or configures invalid settings,
   * config.jsonc is used. Layer over it with
   * `swiftty.configure({...swiftty.jsonc.read("config.jsonc"), ...})`.
   */
  configure(settings: Settings): void;
  /** Shared JSONC parser for automation settings. */
  readonly jsonc: JSONCReader;
  /** Headless stream manipulation (Data Plane) */
  readonly filter: StreamFilter;
  /** AppKit UI manipulation (Control Plane) */
  readonly ui: UIController;
  readonly currentPane: PaneController;
  /** `currentPane.action(...)`. */
  action: PaneController["action"];
  /** Shell lifecycle and hotkey hooks */
  readonly events: LifecycleHooks;
  /** Read environment variables passed from the terminal process */
  env(key: string, defaultValue?: string): string;
}

/** Root Swiftty API instance exposed into the global JavaScript environment */
declare global {
  const swiftty: SwifttyContext;
}
