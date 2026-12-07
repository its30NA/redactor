//! Secrets hard-coded in typed declarations: a type annotation between the key and its `=`
//! (`: string`, `: &str`, `: Optional[str]`).
//!
//! Every value here is fake.

use redactor_core::{Engine, EngineConfig, ScanOutcome, ScanRequest, Sensitivity};

fn scan_at(text: &str, s: Sensitivity) -> ScanOutcome {
    Engine::new(EngineConfig::default()).unwrap().scan(
        text,
        &ScanRequest {
            sensitivity: Some(s),
            ..ScanRequest::default()
        },
    )
}

fn spans(text: &str, out: &ScanOutcome) -> Vec<(String, bool)> {
    out.findings
        .iter()
        .map(|f| (text[f.start..f.end].to_string(), f.kept))
        .collect()
}

/// At `s`, every byte of `value` (its first occurrence) is inside a redacted finding, and the
/// value is gone from the output.
fn assert_redacted_at(text: &str, value: &str, s: Sensitivity) {
    let pos = text.find(value).expect("text holds the value");
    let out = scan_at(text, s);
    let covered = (pos..pos + value.len()).all(|i| {
        out.findings
            .iter()
            .any(|f| !f.kept && f.start <= i && i < f.end)
    });
    assert!(
        covered,
        "{text:?} at {s:?}: {value:?} not redacted, got {:?}",
        spans(text, &out)
    );
    assert!(
        !out.output.contains(value),
        "{text:?} at {s:?}: the value survived: {:?}",
        out.output
    );
}

fn assert_redacted(text: &str, value: &str) {
    for s in [Sensitivity::Relaxed, Sensitivity::Balanced] {
        assert_redacted_at(text, value, s);
    }
}

/// Nothing is redacted at Relaxed and Balanced.
fn assert_untouched(text: &str) {
    for s in [Sensitivity::Relaxed, Sensitivity::Balanced] {
        let out = scan_at(text, s);
        assert!(
            out.findings.iter().all(|f| f.kept),
            "{text:?} at {s:?}: {:?}",
            spans(text, &out)
        );
        assert_eq!(out.output, text, "{text:?} at {s:?}");
    }
}

const PW: &str = "Tulip-Harbor-91";

#[test]
fn typed_declarations_take_the_value_after_equals() {
    for line in [
        "const password: string = \"{v}\";",
        "let password: String = \"{v}\"",
        "val password: String = \"{v}\"",
        "private readonly password: string = \"{v}\";",
        "const API_SECRET: &str = \"{v}\";",
        "static PASSWORD: &str = \"{v}\";",
        "pub const DB_PASSWORD: &'static str = \"{v}\";",
        "pub(crate) static TOKEN: &str = \"{v}\";",
        "let apiKey: string | undefined = \"{v}\";",
        "const password: string=\"{v}\";",
        // Python class attributes and dataclass fields.
        "    password: str = \"{v}\"",
        "    password: Optional[str] = '{v}'",
    ] {
        assert_redacted(&line.replace("{v}", PW), PW);
    }
    let hex = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6";
    assert_redacted(&format!("let apiKey: string = \"{hex}\";"), hex);
}

#[test]
fn type_annotations_without_a_value_stay_untouched() {
    for text in [
        "password: string;",
        "password?: string | null;",
        "  password: String,",
        "fn login(password: &str) -> bool",
        "fn login(password: &'a str) -> bool { let ok = true; ok }",
        "def login(password: str = None):",
        "    password: str = Field(default=None)",
        "    password: str = None",
        "    password: str = DEFAULT_PASSWORD",
        "    password: SecretStr = os.environ[\"DB_PASSWORD\"]",
        "if password: string == other {",
    ] {
        assert_untouched(text);
    }
}
