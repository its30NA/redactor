//! HTTP headers, URLs, query parameters, connection strings and credential files.

use super::{check, validate, Bound, Family, Hit, Rule, Verdict};

fn r(
    id: &'static str,
    label: &'static str,
    shape: &'static str,
    anchors: &'static [&'static str],
    re: &'static str,
    conf: f32,
) -> Rule {
    Rule::new(Family::Http, id, label, shape, anchors, re, conf)
}

/// A cookie header value is `name=value[; name=value]`, not prose.
/// A documented field, not a value: `name=<value>`, `token=\|code=…` (a Markdown table that
/// lists the fields a rule reads).
fn described(h: &Hit) -> Verdict {
    let s = h.secret();
    let elided = s.ends_with('…') || s.ends_with("...");
    if s.starts_with(['<', '\\', '|']) || elided {
        Verdict::Reject
    } else {
        Verdict::Keep
    }
}

/// `.npmrc` shape: the setting starts its line or follows a registry scope's `:`
/// (`//registry.npmjs.org/:_authToken=…`); `self._password = v` is code.
fn npmrc_line(h: &Hit) -> Verdict {
    let before = h.before(256);
    let line = before.rsplit('\n').next().unwrap_or("");
    if line.trim().is_empty() || line.ends_with(':') {
        Verdict::Keep
    } else {
        Verdict::Reject
    }
}

fn cookie_pairs(h: &Hit) -> Verdict {
    let s = h.secret();
    let name = s.split('=').next().unwrap_or("");
    let name_ok = !name.is_empty()
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_.-$%".contains(&b));
    if s.contains('=') && name_ok {
        Verdict::Keep
    } else {
        Verdict::Reject
    }
}

/// Basic credentials are base64 of `user:password`.
fn basic_auth(h: &Hit) -> Verdict {
    match validate::b64_decode(h.secret()) {
        Some(b) if b.contains(&b':') && std::str::from_utf8(&b).is_ok() => {
            Verdict::Conf(0.95, "Authorization: Basic with base64 user:password")
        }
        _ => Verdict::Keep,
    }
}

/// `Password=` is a connection-string password only on a line with other connection keys.
fn connection_string(h: &Hit) -> Verdict {
    // `Password=${DB_PASSWORD};`: a template, not a value.
    if ["${", "$(", "{{"].iter().any(|t| h.secret().starts_with(t)) {
        return Verdict::Reject;
    }
    // `req.body.password`, `cfg.getPassword()`, `$_POST['password']`: code reads it.
    if code_reference(h.secret()) {
        return Verdict::Reject;
    }
    let line = h.line();
    if !line.contains(';') {
        return Verdict::Reject;
    }
    // The pairs the password belongs to: `;`-separated `key=value` segments without a gap
    // (`const user=…;const password=…` are statements, not pairs).
    let ls = line.as_ptr() as usize - h.text.as_ptr() as usize;
    let at = h.start - ls;
    let seg_start = line[..at].rfind(';').map_or(0, |i| i + 1);
    let lead = line[seg_start..at].trim();
    let opens = lead.is_empty() || seg_start == 0 && lead.ends_with(['"', '\'', '`']);
    if !opens {
        return Verdict::Reject;
    }
    let mut keys: Vec<&str> = Vec::new();
    let mut rest = line[..seg_start].strip_suffix(';').unwrap_or("");
    while !rest.is_empty() {
        let (head, seg, first) = match rest.rsplit_once(';') {
            Some((head, seg)) => (head, seg, false),
            None => ("", rest, true),
        };
        let Some(key) = pair_key(seg, first) else {
            break;
        };
        keys.push(key);
        rest = head;
    }
    let after_value = &line[(h.s_end - ls).min(line.len())..];
    keys.extend(
        after_value
            .split(';')
            .skip(1)
            .map_while(|s| pair_key(s, false)),
    );
    if keys.iter().any(|k| connection_key(k)) {
        Verdict::Keep
    } else {
        Verdict::Reject
    }
}

