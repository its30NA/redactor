/** The toast queue: at most three on screen, and a toast meant to stay is the last to make room. */
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';
import { toasts } from '../../src/lib/toast.svelte';

const titles = () => toasts.items.map((t) => t.title);

beforeEach(() => {
  vi.useFakeTimers();
  toasts.clear();
});

afterEach(() => {
  toasts.clear();
  vi.useRealTimers();
});

describe('over the limit', () => {
  test('the oldest toast that leaves on its own makes room', () => {
    toasts.show({ title: 'a' });
    toasts.show({ title: 'b' });
    toasts.show({ title: 'c' });
    toasts.show({ title: 'd' });
    expect(titles()).toEqual(['b', 'c', 'd']);
  });

  test('a toast that stays until dismissed is kept while a timed one can go', () => {
    toasts.show({ title: 'Not scrubbed', duration: 0 });
    toasts.show({ title: 'b' });
    toasts.show({ title: 'c' });
    toasts.show({ title: 'd' });
    expect(titles()).toEqual(['Not scrubbed', 'c', 'd']);
  });

  test('the new toast is never the one dropped', () => {
    toasts.show({ title: 'a', duration: 0 });
    toasts.show({ title: 'b', duration: 0 });
    toasts.show({ title: 'c', duration: 0 });
    toasts.show({ title: 'd' });
    expect(titles()).toEqual(['b', 'c', 'd']);
  });

  test('when all stay until dismissed, the oldest goes', () => {
    for (const t of ['a', 'b', 'c', 'd']) toasts.show({ title: t, duration: 0 });
    expect(titles()).toEqual(['b', 'c', 'd']);
  });

  test("a dropped toast's timer is cleared", () => {
    toasts.show({ title: 'a' });
    toasts.show({ title: 'b' });
    toasts.show({ title: 'c' });
    expect(vi.getTimerCount()).toBe(3);
    toasts.show({ title: 'd' });
    expect(vi.getTimerCount()).toBe(3);
  });
});

test('a timed toast leaves after its duration', () => {
  toasts.show({ title: 'a', duration: 1000 });
  vi.advanceTimersByTime(999);
  expect(titles()).toEqual(['a']);
  vi.advanceTimersByTime(1);
  expect(titles()).toEqual([]);
});

// N2 (Mac hand test): a notice must not leave while someone is reading it or about to press it.
describe('held', () => {
  test('a toast with the pointer or the focus on it does not leave', () => {
    const id = toasts.show({ title: 'Clipboard scrubbed' });
    vi.advanceTimersByTime(3000);
    toasts.hold(id, 'focus');
    vi.advanceTimersByTime(60_000);
    expect(titles()).toEqual(['Clipboard scrubbed']);
  });

  test('once let go it leaves after the time it had left, at least a second', () => {
    const id = toasts.show({ title: 'a' });
    vi.advanceTimersByTime(1000);
    toasts.hold(id, 'pointer');
    vi.advanceTimersByTime(10_000);
    toasts.release(id, 'pointer');
    vi.advanceTimersByTime(2500);
    expect(titles()).toEqual(['a']);
    vi.advanceTimersByTime(200);
    expect(titles()).toEqual([]);

    const late = toasts.show({ title: 'b' });
    vi.advanceTimersByTime(3500);
    toasts.hold(late, 'focus');
    toasts.release(late, 'focus');
    vi.advanceTimersByTime(900);
    expect(titles()).toEqual(['b']);
    vi.advanceTimersByTime(200);
    expect(titles()).toEqual([]);
  });

  test('it stays while either the pointer or the focus is still on it', () => {
    const id = toasts.show({ title: 'a' });
    toasts.hold(id, 'pointer');
    toasts.hold(id, 'focus');
    toasts.release(id, 'pointer');
    vi.advanceTimersByTime(60_000);
    expect(titles()).toEqual(['a']);
    toasts.release(id, 'focus');
    vi.advanceTimersByTime(3600);
    expect(titles()).toEqual([]);
  });

  test('a toast that stays until dismissed is not given a timer by a hold', () => {
    const id = toasts.show({ title: 'Not scrubbed', duration: 0 });
    toasts.hold(id, 'focus');
    toasts.release(id, 'focus');
    vi.advanceTimersByTime(60_000);
    expect(titles()).toEqual(['Not scrubbed']);
  });

  test('holding a toast that is gone does nothing', () => {
    toasts.hold(999, 'focus');
    toasts.release(999, 'focus');
    vi.advanceTimersByTime(60_000);
    expect(titles()).toEqual([]);
  });
});
