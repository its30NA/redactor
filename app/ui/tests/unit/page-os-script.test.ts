// @vitest-environment jsdom
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { afterEach, expect, test } from 'vitest';
import { keyOsFrom, startOs } from '../../src/lib/keys';

// The shell runs this at document start (first_frame.rs `page_os_script`), before the page's own
// scripts, so the page draws this OS's title bar and keys from its first frame instead of
// Windows ones until app_info answers (F19: a Mac showed Ctrl keycaps and caption buttons).
const source = readFileSync(resolve(__dirname, '../../../src-tauri/src/page_os.js'), 'utf8');
// eslint-disable-next-line no-new-func -- runs the shell's script text as the webview does: evaluated
const run = (os: string) => new Function(source.replaceAll('__OS__', os))();
const global = globalThis as { __REDACTOR_OS__?: unknown };

afterEach(() => {
  delete global.__REDACTOR_OS__;
});

test('the page knows the OS the shell named, before app_info', () => {
  run('macos');
  expect(startOs()).toBe('macos');
  expect(keyOsFrom(startOs())).toBe('macos');
});

test('the page cannot change it afterwards', () => {
  run('linux');
  // Test files are modules, so strict: writing a read-only property throws.
  expect(() => {
    global.__REDACTOR_OS__ = 'windows';
  }).toThrow(TypeError);
  expect(startOs()).toBe('linux');
});

test('without the shell (a browser, the mock) it is unknown: the Windows rules, as before', () => {
  expect(startOs()).toBe('');
  expect(keyOsFrom(startOs())).toBe('windows');
});

test('a value that is not a name is ignored', () => {
  global.__REDACTOR_OS__ = { toString: () => 'macos' };
  expect(startOs()).toBe('');
});
