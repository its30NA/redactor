import { describe, expect, test } from 'vitest';
import { history, redo, undo } from '@codemirror/commands';
import { EditorState, type TransactionSpec } from '@codemirror/state';
import { findingsField, setFindings } from '../../src/lib/editor/findings';
import { addManual, clearManual, dropManual, manualExtension, manualField } from '../../src/lib/editor/manual';
import { subtractRange } from '../../src/lib/editor/positions';
import { inputState } from '../../src/lib/editor/setup';
import type { Finding, Source } from '../../src/lib/types';

const VALUE = 'bluefinch42';
const TEXT = [`login ${VALUE} here`, 'step two', `retry ${VALUE} again`, `last ${VALUE} stop`].join('\n');

function finding(id: number, start: number, source: Source, value = VALUE): Finding {
  return {
    id,
    start,
    end: start + value.length,
    line: 1,
    kind: 'manual',
    label: 'Manual',
    tier: 'certain',
    confidence: 1,
    detector: source === 'manual' ? 'manual' : 'propagate',
    reason: '',
    source,
    valueKey: `key-${value}`,
    placeholder: '[REDACTED: Manual]',
    kept: false,
  };
}

/** Every copy of VALUE in `text` as the last scan found it: the first one selected, the rest propagated. */
function scanned(text: string): Finding[] {
  const out: Finding[] = [];
  for (let at = text.indexOf(VALUE); at >= 0; at = text.indexOf(VALUE, at + 1))
    out.push(finding(out.length, at, out.length ? 'propagated' : 'manual'));
  return out;
}

/** An Input state with VALUE redacted on line 1 and a scan that found the copies. */
function redacted(text = TEXT) {
  let state = EditorState.create({ doc: text, extensions: [inputState(), findingsField, history(), manualExtension()] });
  const start = text.indexOf(VALUE);
  state = state.update({
    effects: [addManual.of({ start, end: start + VALUE.length }), setFindings.of({ findings: scanned(text), fresh: new Set() })],
  }).state;
  return state;
}

const apply = (state: EditorState, spec: TransactionSpec) => state.update(spec).state;
const ranges = (state: EditorState) => state.field(manualField).ranges;
const lineOne = (state: EditorState) => ({ from: 0, to: state.doc.line(2).from });

function run(state: EditorState, cmd: typeof undo): EditorState {
  let next = state;
  cmd({ state, dispatch: (tr) => (next = tr.state) });
  return next;
}

describe('selection redactions follow their value', () => {
  test('deleting the selected text moves the redaction to the next copy', () => {
    const state = apply(redacted(), { changes: lineOne(redacted()), userEvent: 'delete' });
    const start = state.doc.toString().indexOf(VALUE);
    expect(ranges(state)).toEqual([{ start, end: start + VALUE.length }]);
    expect(state.field(manualField).lost).toBe(0);
  });

  test('Undo brings the redaction back to its own text, Redo moves it again', () => {
    const before = redacted();
    const deleted = apply(before, { changes: lineOne(before), userEvent: 'delete' });
    const undone = run(deleted, undo);
    expect(undone.doc.toString()).toBe(TEXT);
    expect(ranges(undone)).toEqual(ranges(before));
    const redone = run(undone, redo);
    expect(ranges(redone)).toEqual(ranges(deleted));
  });

  test('Undo of a partial delete gives the redaction its full length back', () => {
    const before = redacted();
    const start = TEXT.indexOf(VALUE);
    const cut = apply(before, { changes: { from: start + 4, to: start + VALUE.length + 2 }, userEvent: 'delete' });
    expect(ranges(cut)).toEqual([{ start, end: start + 4 }]);
    expect(ranges(run(cut, undo))).toEqual(ranges(before));
  });

  test('with no copy left the redaction is lost and counted once', () => {
    const text = `login ${VALUE} here\nnothing else`;
    const before = redacted(text);
    const state = apply(before, { changes: lineOne(before), userEvent: 'delete' });
    expect(ranges(state)).toEqual([]);
    expect(state.field(manualField).lost).toBe(1);
    expect(ranges(run(state, undo))).toEqual(ranges(before));
  });

  test('a copy that is no longer the same text is not used', () => {
    const before = redacted();
    const second = TEXT.indexOf(VALUE, TEXT.indexOf(VALUE) + 1);
    // One edit deletes line 1 and changes a letter of the second copy.
    const state = apply(before, {
      changes: [lineOne(before), { from: second, to: second + 1, insert: 'X' }],
      userEvent: 'delete',
    });
    const third = state.doc.toString().lastIndexOf(VALUE);
    expect(ranges(state)).toEqual([{ start: third, end: third + VALUE.length }]);
  });

  test('a copy already redacted on its own is not added twice', () => {
    let state = redacted();
    const last = TEXT.lastIndexOf(VALUE);
    state = apply(state, { effects: addManual.of({ start: last, end: last + VALUE.length }) });
    state = apply(state, { changes: lineOne(state), userEvent: 'delete' });
    const now = state.doc.toString().lastIndexOf(VALUE);
    expect(ranges(state)).toEqual([{ start: now, end: now + VALUE.length }]);
    expect(state.field(manualField).lost).toBe(0);
  });

  test('Redact and Keep are not undone by Undo', () => {
    let state = redacted();
    const last = TEXT.lastIndexOf(VALUE);
    state = apply(state, { effects: dropManual.of({ start: 0, end: TEXT.length }) });
    expect(ranges(state)).toEqual([]);
    expect(run(state, undo)).toBe(state);
    state = apply(state, { effects: addManual.of({ start: last, end: last + VALUE.length }) });
    expect(run(state, undo)).toBe(state);
  });

  test('replacing the whole text forgets every redaction without counting it lost', () => {
    const before = redacted();
    const state = apply(before, { changes: { from: 0, to: TEXT.length, insert: 'new text' }, effects: clearManual.of(null) });
    expect(ranges(state)).toEqual([]);
    expect(state.field(manualField).lost).toBe(0);
  });
});

describe('subtractRange', () => {
  test('cuts exactly the range out, splitting where needed', () => {
    const r = [
      { start: 0, end: 4 },
      { start: 6, end: 14 },
      { start: 20, end: 22 },
    ];
    expect(subtractRange(r, { start: 8, end: 10 })).toEqual([
      { start: 0, end: 4 },
      { start: 6, end: 8 },
      { start: 10, end: 14 },
      { start: 20, end: 22 },
    ]);
    expect(subtractRange(r, { start: 2, end: 21 })).toEqual([
      { start: 0, end: 2 },
      { start: 21, end: 22 },
    ]);
    expect(subtractRange(r, { start: 4, end: 6 })).toEqual(r);
  });
});