/// The key of a `key=value` segment of a connection string (`User Id`, `Data Source`),
/// or `None` when the segment is no pair. The first segment of a line may start with code
/// or a quote before the string (`var cs = "Server=…`): only what follows the last quote counts.
fn pair_key(seg: &str, first: bool) -> Option<&str> {
    let mut s = seg;
    if first {
        if let Some(i) = s.rfind(['"', '\'', '`']) {
            s = &s[i + 1..];
        }
    }
    let (key, _) = s.trim_start().split_once('=')?;
    let key = key.trim_end();
    let ok = key.bytes().next().is_some_and(|b| b.is_ascii_alphabetic())
        && key
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b' ' | b'_' | b'.' | b'-'))
        && !key.contains("  ");
    ok.then_some(key)
}

/// Keys that make a `;` chain a connection string.
fn connection_key(key: &str) -> bool {
    let k: String = key
        .bytes()
        .filter(|b| !matches!(b, b' ' | b'_' | b'-'))
        .map(|b| b.to_ascii_lowercase() as char)
        .collect();
    matches!(
        k.as_str(),
        "server"
            | "datasource"
            | "host"
            | "hostname"
            | "address"
            | "addr"
            | "uid"
            | "userid"
            | "database"
            | "databasename"
            | "dbname"
            | "driver"
            | "initialcatalog"
            | "dsn"
            | "user"
            | "username"
            | "provider"
            | "port"
    )
}

/// A value that code reads rather than a literal: a `$variable` (`$_POST['password']`), a
/// member path (`req.body.password`) or a call or index on a name (`cfg.getPassword()`,
/// `getPwd()`, `opts["pw"]`).
fn code_reference(v: &str) -> bool {
    let ident = |s: &str| {
        s.bytes()
            .next()
            .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
            && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
    };
    let v = v.trim();
    if let Some(rest) = v.strip_prefix('$') {
        return rest
            .bytes()
            .next()
            .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_');
    }
    let (path, call) = match v.find(['(', '[']) {
        Some(i) => (&v[..i], true),
        None => (v, false),
    };
    let parts = path.split('.').count();
    !path.is_empty() && path.split('.').all(ident) && (call || parts >= 2)
}

/// A `.pgpass` host field: a hostname, an address or `*`, never a pure number (times), a
/// path or a file name (`app.log:1532:…`, `src/main.rs:120:4:…` are `grep -n` and compiler
/// output). The password has no blanks and at most one unescaped `:` (`.pgpass` escapes
/// them as `\:`); IPv6 addresses and `/etc/passwd` lines have more.
fn pgpass(h: &Hit) -> Verdict {
    let host = h.text[h.start..h.end].split(':').next().unwrap_or("");
    // `/etc/shadow`: `name:hash:19800:0:99999:7:::` ends in day counts and empty fields.
    let pw = &h.text[h.s_start..h.s_end];
    if pw.contains(':') && pw.bytes().all(|b| b.is_ascii_digit() || b == b':') {
        return Verdict::Reject;
    }
    if pw.contains([' ', '\t']) || pw.replace("\\:", "").matches(':').count() > 1 {
        return Verdict::Reject;
    }
    if host.contains(['/', '\\']) || file_name(host) {
        return Verdict::Reject;
    }
    if host
        .bytes()
        .any(|b| b.is_ascii_alphabetic() || b == b'.' || b == b'*')
    {
        Verdict::Keep
    } else {
        Verdict::Reject
    }
}

/// A name that ends in a common file extension (`values.yaml`, `app.log`, `main.rs`).
fn file_name(name: &str) -> bool {
    let Some((stem, ext)) = name.rsplit_once('.') else {
        return false;
    };
    !stem.is_empty()
        && matches!(
            ext.to_ascii_lowercase().as_str(),
            "log"
                | "txt"
                | "md"
                | "rst"
                | "yaml"
                | "yml"
                | "json"
                | "toml"
                | "ini"
                | "cfg"
                | "conf"
                | "xml"
                | "html"
                | "csv"
                | "lock"
                | "rs"
                | "py"
                | "js"
                | "mjs"
                | "ts"
                | "tsx"
                | "jsx"
                | "go"
                | "java"
                | "kt"
                | "c"
                | "h"
                | "cc"
                | "cpp"
                | "hpp"
                | "cs"
                | "rb"
                | "php"
                | "sh"
                | "sql"
                | "swift"
                | "scala"
                | "vue"
                | "svelte"
                | "gz"
                | "out"
                | "err"
        )
}

