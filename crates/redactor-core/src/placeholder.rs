//! Placeholder wording and stable numbering.

use std::collections::HashMap;

use crate::config::PlaceholderStyle;
use crate::finding::ValueKey;

/// The label every placeholder uses in [`PlaceholderStyle::Generic`].
pub const GENERIC_LABEL: &str = "Secret";

/// How placeholders are built.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlaceholderPolicy {
    pub style: PlaceholderStyle,
    /// Template with `{label}` and `{suffix}`.
    pub template: String,
}

impl Default for PlaceholderPolicy {
    fn default() -> Self {
        PlaceholderPolicy {
            style: PlaceholderStyle::Labeled,
            template: crate::config::DEFAULT_TEMPLATE.to_string(),
        }
    }
}

impl PlaceholderPolicy {
    /// The label as it appears in the placeholder.
    pub fn display_label<'a>(&self, label: &'a str) -> &'a str {
        match self.style {
            PlaceholderStyle::Labeled => label,
            PlaceholderStyle::Generic => GENERIC_LABEL,
        }
    }

    /// Fills the template.
    pub fn render(&self, label: &str, suffix: &str) -> String {
        self.template
            .replace("{label}", label)
            .replace("{suffix}", suffix)
    }

    /// Placeholders for spans given in output order as `(label, value key)`: same value, same
    /// number; numbering per label in order of first appearance, after the numbers `reserved`
    /// by placeholders already in the input; ` #N` only when a label has more than one
    /// distinct value, those in the input included.
    pub fn number(&self, items: &[(&str, ValueKey)], reserved: &Reserved) -> Vec<String> {
        // label -> highest number given so far; (label, value) -> its number
        let mut distinct: HashMap<&str, usize> = HashMap::new();
        let mut index: HashMap<(&str, ValueKey), usize> = HashMap::new();
        let mut numbers = Vec::with_capacity(items.len());
        for &(label, key) in items {
            let label = self.display_label(label);
            let n = *index.entry((label, key)).or_insert_with(|| {
                let d = distinct
                    .entry(label)
                    .or_insert_with(|| reserved.highest(label));
                *d += 1;
                *d
            });
            numbers.push((label, n));
        }
        // Each distinct placeholder is rendered once; repeats are copies.
        let mut rendered: HashMap<(&str, usize), String> = HashMap::new();
        numbers
            .into_iter()
            .map(|(label, n)| {
                rendered
                    .entry((label, n))
                    .or_insert_with(|| {
                        let suffix = if distinct[label] > 1 {
                            format!(" #{n}")
                        } else {
                            String::new()
                        };
                        self.render(label, &suffix)
                    })
                    .clone()
            })
            .collect()
    }
}

/// The numbers placeholders already in the input hold, per display label. New values of a
/// label count on from the highest one, so a text scrubbed before and then extended never gets
/// a second value under a placeholder it already holds. An unnumbered placeholder holds `#1`;
/// one whose template shows no label holds its number for every label. Nine-digit numbers hold
/// nothing: counting on from one would give ten digits, which no longer read as a placeholder.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Reserved {
    by_label: HashMap<String, usize>,
    any: usize,
}

/// The highest number a placeholder in the input can hold.
const MAX_RESERVED: usize = 99_999_999;

impl Reserved {
    /// Records a placeholder of `label` (`None`: its template shows no label) with number `n`
    /// (`None`: no suffix).
    pub fn take(&mut self, label: Option<&str>, n: Option<usize>) {
        let n = n.unwrap_or(1);
        if n > MAX_RESERVED {
            return;
        }
        let slot = match label {
            Some(l) => self.by_label.entry(l.to_string()).or_insert(0),
            None => &mut self.any,
        };
        *slot = (*slot).max(n);
    }

    /// The highest number taken for `label`; 0 when none is.
    fn highest(&self, label: &str) -> usize {
        self.by_label.get(label).copied().unwrap_or(0).max(self.any)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn k(b: u8) -> ValueKey {
        ValueKey([b; 16])
    }

    #[test]
    fn numbering_same_value_same_number() {
        let p = PlaceholderPolicy::default();
        let out = p.number(
            &[
                ("Password", k(1)),
                ("Password", k(2)),
                ("Password", k(1)),
                ("GitHub Token", k(9)),
            ],
            &Reserved::default(),
        );
        assert_eq!(
            out,
            [
                "[REDACTED: Password #1]",
                "[REDACTED: Password #2]",
                "[REDACTED: Password #1]",
                "[REDACTED: GitHub Token]",
            ]
        );
    }

    #[test]
    fn no_suffix_when_single() {
        let p = PlaceholderPolicy::default();
        let out = p.number(
            &[("API Key", k(3)), ("API Key", k(3))],
            &Reserved::default(),
        );
        assert_eq!(out, ["[REDACTED: API Key]", "[REDACTED: API Key]"]);
    }

    #[test]
    fn generic_style_hides_labels() {
        let p = PlaceholderPolicy {
            style: PlaceholderStyle::Generic,
            ..PlaceholderPolicy::default()
        };
        let out = p.number(
            &[("Password", k(1)), ("GitHub Token", k(2))],
            &Reserved::default(),
        );
        assert_eq!(out, ["[REDACTED: Secret #1]", "[REDACTED: Secret #2]"]);
    }

    #[test]
    fn reserved_numbers_are_skipped() {
        let p = PlaceholderPolicy::default();
        let mut r = Reserved::default();
        r.take(Some("Password"), Some(2));
        r.take(Some("Password"), Some(1));
        r.take(Some("API Key"), None);
        let out = p.number(
            &[
                ("Password", k(1)),
                ("API Key", k(2)),
                ("Password", k(1)),
                ("GitHub Token", k(3)),
            ],
            &r,
        );
        assert_eq!(
            out,
            [
                "[REDACTED: Password #3]",
                "[REDACTED: API Key #2]",
                "[REDACTED: Password #3]",
                "[REDACTED: GitHub Token]",
            ]
        );
        // A placeholder that shows no label holds its number for every label.
        let mut any = Reserved::default();
        any.take(None, Some(4));
        assert_eq!(
            p.number(&[("GitHub Token", k(3))], &any),
            ["[REDACTED: GitHub Token #5]"]
        );
    }

    #[test]
    fn custom_template() {
        let p = PlaceholderPolicy {
            template: "<{label}{suffix}>".into(),
            ..PlaceholderPolicy::default()
        };
        assert_eq!(
            p.number(&[("Token", k(1))], &Reserved::default()),
            ["<Token>"]
        );
    }
}
