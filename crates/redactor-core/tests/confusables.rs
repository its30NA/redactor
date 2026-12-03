//! A secret key spelled with look-alike letters from another script (a Cyrillic `а` in
//! `password`) is still a secret key: the value after it is found. Words wholly in Cyrillic or
//! Greek are text, not disguises, and stay as written.

use redactor_core::{Engine, EngineConfig, ScanOutcome, ScanRequest, Sensitivity};

fn scan(text: &str) -> ScanOutcome {
    Engine::new(EngineConfig::default()).unwrap().scan(
        text,
        &ScanRequest {
            sensitivity: Some(Sensitivity::Balanced),
            ..ScanRequest::default()
        },
    )
}

fn found(out: &ScanOutcome, text: &str, value: &str) -> bool {
    let start = text.find(value).unwrap();
    let end = start + value.len();
    out.findings
        .iter()
        .any(|f| !f.kept && f.start <= start && f.end >= end)
}

#[test]
fn a_key_with_a_cyrillic_letter_still_marks_its_value() {
    // The Mac hand test's E1 trick, and a few more disguises of the same keys.
    for text in [
        "p\u{430}ssword: Cobalt-tree4821",
        "p\u{430}ssw\u{43e}rd: Cobalt-tree4821",
        "DB_P\u{410}SSWORD=Cobalt-tree4821",
        "api_t\u{3bf}ken = Cobalt-tree4821",
    ] {
        let out = scan(text);
        assert!(
            found(&out, text, "Cobalt-tree4821"),
            "{text:?}: {:?}",
            out.findings
        );
        assert!(!out.output.contains("Cobalt-tree4821"), "{text:?}");
    }
}

#[test]
fn russian_and_greek_text_is_left_alone() {
    for text in [
        "\u{41f}\u{440}\u{438}\u{432}\u{435}\u{442}, \u{43a}\u{430}\u{43a} \u{434}\u{435}\u{43b}\u{430}? \u{421}\u{435}\u{433}\u{43e}\u{434}\u{43d}\u{44f} \u{445}\u{43e}\u{440}\u{43e}\u{448}\u{430}\u{44f} \u{43f}\u{43e}\u{433}\u{43e}\u{434}\u{430}.",
        "\u{39a}\u{3b1}\u{3bb}\u{3b7}\u{3bc}\u{3ad}\u{3c1}\u{3b1} \u{3ba}\u{3cc}\u{3c3}\u{3bc}\u{3b5}, \u{3c4}\u{3b9} \u{3ba}\u{3ac}\u{3bd}\u{3b5}\u{3b9}\u{3c2};",
    ] {
        let out = scan(text);
        assert!(out.findings.iter().all(|f| f.kept), "{text:?}: {:?}", out.findings);
        assert_eq!(out.output, text);
    }
}
