/** Toast queue. Components call `toasts.show(...)`; `<Toaster>` renders the queue. */

export type ToastTone = 'success' | 'info' | 'warning' | 'error';

export interface ToastInput {
  tone?: ToastTone;
  title: string;
  detail?: string;
  /** ms before it leaves on its own; 0 keeps it until dismissed. */
  duration?: number;
  /** A button on the toast; clicking it runs `run` and closes the toast (`toasts.act`). */
  action?: ToastAction;
}

export interface ToastAction {
  label: string;
  run: () => void;
}

export interface ToastItem extends Required<Omit<ToastInput, 'detail' | 'action'>> {
  id: number;
  detail?: string;
  action?: ToastAction;
}

const MAX_VISIBLE = 3;
/** A toast that was held lingers at least this long once let go, so it does not vanish at once. */
const MIN_LEFT_MS = 1000;

/** Why a toast is held: the pointer is over it, or the focus is in it. */
export type Hold = 'pointer' | 'focus';

class Toasts {
  items = $state<ToastItem[]>([]);
  #next = 1;
  #timers = new Map<number, ReturnType<typeof setTimeout>>();
  /** When each running timer ends (ms, Date.now). */
  #ends = new Map<number, number>();
  /** Held toasts: why, and how long each had left when its timer stopped. */
  #holds = new Map<number, { why: Set<Hold>; left: number }>();

  show(input: ToastInput): number {
    const item: ToastItem = {
      id: this.#next++,
      tone: input.tone ?? 'info',
      title: input.title,
      detail: input.detail,
      duration: input.duration ?? 3600,
      action: input.action,
    };
    // Over the limit, the oldest earlier toast that leaves on its own makes room; one that stays
    // until dismissed (a clipboard left raw) or is held goes only when every earlier one does.
    const earlier = [...this.items];
    while (earlier.length >= MAX_VISIBLE) {
      const drop = earlier.find((t) => t.duration > 0 && !this.#holds.has(t.id)) ?? earlier[0]!;
      earlier.splice(earlier.indexOf(drop), 1);
      this.#stop(drop.id);
      this.#holds.delete(drop.id);
    }
    this.items = [...earlier, item];
    if (item.duration > 0) this.#start(item.id, item.duration);
    return item.id;
  }

  #start(id: number, ms: number): void {
    this.#ends.set(id, Date.now() + ms);
    this.#timers.set(
      id,
      setTimeout(() => this.dismiss(id), ms),
    );
  }

  #stop(id: number): void {
    clearTimeout(this.#timers.get(id));
    this.#timers.delete(id);
    this.#ends.delete(id);
  }

  /**
   * The pointer or the focus came onto a toast: it does not leave on its own while either stays,
   * so a person can read it and reach its buttons (N2 of the Mac hand test).
   */
  hold(id: number, why: Hold): void {
    const item = this.items.find((t) => t.id === id);
    if (!item || item.duration <= 0) return;
    const held = this.#holds.get(id);
    if (held) {
      held.why.add(why);
      return;
    }
    const left = (this.#ends.get(id) ?? Date.now() + item.duration) - Date.now();
    this.#stop(id);
    this.#holds.set(id, { why: new Set([why]), left });
  }

  /** The pointer or the focus left the toast: once neither is on it, its time runs on. */
  release(id: number, why: Hold): void {
    const held = this.#holds.get(id);
    if (!held) return;
    held.why.delete(why);
    if (held.why.size > 0) return;
    this.#holds.delete(id);
    if (this.items.some((t) => t.id === id)) this.#start(id, Math.max(held.left, MIN_LEFT_MS));
  }

  /** The toast's button was clicked: closes the toast and runs its action. */
  act(id: number): void {
    const action = this.items.find((t) => t.id === id)?.action;
    this.dismiss(id);
    action?.run();
  }

  dismiss(id: number): void {
    this.#stop(id);
    this.#holds.delete(id);
    this.items = this.items.filter((t) => t.id !== id);
  }

  clear(): void {
    for (const t of this.items) this.dismiss(t.id);
  }
}

export const toasts = new Toasts();
