<!--
  Toast region, bottom centre above the dock. Renders the `toasts` queue; each toast carries a
  hairline that drains over its lifetime (a scaleX transform). Polite live region. Esc on a
  focused toast dismisses it (not the sheet behind it) and hands focus back to where it was.
-->
<script lang="ts">
  import { fly } from 'svelte/transition';
  import { flip } from 'svelte/animate';
  import { quintOut } from 'svelte/easing';
  import CircleCheck from '@lucide/svelte/icons/circle-check';
  import CircleX from '@lucide/svelte/icons/circle-x';
  import Info from '@lucide/svelte/icons/info';
  import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
  import X from '@lucide/svelte/icons/x';
  import { appearance } from '../lib/appearance.svelte';
  import { cycleTab, topPanel } from '../lib/focus-cycle';
  import { toasts, type ToastTone } from '../lib/toast.svelte';

  const ICONS = { success: CircleCheck, info: Info, warning: TriangleAlert, error: CircleX } satisfies Record<
    ToastTone,
    unknown
  >;

  let region: HTMLDivElement | undefined = $state();
  /** Where focus was before it came into a toast. */
  let returnTo: HTMLElement | null = null;

  function onfocus(e: FocusEvent) {
    const from = e.relatedTarget;
    if (from instanceof HTMLElement && !region?.contains(from)) returnTo = from;
  }

  /** The toast a pointer or focus event happened in (its `data-toast` id). */
  const toastOf = (e: Event): number | null => {
    const el = (e.target as HTMLElement | null)?.closest<HTMLElement>('[data-toast]');
    return el ? Number(el.dataset.toast) : null;
  };
  const leftToast = (e: FocusEvent | PointerEvent) => {
    const to = e.relatedTarget as Node | null;
    const el = (e.target as HTMLElement | null)?.closest('[data-toast]');
    return !el || !to || !el.contains(to);
  };

  // A toast under the pointer or with the focus in it stays until both leave (N2).
  function onpointerover(e: PointerEvent) {
    const id = toastOf(e);
    if (id !== null) toasts.hold(id, 'pointer');
  }
  function onpointerout(e: PointerEvent) {
    const id = toastOf(e);
    if (id !== null && leftToast(e)) toasts.release(id, 'pointer');
  }
  function onfocusin(e: FocusEvent) {
    const id = toastOf(e);
    if (id !== null) toasts.hold(id, 'focus');
  }
  function onfocusout(e: FocusEvent) {
    const id = toastOf(e);
    if (id !== null && leftToast(e)) toasts.release(id, 'focus');
  }
  /** Tab on a toast while a sheet or dialog is open: round that sheet and the toasts (focus-cycle.ts). */
  function onregionkeydown(e: KeyboardEvent) {
    const panel = topPanel();
    if (panel) cycleTab(e, panel);
  }

  function onkeydown(e: KeyboardEvent, id: number) {
    if (e.key !== 'Escape' || e.shiftKey || e.ctrlKey || e.altKey || e.metaKey) return;
    e.preventDefault();
    e.stopPropagation();
    toasts.dismiss(id);
    // The toast stays in the page while it flies out: focus must not stay on it.
    if (returnTo?.isConnected) returnTo.focus();
    else (e.currentTarget as HTMLElement).blur();
    returnTo = null;
  }
</script>

<!-- The keys and the focus belong to the toasts' buttons; the region only follows them. -->
<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
<div
  class="region"
  role="status"
  aria-live="polite"
  aria-relevant="additions"
  data-notices
  bind:this={region}
  onkeydown={onregionkeydown}
  {onpointerover}
  {onpointerout}
  {onfocusin}
  {onfocusout}
>
  {#each toasts.items as t (t.id)}
    {@const Icon = ICONS[t.tone]}
    <div
      class="toast {t.tone}"
      data-toast={t.id}
      animate:flip={{ duration: appearance.ms(260), easing: quintOut }}
      transition:fly={{ y: 10, duration: appearance.ms(300), easing: quintOut }}
    >
      <Icon size={16} strokeWidth={2} aria-hidden="true" />
      <div class="copy">
        <span class="title">{t.title}</span>
        {#if t.detail}<span class="detail">{t.detail}</span>{/if}
      </div>
      {#if t.action}
        <button type="button" class="action" onclick={() => toasts.act(t.id)} {onfocus} onkeydown={(e) => onkeydown(e, t.id)}>
          {t.action.label}
        </button>
      {/if}
      <button
        type="button"
        class="dismiss"
        aria-label="Dismiss"
        onclick={() => toasts.dismiss(t.id)}
        {onfocus}
        onkeydown={(e) => onkeydown(e, t.id)}
      >
        <X size={14} aria-hidden="true" />
      </button>
      {#if t.duration > 0 && !appearance.reducedMotion}
        <span class="life" style:animation-duration="{t.duration}ms" aria-hidden="true"></span>
      {/if}
    </div>
  {/each}
</div>

<style>
  .region {
    position: fixed;
    z-index: var(--z-toast);
    left: 50%;
    bottom: 96px;
    transform: translateX(-50%);
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 8px;
    pointer-events: none;
  }
  .toast {
    --tone: var(--cyan);
    position: relative;
    display: flex;
    align-items: center;
    gap: 10px;
    min-width: 260px;
    max-width: min(520px, calc(100vw - 48px));
    padding: 10px 8px 10px 14px;
    border-radius: 14px;
    background: var(--glass-strong);
    backdrop-filter: blur(20px) saturate(1.5);
    box-shadow:
      inset 0 0 0 1px var(--border),
      var(--shadow-float);
    overflow: hidden;
    pointer-events: auto;
  }
  .success {
    --tone: var(--mint);
  }
  .warning {
    --tone: var(--amber);
  }
  .error {
    --tone: var(--red);
  }
  .toast > :global(svg) {
    color: var(--tone);
    filter: drop-shadow(0 0 6px color-mix(in srgb, var(--tone) 50%, transparent));
  }
  .copy {
    display: flex;
    flex-direction: column;
    min-width: 0;
    flex: 1;
  }
  .title {
    font-weight: 500;
    color: var(--text);
  }
  .detail {
    font-size: var(--text-sm);
    color: var(--muted);
  }
  .action {
    flex: none;
    padding: 4px 10px;
    border-radius: var(--radius-xs);
    font-weight: 500;
    color: var(--tone);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--tone) 45%, transparent);
  }
  .action:hover {
    background: var(--glass-hover);
  }
  .dismiss {
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    border-radius: var(--radius-xs);
    color: var(--muted);
  }
  .dismiss:hover {
    background: var(--glass-hover);
    color: var(--text);
  }
  .life {
    position: absolute;
    left: 14px;
    right: 14px;
    bottom: 0;
    height: 2px;
    border-radius: 2px;
    background: var(--tone);
    opacity: 0.55;
    transform-origin: left center;
    animation: shrink-x linear forwards;
  }
  /* A toast under the pointer or with the focus in it is held (toasts.hold): so is its time line. */
  .toast:hover .life,
  .toast:focus-within .life {
    animation-play-state: paused;
  }
</style>