/// Longest password with `/`, `?` or `#` in it that the userinfo scan reads.
const MAX_SPECIAL_PASSWORD: usize = 256;

/// The `user:password@` after `scheme://`, read in code so that neither part has a length
/// limit. The password is everything up to the last `@` that a host character follows.
/// Neither scan crosses a `/`, and every `://` holds one, so the work stays linear. A
/// password with `/`, `?` or `#` in it (`app:Xy7/kL9@db`) is read past them, at most
/// [`MAX_SPECIAL_PASSWORD`] bytes, unless what stands before the first of them is a port
/// (`host:8443/users/@me`). One with an `@` as well (`P@ss#2024@db`) runs to the later `@`
/// across one short segment. A long random userinfo without a colon is a token
/// (`https://<token>@git.example.com/…`).
fn userinfo(text: &str, start: usize, end: usize) -> Option<(usize, usize, usize)> {
    // Web and VCS URLs name versions and branches after `@` in their path (`react@18`,
    // `repo.git@main`); database and other service URLs do not.
    let scheme = text[start..end]
        .trim_end_matches("://")
        .to_ascii_lowercase();
    let web = scheme.starts_with("http") || scheme.starts_with("git") || scheme.contains('+');
    let rest = &text[end..];
    let user = rest
        .find(|c: char| c.is_whitespace() || ":/?#@\"'<>[]".contains(c))
        .unwrap_or(rest.len());
    let host = |c: u8| c.is_ascii_alphanumeric() || b".[]_-".contains(&c);
    if rest[user..].starts_with('@') {
        let tok = &rest[..user];
        let token = user >= 20
            && rest.as_bytes().get(user + 1).is_some_and(|&c| host(c))
            && tok.bytes().any(|c| c.is_ascii_digit())
            && tok.bytes().any(|c| c.is_ascii_alphabetic())
            && crate::context::value_score(tok) >= 0.5;
        return token.then_some((end, end + user, end + user + 1));
    }
    if !rest[user..].starts_with(':') {
        return None;
    }
    let ss = end + user + 1;
    let rest = &text[ss..];
    let b = rest.as_bytes();
    let run = rest
        .find(|c: char| c.is_whitespace() || "/?#\"'<>".contains(c))
        .unwrap_or(rest.len());
    let last_at = |run: usize| {
        (1..run.saturating_sub(1))
            .rev()
            .find(|&i| b[i] == b'@' && host(b[i + 1]))
    };
    let special = matches!(b.get(run), Some(b'/' | b'?' | b'#'));
    let wide = || {
        let mut hi = (run + MAX_SPECIAL_PASSWORD).min(rest.len());
        while !rest.is_char_boundary(hi) {
            hi -= 1;
        }
        run + rest[run..hi]
            .find(|c: char| c.is_whitespace() || "\"'<>".contains(c))
            .unwrap_or(hi - run)
    };
    // The host runs to a port, a path, a query or the end.
    let host_ends = |at: usize, wide: usize| {
        let he = (at + 1..wide).find(|&i| !host(b[i])).unwrap_or(wide);
        he == wide || matches!(b[he], b':' | b'/' | b'?' | b'#')
    };
    if let Some(at) = last_at(run) {
        // `P@ssw0rd#2024@db`: an `@` in a password that goes on past `/`, `?` or `#`. The
        // later `@` ends it when one short segment (no `/`, `?`, `#`, `=`, `&`) leads to it
        // and the host before the break has no port; `host/@scope` and `host/?a=b@c` are
        // the URL's own. In a web or VCS URL with a real host (a dot or `localhost`) before
        // the break, the later `@` ends the password only when a host follows it (`P@ss.word/2024@db.internal`,
        // `Fake@pw.x/7@dev:3306`); a version, tag or branch there is the path's
        // (`git.example.com/tools.git@v1.4`, `unpkg.com/react@18`, `repo.git@feature-login`),
        // and taking it would make the value `PW@host/…` and leave the password's copies.
        let ported = |h: &[u8]| {
            h.iter()
                .rposition(|&c| c == b':')
                .is_some_and(|i| i + 1 < h.len() && h[i + 1..].iter().all(u8::is_ascii_digit))
        };
        let real = |h: &[u8]| h.contains(&b'.') || h.eq_ignore_ascii_case(b"localhost");
        let before = &b[at + 1..run];
        if special && !ported(before) {
            let wide = wide();
            let seg = (run + 1..wide)
                .find(|&i| b"/?#=&".contains(&b[i]))
                .unwrap_or(wide);
            let later = (run + 2..seg.min(wide.saturating_sub(1)))
                .rev()
                .find(|&i| b[i] == b'@' && host(b[i + 1]) && host_ends(i, wide));
            if let Some(later) = later {
                let te = (later + 1..wide).find(|&i| !host(b[i])).unwrap_or(wide);
                let port =
                    b.get(te) == Some(&b':') && b.get(te + 1).is_some_and(u8::is_ascii_digit);
                if !web || !real(before) || port || host_name(&rest[later + 1..te]) {
                    return Some((ss, ss + later, ss + later + 1));
                }
            }
        }
        return Some((ss, ss + at, ss + at + 1));
    }
    // `app:Xy7/kL9mQ2@db`: the password goes on past `/`, `?`, `#` to an `@` and a host.
    if run == 0 || b[..run].iter().all(u8::is_ascii_digit) || run == rest.len() {
        return None;
    }
    let wide = wide();
    // The first `@` with a host after it; a later one belongs to the path or query.
    let at = (run..wide.saturating_sub(1)).find(|&i| b[i] == b'@' && host(b[i + 1]))?;
    if rest[..at].contains("://") {
        return None;
    }
    host_ends(at, wide).then_some((ss, ss + at, ss + at + 1))
}

