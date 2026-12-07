# User guide

Redactor strips secrets out of text before you paste it into a chat assistant, a ticket or an e-mail. It
replaces each secret with a placeholder and works entirely on your machine.

```
OPENAI_API_KEY=<a long token>         ->  OPENAI_API_KEY=[REDACTED: OpenAI API Key]
curl -u deploy:<a password> https://ci  ->  curl -u deploy:[REDACTED: Password] https://ci
login failed for <the same password>   ->  login failed for [REDACTED: Password]
```

There are two ways to use it: the **desktop app** for Windows, macOS and Linux, and the **`scrub`**
command line for Windows, Linux and macOS. Both use the same engine. Download links and the steps to
verify a download are in the [README](../README.md#download); each OS has a step-by-step guide:
[Windows](install/windows.md), [Mac](install/macos.md), [Linux](install/linux.md) (which of the four
Linux files to pick, and how to remove each).

The desktop app for **macOS and Linux** is in preview: machine-tested, little hand use yet. The install
guides also say how the clipboard hotkey works there: on some Linux desktops no app may hold a key, and
Settings shows a command to bind in the desktop's keyboard settings instead
([Linux guide](install/linux.md#the-hotkey)). This guide is written for Windows. On a Mac,
`Ctrl` in the app's own shortcuts is `Cmd`, and the hotkey `Ctrl+Alt+R` is Control+Option+R, as the app
shows it there and in its messages.
Some protections work differently
or are missing (no screen-capture shield, no clipboard history cleaning, on Linux a wipe on lock only
when the desktop announces the lock): the
[threat model](THREAT_MODEL.md#macos-and-linux-preview-what-is-different) lists each difference.

## The desktop app

### Paste and scrub

Open Redactor and paste with `Ctrl+V`, or press **Paste & scrub** in the bottom bar. You can also type or
paste straight into the Input pane, or open a text file with `Ctrl+O` (UTF-8 or UTF-16 text up to 20 MiB).

Three panes appear:

- **Input**: your text, with every secret highlighted.
- **Safe output**: the same text with placeholders. A green **Verified** badge means the output was
  scanned again and nothing that was found is still in it.
- **Findings**: one entry per distinct value, with the line it was first seen on.

Press **Copy safe text** (`Ctrl+Shift+C`) to put the output on the clipboard, or `Ctrl+S` to save it as a
file. Both only ever use the safe output.

Placeholders read `[REDACTED: Password]`. When a label has more than one distinct value, they are numbered
(`#1`, `#2`) and the same value always gets the same number. Placeholders already in the text (text
scrubbed before, then extended) stay as they are, and new values count on after them: next to
`[REDACTED: Password #2]` a new password reads `[REDACTED: Password #3]`, so two different values never
share a placeholder. One value always carries one label: if it
is a password in a URL and again in a log line, both places read `[REDACTED: Password in URL]`. Copies of
a found value in base64, hex, percent-encoding or JSON escapes get the same placeholder. In Settings, **Placeholders** can switch to
**Generic** if you do not want the labels to show what kind of secret was there.

### Sensitivity

The segmented control in the bottom bar (or `Ctrl+1`, `Ctrl+2`, `Ctrl+3`) sets how eager detection is.

| Level | Behavior |
|---|---|
| **Relaxed** | Only confident findings. Fewest false alarms, most likely to miss something unusual. |
| **Balanced** | The default. |
| **Paranoid** | Flags anything plausible, including random-looking strings with no key name and long hex runs. Expect some false positives. Use it for text you cannot afford to get wrong. |

The **PII** switch adds personal data: e-mail addresses, phone numbers, IBANs, card numbers, IP addresses
and US social security numbers. It is off by default because that data is often meant to be in the text.

### Findings: Keep, Redact and Remember

Detection is heuristic, so you stay in charge. Each entry in the findings list shows what was found, why
(for example "GitHub token format, checksum not valid"), and a confidence. They are grouped as **Certain**,
**Likely** and **Possible**. Click an entry to jump to it in the text.

- **Keep** says "this is not a secret". The value stays in the output, everywhere it occurs. The button
  turns into **Redact** so you can change your mind.
- **Redact** (on a selection): select any text in the Input pane and a small bar appears with **Redact**
  and **Remember**. Redact adds your selection to the findings. Use it for what the engine missed. A
  selection that runs over a finding merges with it; the button reads **Redacted** only when findings
  already cover all of the selection. Other copies of a selected value of 6 or more characters are
  redacted too. If you delete the text you selected, the redaction moves to the next copy; Undo brings
  it back with the text. When no copy is left, a notice says the redaction went with its text.
- **Remember** keeps the value for this session, so it is redacted wherever it appears from now on,
  including inside encoded text, until you forget it, quit, lock Windows or wipe. Use it for a password
  that has no recognizable shape. Remembering a value you kept stops keeping it.

### The Remembered sheet

Open it with the bookmark button in the title bar. It has two lists.

**This session** holds the secrets you asked Redactor to remember. It shows each one by label and time,
never the value and not even its length. They live in memory only and are never written to disk. **Forget**
removes one, **Forget all** removes all of them, and **Add a secret** lets you type one into a masked
field (at least 6 characters) with a label of your choice. They are also forgotten when you quit, when
Windows locks, on sleep, and after the idle timeout.

**Always redact** is a list of plain words for things that are not passwords: your name, your company,
internal host names. Whole words, any case, at least 3 characters, up to 500. It is stored on this PC in
plain text, and the sheet says so. If you type something that looks like a password, Redactor suggests
"This session" instead. Put passwords in "This session", never in this list.

### Scrub the clipboard from anywhere: `Ctrl+Alt+R`

Press `Ctrl+Alt+R` (Control+Option+R on a Mac) in any app, without opening Redactor. It scrubs whatever
text is on the clipboard in place and shows a Windows notification. The window shows the same words as a notice:

- "Clipboard scrubbed. 2 secrets removed, safe to paste.", or
- "Clipboard scrubbed. 1 secret removed, check before pasting.", when the text was rewritten but the
  engine could not verify the result, or
- "Hidden characters removed. Nothing sensitive found.", when there was no secret but zero-width, bidi or
  tag characters were removed (only with **Strip invisible characters** on, the default), or
- "Clipboard is clean. Nothing sensitive found.", or
- "Check before pasting. Nothing was removed, but the scan could not be verified.", or
- "Nothing to scrub. The clipboard holds no text.", or
- "Left alone. A password manager marked that copy private.", or
- "Left alone. The clipboard text is larger than 20 MiB.", or
- "Clipboard not scrubbed. It could not be read, or it changed during the scrub."

Copies that a password manager marked private are never read or changed. If something else is copied
while the scan runs, the new copy is left alone and the scrub reports an error; press the hotkey again, or
**Scrub now** on the window's notice. When the text was rewritten, the raw copy is also deleted from the
Win+V clipboard history, on a best-effort basis (the notice then ends with "· history cleaned"). The hotkey
uses your current sensitivity and PII settings. The tray's **Scrub clipboard** and the command palette's
**Scrub the clipboard now** (`Ctrl+K`) do the same.

You can change the key in Settings (use at least two modifier keys; a few combinations are reserved). If
another program already holds the new key, Redactor keeps the old one and says so. If no key could be set
(another program held it when Redactor started, or the old key could not come back), the window says
"Hotkey not active" and Settings shows "Not active: pick another key." under the key. Setting the same key
again tries it once more, for example after the other program let it go.

Starting `Redactor.exe --scrub-clipboard` does the same as the hotkey: it asks the running Redactor to
scrub, or starts Redactor, which scrubs at once and shows the result once its window is up.

### Screen-share shield

On by default. Screenshots and screen sharing see a blank window instead of your text. It asks Windows to
exclude the window from capture, which is best effort: some capture tools can bypass it. Switch it in
Settings (**Screen-capture shield**) or from the tray. The title bar shows "Shield on" while it is active.

### Auto-wipe: idle, lock and sleep

Redactor clears its text panes and forgets every remembered secret:

- after the idle timeout: **Wipe when idle**, 5, 10 or 30 minutes, or off (default 10). Idle means that
  the window made no request to the app's backend (a scan, a copy, a settings change) for that long.
  Reading the output without doing any of those also counts as idle, so the panes can be cleared while you
  read. Time the PC spends asleep counts as idle. The timer runs only while there is text or a remembered
  secret to wipe;
- when Windows locks or goes to sleep: **Wipe when Windows locks** (on by default);
- when you quit, or choose **Wipe now** in the tray.

The **Wipe** button (`Ctrl+Shift+X`) clears both panes and the undo history so that undo cannot bring the
text back. It does not touch the remembered list: use **Forget all** for that.

### The tray

Redactor lives in the notification area. A left click opens the window. The menu has **Open Redactor**,
**Scrub clipboard**, **Screen-share shield** (a check mark), **Wipe now** and **Quit**. When "Keep running in
the tray" is on (default), closing the window hides it, and the hotkey keeps working. Only one copy runs:
starting it again brings the first one forward.

### Keyboard

| Keys | Action |
|---|---|
| `Ctrl+V` | Paste and scrub |
| `Ctrl+Shift+C` | Copy safe text |
| `Ctrl+O` / `Ctrl+S` | Open a text file / save a safe copy |
| `Ctrl+Shift+X` | Wipe both panes |
| `Ctrl+1` / `Ctrl+2` / `Ctrl+3` | Relaxed / Balanced / Paranoid |
| `Ctrl+K` | Command palette |
| `Esc` | Close the sheet or dialog; on a focused notice, dismiss that notice only |
| `Ctrl+Alt+R` | Scrub the clipboard (global, remappable) |

### Settings

Stored in `%APPDATA%\Redactor\settings.json` (on macOS and Linux: see the install guides) and never contain
any scanned text. Settings are: sensitivity,
personal data, strip invisible characters, placeholder style, screen-capture shield, wipe when idle, wipe
when Windows locks, the clipboard hotkey, keep running in the tray, theme (follow Windows, dark or light)
and motion. **Strip invisible characters** removes zero-width, bidirectional and tag characters from the
output and from what the clipboard hotkey writes back; they can hide text from you, so leave it on unless
you need them.

If the settings cannot be written to disk, they still apply until Redactor closes, and Redactor says so
once. If the file cannot be read at start, Redactor starts with the defaults, keeps the old file as
`settings.json.bad` next to it (your always-redact list can be copied back out of it) and says so in the
window.

## The `scrub` command line

Install it first: unpack the `scrub` file from the release and put it on your `PATH`
([README](../README.md#install-scrub)).

`scrub` reads a file or standard input and writes the redacted text to standard output. Summaries and
notices go to standard error, so pipes stay clean.

### Redact text

```bash
scrub app.log                  # a file
cat app.log | scrub            # standard input (or: scrub -)
scrub app.log > safe.log
```

Options for this mode:

| Option | Meaning |
|---|---|
| `--sensitivity relaxed\|balanced\|paranoid` | How eager detection is. Overrides the config file. |
| `--pii` | Also redact personal data. |
| `--no-strip` | Keep invisible, bidi and tag characters in the output. |
| `--summary` | Print counts per label to stderr. |
| `--preview` | Print each redaction (line, label, masked context) to stderr. |
| `--diff` | Print a unified diff instead of the text. **It shows the original lines, secrets included. Do not share it.** |
| `--audit PATH` | Write a JSON audit log: time, source, counts, lines, labels, detectors. Never values. `-` writes to stderr. |
| `--json` | Print the result as JSON (the same shape the desktop app uses): output, findings, spans, warnings. |
| `-c, --config PATH` | Use this config file. |

```console
$ scrub app.log --summary
DB_PASSWORD=[REDACTED: Password #1]
host=db.example.test
login failed for [REDACTED: Password #1]
$ curl -u deploy:[REDACTED: Password #2] https://ci.example.test/api
Mail anna@example.test, IP 203.0.113.9
Redacted 3 item(s):
  - Password: 3
```

Add `--pii` and the address and the IP go too. This mode exits 0 whether or not it found anything. It
exits 2 only when the output could not be trusted complete: an encoded part was nested too deep to decode,
or the output could not be verified clean. `scrub` prints a warning on stderr for every such case, naming
the input; read the output before you share it.

The input may be UTF-8 or UTF-16, with or without a byte-order mark (Windows PowerShell 5.1 writes UTF-16
with `>`). UTF-16 without a mark is recognized when the text has line breaks; a single short line of
mostly non-ASCII text is too little to tell from binary data. The redacted text comes out in the same
encoding; `--json` and `--diff` are always UTF-8. Binary input is refused with exit code 2 rather than
passed through. Binary means that at least 5 % of the first 8 KiB are control bytes (NUL and the like), so a
text file with a stray NUL is still text. Text in an older 8-bit encoding is read with replacement
characters, and a notice says so.

### `scrub scan`: find secrets in files

```bash
scrub scan                       # the current folder
scrub scan src config/app.env   # files and folders
scrub scan . --no-recursive     # do not descend into folders
scrub scan . --write            # rewrite files in place, sanitized
```

By default it only reports, one line per file with the labels, and exits **1** if anything was found, so it
works in CI. `--write` is the only option that changes files: it replaces the secrets in place, so use it in
a git repository where you can review the diff. `scan` does not descend into `.git`, `.hg`, `.svn`, `node_modules`, virtual environments (`.venv`, `venv`),
caches (`__pycache__`, `.mypy_cache`, `.ruff_cache`, `.pytest_cache`), `dist` and `build`; each one gets a
`skipped` line, and a folder you name on the command line is scanned anyway. It does not follow symbolic
links it meets while walking. Editor folders such as `.vscode` and `.idea` are scanned, because they
sometimes hold credentials.

Files are read as UTF-8 or UTF-16 (with a byte-order mark, or plainly UTF-16 text without one). Every file
that is not scanned gets a `skipped` line on stderr with the reason: binary (see above), larger than 5 MiB,
or a byte-order mark the content does not follow. The last one, a path that does not exist and a file that
cannot be read at all make the exit code 2. Exit 2 also means that nothing was found but an encoded part
was left undecoded or an output could not be verified clean (a warning on stderr names the file). If `scan`
found secrets, it exits 1 even then.

`--write` keeps each file's encoding, byte-order mark and permissions. It writes a temporary file next to
the original and renames it over, so a file is never left half-written. On Linux and macOS only you can
read the temporary file while it is written; it gets the file's own permissions just before the rename.
Before it writes, it checks that the path is still the regular file it read: if it was replaced meanwhile
(by a symbolic link, say), or is a symbolic link named on the command line, the file is left unchanged and
the run ends with exit code 2.
Files in an older 8-bit encoding, and files that contain a NUL byte, are reported but not rewritten.

### `scrub check` and the pre-commit hook

`scrub check` scans what is staged in git: the content the commit would record, not the working tree. It
exits 1 if it finds anything.

- Every added, modified, renamed or copied file is checked in full. Rename detection is off for the
  check, so `git mv app.env.example app.env` followed by filling in a password is checked as the new file
  it is.
- Each file is read by its object id, never by its name, so file names with spaces, line breaks,
  non-ASCII characters or a `:` are checked correctly.
- Deleted files are ignored. Submodules are skipped, with a `skipped` line: their own repositories have
  their own hooks.
- A staged symbolic link is checked as what git stores for it, the path it points to. The file behind
  the link is not part of the commit and is not read.
- UTF-16 files are decoded and checked. Binary files (see above) are skipped with a `skipped` line.
- A staged text file the check cannot read (larger than 5 MiB, a byte-order mark the content does not
  follow, an unresolved conflict) blocks the commit with exit code 2 and a message naming it. The check
  never passes text it did not read. The same goes for a staged file with an encoded part it left
  undecoded, or whose output could not be verified clean: exit 2 when nothing else was found.
- If the config file in use lowers detection (an `allowlist`, `disabled` rules, `sensitivity = "relaxed"`
  or a `template` of your own), `check` prints a warning naming the file and every one of those settings, on
  every run. If the settings leave `check` unable to detect even a password, an AWS key, an OpenAI key, a
  bearer token or a private key, it refuses to run and exits 2.
- Git runs at the top level of the repository with settings that change its output switched off, also
  replace refs. Content that `git commit --amend` keeps from HEAD is not checked again.

```bash
scrub install-hook          # writes the pre-commit hook
scrub install-hook --force  # overwrite an existing hook
```

The hook goes where Git looks for hooks: `.git/hooks/pre-commit`, or the `pre-commit` file in the folder
named by `core.hooksPath` if you set one. `install-hook` prints the path it wrote. If a `pre-commit` file or
link is already there it stops with exit 1; `--force` replaces it (a link is replaced by a regular file, the
link's target is never written).

The hook runs `scrub check` before every commit and stops the commit if a secret is staged, or if a staged
file could not be checked. `scrub` must be on your `PATH`. In an emergency, `git commit --no-verify` skips
it.

### `scrub clipboard`

```bash
scrub clipboard
```

Windows only. Scrubs the clipboard text in place and prints what it did. Copies marked private by a
password manager are left alone. One PowerShell helper reads the clipboard, waits for the redacted text,
reads the clipboard again and writes only if it still holds exactly what was read. If you copied something
else in the meantime (a fresh password-manager copy, say), nothing is written and the command exits 2;
run it again. Unlike the desktop app, it does not remove the raw copy from Win+V history.

### `scrub detectors` and `scrub version`

```bash
scrub detectors             # a table of every rule
scrub detectors --markdown  # the same as Markdown (this is how docs/DETECTORS.md is made)
scrub version               # scrub version, engine version, rule count
```

### Exit codes

| Code | Meaning |
|---|---|
| 0 | Success. |
| 1 | `scan` or `check` found secrets (even if a part was also left undecoded or unverified), or `install-hook` found an existing hook. |
| 2 | Usage, input or environment error (unreadable or missing file, binary input, bad or refused config, a config that detects nothing, not a git repository, a staged file `check` could not read, a clipboard that changed during `scrub clipboard`). Also: no secret was found, but an encoded part was left undecoded or the output could not be verified clean, in any command. |
| 101 | An internal error (a bug). `scrub` prints one line with the source location; the details are withheld, because they could quote your text. |

## The config file

`scrub` looks for `redactor.toml` or `.redactor.toml` in the current folder and then in each folder above
it, up to the root of the git repository (the folder holding `.git`) or your home folder, whichever comes
first. In one folder `redactor.toml` wins over `.redactor.toml`. It never reads a config file from above
those. `-c PATH` names a file directly. Whenever a file is loaded, `scrub` names it on stderr. Every key is
optional. [`examples/redactor.example.toml`](../examples/redactor.example.toml) is a commented starting
point. (The desktop app uses its own settings, not this file.)

| Key | Meaning |
|---|---|
| `sensitivity` | `"relaxed"`, `"balanced"` (default) or `"paranoid"`. |
| `pii` (or `redact_pii`) | `true` to redact personal data. Default `false`. |
| `strip_invisible` | Remove zero-width, bidi and tag characters from the output. Default `true`. |
| `terms` | A list of words that are always redacted, whole words, any case. |
| `placeholder` | `"labeled"` (default) or `"generic"`. |
| `template` (or `placeholder_template`) | The placeholder text, with `{label}` and `{suffix}` (the ` #N` number). Default `"[REDACTED: {label}{suffix}]"`. Text shaped like your placeholders, with a label `scrub` emits, is not redacted again, so `scrub check` warns about a template of your own. |
| `disabled` (or `disabled_detectors`) | Rule ids to turn off. `scrub detectors` lists them. |
| `enabled` (or `enabled_detectors`) | Rule ids that ship switched off and should run. An entry in `disabled` still wins. |
| `allowlist` | Regexes tested against each detected value; matches are left alone. Either `allowlist = [...]` or a table `[allowlist]` with `patterns = [...]`. |
| `[[rules]]` (or `custom_rules`) | Your own detectors: `name` (or `id`), `label`, `pattern` (a regex), `confidence` (default 0.9) and `group` (which capture group is the secret; default 0, the whole match). |

```toml
sensitivity = "balanced"
terms = ["Contoso"]
disabled = ["bearer_token"]

[allowlist]
patterns = ["example\\.com"]

[[rules]]
name = "acme_internal_token"
label = "ACME Internal Token"
pattern = "\\bACME-[A-Z0-9]{20}\\b"
confidence = 0.95
```

An `[llm]` section from version 1 is still accepted and ignored with a one-line notice, because version 2
has no language-model pass. Unknown keys are ignored with a notice too.

### Config files are never silent

A config file can switch detection off, so `scrub` treats one with care:

- **It always says which file it uses.** Whenever a config file is loaded, the first line on stderr is
  `scrub: using config: PATH`.
- **It refuses files someone else could have planted** (Linux and macOS): a config file that every user
  may write to, or that belongs to another user (root excepted), stops the run with exit code 2. Fix it
  with `chmod o-w FILE`, or move it.
- **It refuses catch-all allowlists.** An `allowlist` pattern that matches the empty string (`.*`, `a*`,
  `|x`), that matches a large share of random secret-shaped values made up at run time (`\w`, `\d`,
  `[a-z]`, a single letter), or that matches every random token that starts with one provider's prefix, stops
  the run with exit code 2. Narrow patterns keep working: literal
  placeholder values, `example\.com`, a fixture prefix such as `^test_`, or a 40-hex-digit commit id.
- **`scrub check` warns about weaker settings.** Before the pre-commit check runs, it names the config file
  and lists what in it lowers detection: every allowlist pattern, the disabled rules (long lists end
  in "+N more"), `sensitivity = "relaxed"` and a `template` of your own. It exits 2 when the settings leave
  it unable to detect common secrets at all.

## Troubleshooting

- **Missed secret.** Select it in the Input pane and choose Redact, or Remember it. Try Paranoid
  for a one-off. Report patterns that are worth adding as an issue, with a made-up example.
- **Something harmless was redacted.** Press Keep on its finding. For the command line, add an
  `allowlist` regex or disable the rule.
- **The hotkey does nothing.** Another program may hold `Ctrl+Alt+R` (Control+Option+R on a Mac). Pick
  another in Settings.
- **SmartScreen warns on the installer.** The binaries are not code-signed. See the
  [threat model](THREAT_MODEL.md#the-unsigned-binary-and-smartscreen) and verify the download.
- **`scrub scan` flags my test files.** If they contain fake secrets on purpose, allowlist the values or
  keep the tests generating them at run time.

More hard cases to try are in [HARSH_TESTS.md](HARSH_TESTS.md).
