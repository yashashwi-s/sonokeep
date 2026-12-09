export interface ShortcutEntry {
  action: string;
  keys: string[];
}

export const KEYBOARD_SHORTCUTS: ShortcutEntry[] = [
  { action: "New Playlist", keys: ["⌘N"] },
  { action: "New Smart Playlist", keys: ["⌥⌘N"] },
  { action: "New Browser Window", keys: ["⇧⌘N"] },
  { action: "New Tab", keys: ["⌘T"] },
  { action: "Close Tab / Window", keys: ["⌘W"] },
  { action: "Find", keys: ["⌘F"] },
  { action: "Command Palette", keys: ["⌘K"] },
  { action: "Go to Current Track", keys: ["⌘L"] },
  { action: "Sidebar", keys: ["⌥⌘S"] },
  { action: "Column Browser", keys: ["⇧⌘B"] },
  { action: "Get Info", keys: ["⌘I"] },
  { action: "Inspector", keys: ["⌥⌘I"] },
  { action: "Tag Workbench", keys: ["⇧⌘T"] },
  { action: "Library Health", keys: ["⇧⌘H"] },
  { action: "Play / Pause", keys: ["Space", "⌥⌘P"] },
  { action: "Next / Previous Track", keys: ["⌘→", "⌘←"] },
  { action: "Rate Track", keys: ["⌘0..5"] },
  { action: "A-B Loop", keys: ["[", "]", "\\"] },
  { action: "Quick Look Preview", keys: ["⌘Y"] },
  { action: "Spectrogram", keys: ["⇧⌘Y"] },
  { action: "Digital Booklet", keys: ["⌥⌘B"] },
  { action: "Built-In Layouts (1 to 4)", keys: ["^⌘1", "^⌘4"] },
  { action: "Text Size", keys: ["⌘=", "⌘-"] },
  { action: "Help", keys: ["⌘?"] },
  { action: "Keyboard Shortcuts", keys: ["⌘/"] },
];