/// A host after `@` in a URL: `localhost`, an IPv4 address, or a dotted name whose last part
/// starts with a letter (`db.internal`, `git.example.com`). A version (`v1.4`, `release-1.2`)
/// or a branch (`main`, `feature-login`) is none.
fn host_name(t: &str) -> bool {
    let parts: Vec<&str> = t.split('.').collect();
    let ipv4 = parts.len() == 4
        && parts
            .iter()
            .all(|p| !p.is_empty() && p.len() <= 3 && p.bytes().all(|c| c.is_ascii_digit()));
    t.eq_ignore_ascii_case("localhost")
        || ipv4
        || parts.len() >= 2
            && parts.iter().all(|p| !p.is_empty())
            && parts
                .last()
                .is_some_and(|p| p.starts_with(|c: char| c.is_ascii_alphabetic()))
}

/// A Docker `"auth"` is base64 of `user:password`; a raw random token there counts too.
/// Words (`"auth": "required"`, `"oauth2-proxy"`) name a scheme. An `"identitytoken"` is a
/// token as it stands.
fn docker_auth(h: &Hit) -> Verdict {
    if h.text[h.start..].starts_with("\"identitytoken\"") {
        return Verdict::Keep;
    }
    let s = h.secret();
    if let Some(b) = validate::b64_decode(s) {
        if let Ok(pair) = std::str::from_utf8(&b) {
            if let Some((user, pass)) = pair.split_once(':') {
                if !user.is_empty() && !pass.is_empty() && !pair.chars().any(char::is_control) {
                    return Verdict::Keep;
                }
            }
        }
    }
    let random =
        s.len() >= 16 && validate::char_classes(s) >= 3 && crate::context::value_score(s) >= 0.5;
    if random {
        Verdict::Conf(0.8, "\"auth\": \"<random token>\" (Docker config)")
    } else {
        Verdict::Reject
    }
}

