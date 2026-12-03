import { expect, test } from 'vitest';
import { matchCommands } from '../../src/lib/palette';

// The palette's commands in the window's order (App.svelte), names and hints only.
const COMMANDS = [
  { label: 'Paste and scrub', hint: 'clipboard' },
  { label: 'Scrub the clipboard now', hint: 'clean hotkey tray' },
  { label: 'Copy safe text' },
  { label: 'Wipe both panes', hint: 'clear erase' },
  { label: 'Sensitivity: Relaxed' },
  { label: 'Sensitivity: Balanced', hint: 'current' },
  { label: 'Sensitivity: Paranoid' },
];
const labels = (query: string) => matchCommands(COMMANDS, query).map((c) => c.label);

test('a name that starts with the word comes first (N1: scrub, Return scrubs the clipboard)', () => {
  expect(labels('scrub')).toEqual(['Scrub the clipboard now', 'Paste and scrub']);
  expect(labels('paste')).toEqual(['Paste and scrub']);
});

test('a word of the name beats a word of the hint', () => {
  expect(labels('clipboard')).toEqual(['Scrub the clipboard now', 'Paste and scrub']);
  expect(labels('clip')).toEqual(['Scrub the clipboard now', 'Paste and scrub']);
});

test('every word must be found, in the name or the hint', () => {
  expect(labels('scrub the clipboard')).toEqual(['Scrub the clipboard now']);
  expect(labels('wipe clear')).toEqual(['Wipe both panes']);
  expect(labels('scrub nothing')).toEqual([]);
});

test('equal matches keep the window order; no words shows everything', () => {
  expect(labels('sensitivity')).toEqual(['Sensitivity: Relaxed', 'Sensitivity: Balanced', 'Sensitivity: Paranoid']);
  expect(labels('  ')).toEqual(COMMANDS.map((c) => c.label));
});

test('case does not matter', () => {
  expect(labels('SCRUB')).toEqual(labels('scrub'));
});
