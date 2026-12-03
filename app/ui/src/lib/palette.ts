/** What the command palette searches in a command. */
export interface Findable {
  label: string;
  /** Extra words that should find it. */
  hint?: string;
}

/** How well one typed word fits a command's name: lower is better. */
function fit(label: string, word: string): number {
  if (label.startsWith(word)) return 0;
  if (label.split(/[\s:]+/).some((part) => part.startsWith(word))) return 1;
  if (label.includes(word)) return 2;
  return 3; // only in the hint
}

/**
 * The commands whose name or hint holds every typed word, best first: a name that starts with the
 * word, then a name with a word that starts with it, then a name that holds it anywhere, then only
 * the hint. Equal matches keep the window's order. So 'scrub' and Return run 'Scrub the clipboard
 * now', not 'Paste and scrub' above it in the list (N1).
 */
export function matchCommands<T extends Findable>(commands: readonly T[], query: string): T[] {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length) return [...commands];
  const found: { command: T; at: number; score: number }[] = [];
  commands.forEach((command, at) => {
    const label = command.label.toLowerCase();
    const hay = `${label} ${command.hint?.toLowerCase() ?? ''}`;
    if (!words.every((w) => hay.includes(w))) return;
    found.push({ command, at, score: words.reduce((sum, w) => sum + fit(label, w), 0) });
  });
  return found.sort((a, b) => a.score - b.score || a.at - b.at).map((f) => f.command);
}