/// A query or session value that people read rather than a random one: a path or a
/// `:`-separated key of words and numbers (`uploads/2024/11/report-final-v2.pdf`,
/// `user:1234:profile:settings`), words with numbers (`SUMMER2024SALE`, `en-US-12345`,
/// `required-for-all-documents`) or a Windows SID (`S-1-5-21-…`).
pub(crate) fn readable(v: &str) -> bool {
    if v.strip_prefix("S-1-")
        .is_some_and(|r| r.bytes().all(|b| b.is_ascii_digit() || b == b'-'))
    {
        return true;
    }
    let segs: Vec<&str> = v.split(['/', ':']).filter(|s| !s.is_empty()).collect();
    !segs.is_empty()
        && segs.iter().any(|s| !s.bytes().all(|b| b.is_ascii_digit()))
        && segs
            .iter()
            .all(|s| s.bytes().all(|b| b.is_ascii_digit()) || readable_words(s))
}

/// Words and numbers joined by `-`, `_`, `.` or `~` or run together (`SUMMER2024SALE`): every
/// run of four or more letters reads as a word and is one case (or capitalised), and
/// letters and digits change places at most once per four characters. Short parts written
/// apart (`en-US-12345`) read too. Random values
/// (`Hx4mKq9Zp2Lw7Rt5`, `k3j9x7q2m5n8p4w1`) change far more often or hold letter runs
/// without vowels.
fn readable_words(s: &str) -> bool {
    let b = s.as_bytes();
    if !b
        .iter()
        .all(|c| c.is_ascii_alphanumeric() || b"-_.~".contains(c))
    {
        return false;
    }
    let mut changes = 0;
    let mut word = false;
    let chunks: Vec<&[u8]> = b.split(|c| !c.is_ascii_alphanumeric()).collect();
    // A file extension (`.xlsx`, `.html`) needs no vowel.
    let ext = s.rfind('.').map(|i| &b[i + 1..]);
    for chunk in &chunks {
        for w in chunk.windows(2) {
            changes += usize::from(w[0].is_ascii_digit() != w[1].is_ascii_digit());
        }
        if ext == Some(*chunk) && chunk.len() <= 5 {
            continue;
        }
        for run in chunk.split(u8::is_ascii_digit) {
            if run.len() < 4 {
                continue;
            }
            let one_case = run[1..].iter().all(u8::is_ascii_lowercase)
                || run.iter().all(u8::is_ascii_uppercase);
            if !one_case || !crate::classifier::word_like(run) {
                return false;
            }
            word = true;
        }
    }
    // `en-US-12345`: short words and numbers written apart.
    let apart = chunks.len() >= 2
        && chunks
            .iter()
            .all(|c| c.iter().all(u8::is_ascii_digit) || c.iter().all(u8::is_ascii_alphabetic));
    (word || apart) && changes * 4 <= b.len()
}

/// [`in_query`], then two character classes and no [`readable`] value.
fn query_opaque(h: &Hit) -> Verdict {
    if in_query(h) {
        session_opaque(h)
    } else {
        Verdict::Reject
    }
}

/// Two character classes and no [`readable`] value.
fn session_opaque(h: &Hit) -> Verdict {
    if readable(h.secret()) {
        Verdict::Reject
    } else {
        check::random(h)
    }
}

/// How far back [`in_query`] looks for the start of the URL a parameter belongs to.
const QUERY_BACK: usize = 4096;

/// A parameter after `;` or `&` belongs to a URL only when its token (the run of text
/// without blanks or quotes) holds a `?` or a `://` before it, or is a form body of
/// `key=value&key=value` pairs (`-d 'user=bob&password=…'`). `x=1;token=getToken()` and
/// `if(a&&pass==b)` are code. A parameter after `?` or `#` is in a URL.
fn in_query(h: &Hit) -> bool {
    let before = h.before(QUERY_BACK);
    let sep = h.text[h.start..].chars().next();
    if !matches!(sep, Some(';' | '&')) {
        return true;
    }
    let tok = before
        .rfind(|c: char| c.is_whitespace() || "\"'`<>".contains(c))
        .map_or(before, |i| &before[i + 1..]);
    if tok.contains('?') || tok.contains("://") {
        return true;
    }
    let pair = |p: &str| {
        p.split_once('=').is_some_and(|(k, _)| {
            k.bytes().next().is_some_and(|b| b.is_ascii_alphanumeric())
                && k.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"_.-[]%".contains(&b))
        })
    };
    sep == Some('&') && tok.split('&').all(pair)
}

