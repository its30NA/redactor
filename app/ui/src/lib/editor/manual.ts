/**
 * Input pane: the selection redactions (the `manual` ranges every scan sends).
 *
 * They live in the editor state, so they follow the text. An edit maps them, and Undo brings a
 * redaction back together with its text. When the text of one is deleted while the engine found
 * the same value elsewhere in the document, the redaction moves to the next copy instead of
 * going with it, so the copies stay redacted. Only positions are held: the UI never keeps a
 * value apart from the text itself.
 */
import { invertedEffects } from '@codemirror/commands';
import { StateEffect, StateField, type ChangeDesc, type Extension, type Transaction } from '@codemirror/state';
import { currentRange, findingsField } from './findings';
import { addRange, removeOverlapping, subtractRange, type Range } from './positions';

/** A range after a change; undefined when its text is gone. */
function mapRange(r: Range, changes: ChangeDesc): Range | undefined {
  const start = changes.mapPos(r.start, 1);
  const end = changes.mapPos(r.end, -1);
  return end > start ? { start, end } : undefined;
}

/** Redact a selection (Redact in the selection bar). */
export const addManual = StateEffect.define<Range>({ map: mapRange });
/** Stop redacting every selection that overlaps a range (Keep on a manual finding). */
export const dropManual = StateEffect.define<Range>({ map: mapRange });
/** Cut exactly this range out of the selections (Undo of a move to a copy). */
const cutManual = StateEffect.define<Range>({ map: mapRange });
/** Forget them all (the whole text was replaced). */
export const clearManual = StateEffect.define<null>();

export interface ManualState {
  ranges: readonly Range[];
  /** Copies the last edit moved a redaction to, in the positions before that edit (for Undo). */
  moved: readonly Range[];
  /** Counts the redactions that went with their text, no copy left: the UI says so once each. */
  lost: number;
}

/**
 * Where a redaction whose text `tr` deleted goes on: the first copy of its value that the last
 * scan redacted for it (the selection's own finding or a propagated one) and that the edit left
 * whole. `covered` when another redaction holds such a copy already; null when none is left.
 */
function nextCopy(r: Range, tr: Transaction, ranges: readonly Range[]): { before: Range; after: Range } | 'covered' | null {
  const st = tr.startState.field(findingsField, false);
  if (!st) return null;
  const value = tr.startState.sliceDoc(r.start, r.end);
  let found: { before: Range; after: Range } | null = null;
  for (const f of st.findings) {
    if (f.source !== 'manual' && f.source !== 'propagated') continue;
    const at = currentRange(st, f);
    if (!at || at.to - at.from !== value.length) continue;
    const before = { start: at.from, end: at.to };
    const after = mapRange(before, tr.changes);
    if (!after || tr.newDoc.sliceString(after.start, after.end) !== value) continue;
    if (ranges.some((m) => m.start < after.end && after.start < m.end)) return 'covered';
    found ??= { before, after };
  }
  return found;
}

/** Maps the redactions through an edit; one whose text is gone moves to a copy or is lost. */
function follow(value: ManualState, tr: Transaction): ManualState {
  let ranges: Range[] = [];
  const gone: Range[] = [];
  for (const r of value.ranges) {
    const m = mapRange(r, tr.changes);
    if (m) ranges.push(m);
    else gone.push(r);
  }
  const moved: Range[] = [];
  let lost = value.lost;
  for (const r of gone) {
    const copy = nextCopy(r, tr, ranges);
    if (copy === null) lost++;
    else if (copy !== 'covered') {
      ranges = addRange(ranges, copy.after);
      moved.push(copy.before);
    }
  }
  return { ranges, moved, lost };
}

const EMPTY: ManualState = { ranges: [], moved: [], lost: 0 };

export const manualField = StateField.define<ManualState>({
  create: () => EMPTY,
  update(value, tr) {
    if (tr.effects.some((e) => e.is(clearManual))) return { ranges: [], moved: [], lost: value.lost };
    let next = value;
    if (tr.docChanged && value.ranges.length) next = follow(value, tr);
    for (const e of tr.effects) {
      if (e.is(addManual)) next = { ...next, ranges: addRange(next.ranges, e.value) };
      else if (e.is(dropManual)) next = { ...next, ranges: removeOverlapping(next.ranges, e.value) };
      else if (e.is(cutManual)) next = { ...next, ranges: subtractRange(next.ranges, e.value) };
    }
    return next;
  },
});

/**
 * What Undo of an edit does to the redactions: text it deleted inside one comes back redacted,
 * and a redaction it moved to a copy goes back where it was. Redact and Keep are not edits and
 * stay out of the undo history, like Keep on any other finding.
 */
const undoManual = invertedEffects.of((tr) => {
  const before = tr.startState.field(manualField, false);
  if (!before?.ranges.length || !tr.docChanged) return [];
  const out: StateEffect<Range>[] = [];
  tr.changes.iterChangedRanges((fromA, toA) => {
    for (const r of before.ranges) {
      const from = Math.max(fromA, r.start);
      const to = Math.min(toA, r.end);
      if (from < to) out.push(addManual.of({ start: from, end: to }));
    }
  });
  for (const m of tr.state.field(manualField).moved) out.push(cutManual.of(m));
  return out;
});

export function manualExtension(): Extension {
  return [manualField, undoManual];
}
