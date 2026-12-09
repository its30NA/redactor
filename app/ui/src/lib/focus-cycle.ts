/**
 * Tab inside an open sheet or dialog. Focus stays inside it, with one addition: the notices'
 * buttons (Toast.svelte), which sit above every sheet (F18). A notice can wait for a click (a scrub
 * that failed: 'Scrub now'), so the keyboard must reach it too (N2 of the Mac hand test).
 */

const FOCUSABLE =
  'button:not([disabled]), [href], input:not([disabled]), select, textarea, [tabindex]:not([tabindex="-1"])';

/** The notices' region: Toast.svelte marks it. */
export const NOTICES = '[data-notices]';

/** The open sheets' and dialogs' panels, the one on top last. */
const open: HTMLElement[] = [];

/** A sheet or dialog opened: Tab goes round its panel (and the notices) until the returned call. */
export function trapFocus(panel: HTMLElement): () => void {
  open.push(panel);
  return () => {
    const at = open.lastIndexOf(panel);
    if (at >= 0) open.splice(at, 1);
  };
}

/** The panel Tab goes round now, if a sheet or dialog is open. */
export const topPanel = (): HTMLElement | null => open.at(-1) ?? null;

/** What Tab can reach in `root`. Roving-tabindex groups (segmented controls) show only their checked item. */
function tabbable(root: Element | null): HTMLElement[] {
  if (!root) return [];
  return [...root.querySelectorAll<HTMLElement>(FOCUSABLE)].filter(
    (el) => el.tabIndex >= 0 && el.getClientRects().length > 0,
  );
}

/**
 * Tab or Shift+Tab while `panel` is the open sheet or dialog on top: the focus goes round its
 * controls and then the notices' buttons. Anything else, or a key already handled, is left alone.
 */
export function cycleTab(e: KeyboardEvent, panel: HTMLElement): void {
  if (e.key !== 'Tab' || e.defaultPrevented || topPanel() !== panel) return;
  const own = tabbable(panel);
  const notices = tabbable(document.querySelector(NOTICES));
  const ring = [...own, ...notices];
  if (!ring.length) return;
  const active = document.activeElement;
  const at = ring.indexOf(active as HTMLElement);
  let next: HTMLElement | undefined;
  if (at >= 0) {
    next = ring[(at + (e.shiftKey ? -1 : 1) + ring.length) % ring.length];
  } else if (active && active !== panel && panel.contains(active)) {
    // Inside, on something Tab skips (a segmented control's other item): the stop after or before it.
    const after = own.findIndex((el) => active.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
    const before = (after >= 0 ? after : own.length) - 1;
    next = e.shiftKey ? (before >= 0 ? own[before] : ring.at(-1)) : after >= 0 ? own[after] : ring[0];
  } else {
    // The panel itself, or nowhere (a notice that had the focus has gone): start at an end.
    next = e.shiftKey ? ring.at(-1) : ring[0];
  }
  e.preventDefault();
  next?.focus();
}
