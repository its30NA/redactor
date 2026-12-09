//! The app's own binary, started with arguments only: `--version` exits before any window,
//! display or platform code, so this needs no desktop.

/// An argument that is not valid Unicode (a Latin-1 file name from a script, say) is read
/// lossily: the app still starts and still sees `--version`, where reading the arguments as
/// Unicode would panic before anything else runs.
#[cfg(unix)]
#[test]
fn version_with_non_unicode_argument_does_not_abort() {
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt;
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_redactor-app"))
        .arg(OsStr::from_bytes(b"caf\xe9.txt"))
        .arg("--version")
        .arg(OsStr::from_bytes(b"\xff"))
        .output()
        .expect("the app binary runs");
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(out.status.success(), "{:?}: {stderr}", out.status);
    assert_eq!(
        String::from_utf8_lossy(&out.stdout).trim(),
        redactor_app::cli::version_line()
    );
}