/// [`in_query`], then [`described`].
fn query_described(h: &Hit) -> Verdict {
    if in_query(h) {
        described(h)
    } else {
        Verdict::Reject
    }
}

/// [`in_query`] and no [`readable`] value.
fn query_readable(h: &Hit) -> Verdict {
    if in_query(h) && !readable(h.secret()) {
        Verdict::Keep
    } else {
        Verdict::Reject
    }
}

/// Pagination cursors are opaque but not secret: `page_token`, `next_token`.
fn not_a_cursor(h: &Hit) -> Verdict {
    let name = h.text[h.start + 1..h.s_start - 1].to_ascii_lowercase();
    let cursor = [
        "page",
        "next",
        "prev",
        "continuation",
        "sync",
        "cursor",
        "pagination",
        "start",
    ]
    .iter()
    .any(|p| name.starts_with(p));
    if cursor || readable(h.secret()) {
        Verdict::Reject
    } else {
        query_described(h)
    }
}

pub(super) fn rules() -> Vec<Rule> {
    vec![
        r(
            "auth_bearer",
            "Bearer Token",
            "Authorization: Bearer <token>",
            &["authorization"],
            r#"(?i:(?:proxy-)?authorization)["']?\s*[:=]\s*["']?(?i:bearer)\s+(?P<s>[A-Za-z0-9._~+/-]{8,}=*)"#,
            0.95,
        )
        .ci()
        .back(6)
        .fwd(16384)
        .bounds(Bound::WordDash, Bound::Word),
        r(
            "auth_basic",
            "HTTP Basic Credentials",
            "Authorization: Basic <base64 user:password>",
            &["authorization"],
            r#"(?i:(?:proxy-)?authorization)["']?\s*[:=]\s*["']?(?i:basic)\s+(?P<s>[A-Za-z0-9+/]{8,}={0,2})"#,
            0.8,
        )
        .ci()
        .back(6)
        .fwd(2048)
        .bounds(Bound::WordDash, Bound::Base64)
        .check(basic_auth),
        r(
            "auth_token_scheme",
            "Access Token",
            "Authorization: Token <token>",
            &["authorization"],
            r#"(?i:(?:proxy-)?authorization)["']?\s*[:=]\s*["']?(?i:token)\s+(?P<s>[A-Za-z0-9._~+/-]{8,}=*)"#,
            0.9,
        )
        .ci()
        .back(6)
        .fwd(4096)
        .bounds(Bound::WordDash, Bound::Word),
        r(
            "auth_digest_response",
            "HTTP Digest Response",
            "Authorization: Digest … response=\"<hex>\"",
            &["authorization"],
            r#"(?i:(?:proxy-)?authorization)\s*:\s*(?i:digest)\s[^\r\n]{0,600}?(?i:response)\s*=\s*"?(?P<s>[0-9a-fA-F]{32,})"#,
            0.85,
        )
        .ci()
        .back(6)
        .fwd(900)
        .bounds(Bound::WordDash, Bound::None),
        r(
            "auth_aws4_signature",
            "AWS Signature",
            "AWS4-HMAC-SHA256 … Signature=<64 hex>",
            &["aws4-hmac-sha256"],
            r"(?i:aws4-hmac-sha256)[^\r\n]{0,600}?Signature=(?P<s>[0-9a-f]{64,})",
            0.95,
        )
        .ci()
        .fwd(900)
        .bounds(Bound::Word, Bound::Word),
        r(
            "auth_ntlm",
            "NTLM/Negotiate Token",
            "Authorization: NTLM|Negotiate <base64>",
            &["authorization"],
            r#"(?i:(?:proxy-)?authorization)["']?\s*:\s*["']?(?i:ntlm|negotiate)\s+(?P<s>[A-Za-z0-9+/]{20,}={0,2})"#,
            0.9,
        )
        .ci()
        .back(6)
        .fwd(8192)
        .bounds(Bound::WordDash, Bound::Base64),
        r(
            "bearer_token",
            "Bearer Token",
            "Bearer <20+ token chars>",
            &["bearer"],
            r"(?i:bearer)\s+(?P<s>[A-Za-z0-9._~+/-]{20,}=*)",
            0.8,
        )
        .ci()
        .fwd(16384)
        .check(check::random),
        r(
            "api_key_header",
            "API Key",
            "X-Api-Key / api-key / x-goog-api-key / Ocp-Apim-Subscription-Key: <key>",
            &["api-key", "ocp-apim-subscription-key"],
            r#"(?i:(?:x-goog-|x-)?api-key|ocp-apim-subscription-key)["']?\s*:\s*["']?(?P<s>[A-Za-z0-9._~+/=-]{8,})"#,
            0.9,
        )
        .ci()
        .back(7)
        .fwd(1024)
        .bounds(Bound::WordDash, Bound::Word),
        r(
            "auth_token_header",
            "Access Token",
            "X-Auth-Token / X-Access-Token / PRIVATE-TOKEN / X-Vault-Token / X-Shopify-Access-Token: <token>",
            &[
                "x-auth-token",
                "x-access-token",
                "private-token",
                "x-vault-token",
                "x-shopify-access-token",
            ],
            r#"(?i:x-auth-token|x-access-token|private-token|x-vault-token|x-shopify-access-token)["']?\s*:\s*["']?(?P<s>[A-Za-z0-9._~+/=-]{8,})"#,
            0.9,
        )
        .ci()
        .fwd(4096)
        .bounds(Bound::WordDash, Bound::Word),
        r(
            "cookie_header",
            "HTTP Cookie",
            "Cookie: <rest of line>",
            &["cookie"],
            r#"(?i:cookie)["']?\s*:\s*["']?(?P<s>[^\r\n"']{4,})"#,
            0.85,
        )
        .ci()
        .fwd(16384)
        .bounds(Bound::WordDash, Bound::None)
        .check(cookie_pairs),
        r(
            "set_cookie_header",
            "HTTP Cookie",
            "Set-Cookie: name=<value>",
            &["set-cookie"],
            r#"(?i:set-cookie)["']?\s*:\s*["']?[^=\s;"']{1,128}=(?P<s>[^;\r\n"']{8,})"#,
            0.8,
        )
        .ci()
        .fwd(8192)
        .bounds(Bound::WordDash, Bound::None)
        .check(described),
        r(
            "session_id",
            "Session ID",
            "PHPSESSID/JSESSIONID/session_id/sid = 16+ chars",
            &["phpsessid", "jsessionid", "sessionid", "session_id", "sessid", "connect.sid", "sid"],
            r#"(?i:phpsessid|jsessionid|session_?id|sessid|connect\.sid|sid)["']?\s*[=:]\s*["']?(?P<s>[A-Za-z0-9%._+/-]{16,})"#,
            0.75,
        )
        .ci()
        .back(8)
        .fwd(1024)
        .check(session_opaque),
        r(
            "url_userinfo_password",
            "Password in URL",
            "scheme://user:<password>@host",
            &["://"],
            r"[A-Za-z][A-Za-z0-9+.-]{0,30}://",
            0.95,
        )
        .back(32)
        .fwd(3)
        .bounds(Bound::Word, Bound::None)
        .tail(userinfo),
        r(
            "url_query_token",
            "Access Token",
            "?access_token=|reset_token=|…_token=|token=|code=… in a URL",
            &["token=", "code="],
            r#"[?&#;](?i:(?:[a-z0-9]{1,24}[_-]){0,3}token|code)=(?P<s>[^&;\s"'<>#]{8,})"#,
            0.85,
        )
        .ci()
        .back(80)
        .fwd(8192)
        .bounds(Bound::None, Bound::None)
        .check(not_a_cursor),
        r(
            "jdbc_oracle_password",
            "Password",
            "jdbc:oracle:thin:user/<password>@host",
            &["jdbc:oracle:"],
            r#"(?i:jdbc:oracle:(?:thin|oci8?)):[A-Za-z0-9_$#.]{1,128}/(?P<s>[^@\s"'<>]{1,256})@"#,
            0.9,
        )
        .ci()
        .fwd(512)
        .bounds(Bound::None, Bound::None)
        .check(described),
        r(
            "url_query_client_secret",
            "Client Secret",
            "?client_secret=… in a URL",
            &["client_secret="],
            r#"[?&#;](?i:client_secret)=(?P<s>[^&;\s"'<>#]{6,})"#,
            0.95,
        )
        .ci()
        .back(1)
        .fwd(1024)
        .bounds(Bound::None, Bound::None)
        .check(query_described),
        r(
            "url_query_key",
            "API Key",
            "?key=|api_key=|apikey=… in a URL (16+ chars)",
            &["key="],
            r#"[?&#;](?i:key|api_key|apikey|api-key|access_key|subscription-key)=(?P<s>[^&;\s"'<>#]{16,})"#,
            0.8,
        )
        .ci()
        .back(14)
        .fwd(1024)
        .bounds(Bound::None, Bound::None)
        .check(query_opaque),
        r(
            "url_query_password",
            "Password",
            "?password=|passwd=|pwd=|pass=… in a URL",
            &["password=", "passwd=", "pwd=", "pass=", "pw="],
            r#"[?&#;](?i:password|passwd|pwd|pass|pw)=(?P<s>[^&;\s"'<>#]{1,})"#,
            0.9,
        )
        .ci()
        .back(1)
        .fwd(1024)
        .bounds(Bound::None, Bound::None)
        .check(query_described),
        r(
            "url_query_signature",
            "Signature",
            "?sig=|signature=… in a URL (16+ chars)",
            &["sig=", "signature="],
            r#"[?&#;](?i:sig|signature)=(?P<s>[^&;\s"'<>#]{16,})"#,
            0.75,
        )
        .ci()
        .back(1)
        .fwd(2048)
        .bounds(Bound::None, Bound::None)
        .check(query_readable),
        r(
            "connection_string_password",
            "Password",
            "Server=…;User Id=…;Password=<value>;",
            &["password", "pwd"],
            // A quote inside the value (`P@ss'word1`) is a character of it; one right
            // before the `;` or the end closes a quoted value.
            r#"(?i:password|pwd)\s*=\s*["'{]?(?P<s>[^;"'}\r\n]+(?:'[^;"'}\s]+)*)"#,
            0.95,
        )
        .ci()
        .fwd(1024)
        .bounds(Bound::Word, Bound::None)
        .check(connection_string),
        r(
            "pgpass_line",
            "Password",
            "host:port:database:user:<password> (.pgpass)",
            &[],
            r"(?m)^[^:\s#][^:\s]{0,252}:(?:[0-9]{1,5}|\*):[^:\s]{1,63}:[^:\s]{1,63}:(?P<s>[^\r\n]{4,})",
            0.8,
        )
        .bounds(Bound::None, Bound::LineEnd)
        .check(pgpass),
        r(
            "docker_config_auth",
            "Registry Credentials",
            "\"auth\": \"<base64 user:password>\" (Docker config)",
            &["\"auth\"", "\"identitytoken\""],
            r#""(?:auth|identitytoken)"\s*:\s*"(?P<s>[A-Za-z0-9+/=._-]{8,})"#,
            0.95,
        )
        .fwd(8192)
        .bounds(Bound::None, Bound::Quote)
        .check(docker_auth),
        r(
            "npmrc_auth",
            "npm Registry Token",
            "_authToken=… / _auth=… / _password=… (.npmrc)",
            &["_authToken", "_auth", "_password"],
            r#"(?:_authToken|_auth|_password)\s*=\s*["']?(?P<s>[^\s"']{8,})"#,
            0.95,
        )
        .fwd(2048)
        .bounds(Bound::Word, Bound::None)
        .check(npmrc_line),
    ]
}
