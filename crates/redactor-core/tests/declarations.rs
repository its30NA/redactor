//! Secrets hard-coded in declarations: a declaration keyword before the key (`var`,
//! `public`), a type annotation between the key and its `=` (`: string`, `: &str`, Go's
//! `string`), and a YAML or shell single-quoted value with a doubled `''` inside.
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
fn var_and_public_declarations_redact_one_word_keys() {
    for line in [
        "var password = \"{v}\";",
        "var pwd = '{v}';",
        "var token = \"{v}\";",
        "var secret = \"{v}\";",
        "var password := \"{v}\"",
        "public password = \"{v}\";",
        "  public static password = \"{v}\";",
        "export var password = \"{v}\";",
        // Go: the type sits between the name and the `=`.
        "var password string = \"{v}\"",
        "\tvar token string = \"{v}\"",
        // Swift and Kotlin `var` with a type annotation.
        "var password: String = \"{v}\"",
        "public password: string = \"{v}\";",
    ] {
        assert_redacted(&line.replace("{v}", PW), PW);
    }
    // A 32-character value too, not only as a random string at Paranoid.
    let hex = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6";
    assert_redacted(&format!("var secret = \"{hex}\";"), hex);
}

#[test]
fn var_after_the_key_still_describes_it() {
    for text in [
        "the password var is empty",
        "set the password env var",
        "password var not set",
        // A keyword with no `=` after the key declares nothing to redact.
        "var password",
        "public password",
        "var password: String",
        "public password: string;",
        // `public`, `pub` and `var` mid-sentence still describe the key.
        "a public password = no password at all",
        "the pub key = see below",
        "pub key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleOnly",
    ] {
        assert_untouched(text);
    }
}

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
        "    password: str = MISSING",
        "    api_key: str = API_KEY",
        "    secret_key: str = SECRET_KEY  # set in prod",
        "    password: str = DEFAULT",
        "    password: str = getpass",
        "    token: str = token_value",
        "    password: str = PLACEHOLDER",
        "if password: string == other {",
    ] {
        assert_untouched(text);
    }
}

#[test]
fn doubled_single_quote_stays_inside_the_value() {
    let v = "Tulip''Harbor94";
    for text in [
        "password: 'Tulip''Harbor94'\n",
        "database:\n  user: app\n  password: 'Tulip''Harbor94'\n",
        "PASSWORD='Tulip''Harbor94'\n",
        "password = 'Tulip''Harbor94'\n",
    ] {
        assert_redacted(text, v);
        let out = scan_at(text, Sensitivity::Balanced);
        assert!(
            !out.output.contains("Harbor94"),
            "{text:?}: {:?}",
            out.output
        );
    }
    // The empty string, and a triple-quoted one, read as before.
    assert_untouched("password: ''\n");
    assert_untouched("x = '''doc'''\n");
    assert_redacted("password = '''Tulip-Harbor-91'''\n", PW);
}

/// A bare word after a type's `=` that is no code (`password: string = Tulip-Harbor-91`) is
/// still a value, as it was before the type annotation was read; so is a random one that is
/// shaped like a name (`Kq9mZ7Lp2xWq`).
#[test]
fn bare_word_after_a_type_is_still_a_value() {
    for text in [
        format!("password: string = {PW}\n"),
        format!("  password: str = {PW}\n"),
    ] {
        assert_redacted(&text, PW);
    }
    assert_redacted("    password: str = Kq9mZ7Lp2xWq\n", "Kq9mZ7Lp2xWq");
    // Weak passwords are no names: a capital with digits, digits at the end, capitalised words.
    for (text, v) in [
        ("    password: str = Passw0rd\n", "Passw0rd"),
        ("    password: str = Summer2024\n", "Summer2024"),
        ("    password: str = hunter2\n", "hunter2"),
        ("    password: str = letmein123  # dev only\n", "letmein123"),
        (
            "    password: str = Correct_Horse_Battery_Staple\n",
            "Correct_Horse_Battery_Staple",
        ),
        ("    secret_key: str = changeme123\n", "changeme123"),
    ] {
        assert_redacted(text, v);
    }
    assert_redacted_at(
        "\tvar password string = Autumn2023\n",
        "Autumn2023",
        Sensitivity::Balanced,
    );
}

/// A call after a type's `=` with a password literal in it (Pydantic settings): the literal is
/// still redacted, as 2.2.0 did. A call that names an environment variable is code.
#[test]
fn typed_call_with_a_password_literal_is_redacted() {
    for (text, v) in [
        ("password: str = Field(\"Winter2024!\")\n", "Winter2024!"),
        (
            "DB_PASSWORD: str = Field(default=\"Winter2024!\")\n",
            "Winter2024!",
        ),
        (
            "password: SecretStr = SecretStr(\"Winter2024!\")\n",
            "Winter2024!",
        ),
    ] {
        assert_redacted(text, v);
    }
    assert_untouched("    password: str = os.getenv(\"DB_PASSWORD\")\n");
}

/// A shell string that closes before the value and an empty `''` after it
/// (`'password='v''`): the `''` is no doubled quote when no quote closes the value later.
#[test]
fn empty_string_after_a_shell_value_is_no_doubled_quote() {
    assert_redacted_at(
        "echo 'password='Winter2024!'' | tee x\n",
        "Winter2024!",
        Sensitivity::Balanced,
    );
}
