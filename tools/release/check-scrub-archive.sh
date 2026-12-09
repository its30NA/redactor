#!/usr/bin/env bash
# Check a packaged scrub archive (Linux and macOS) against the README's install steps:
#   - the archive unpacks into one folder, scrub-<tag>-<target>/, holding scrub, LICENSE and
#     THIRD_PARTY_NOTICES.md;
#   - the README's install lines for its platform (the `# Linux` or `# macOS` lines under
#     "Install `scrub`"), run with the version filled in, install that scrub, and it prints the
#     version.
#
# Usage: tools/release/check-scrub-archive.sh <tag> <target-triple> <archive> [runner-prefix...]
# A runner prefix runs the installed binary through another program, for example `arch -x86_64`.
# SCRUB_CHECK_NO_RUN=1 checks everything but running the binary (for a binary this machine
# cannot execute).
#
# The lines run in an empty temporary folder with a temporary HOME. On macOS the destination
# /usr/local/bin is replaced by a temporary folder, the Intel archive name is used for the
# x86_64 target (the README shows the Apple silicon one), and the `xattr` line is skipped: it is
# only for a download macOS has quarantined.
set -euo pipefail

if [ "$#" -lt 3 ]; then
  echo "usage: $0 <tag> <target-triple> <archive> [runner-prefix...]" >&2
  exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tag="$1"
target="$2"
archive="$3"
shift 3
name="scrub-$tag-$target"
version="${tag#v}"

fail() {
  echo "check-scrub-archive: $*" >&2
  exit 1
}

[ "$tag" != "$version" ] || fail "tag '$tag' does not start with v"
[ -f "$archive" ] || fail "missing archive: $archive"
[ "$(basename "$archive")" = "$name.tar.gz" ] || fail "archive is not named $name.tar.gz: $archive"

case "$target" in
  *-linux-*) platform=Linux ;;
  *-apple-darwin) platform=macOS ;;
  *) fail "no README install lines for target $target" ;;
esac

# 1. Layout: every entry is inside the one folder, and the folder holds what the README says.
entries="$(tar -tzf "$archive")"
while IFS= read -r entry; do
  case "$entry" in
    "$name"/*) ;;
    *) fail "entry outside $name/: $entry" ;;
  esac
done <<<"$entries"
for f in scrub LICENSE THIRD_PARTY_NOTICES.md; do
  grep -qxF -- "$name/$f" <<<"$entries" || fail "the archive has no $name/$f"
done

# 2. The README's install lines for this platform: in the first bash block after the
#    "### Install `scrub`" heading, from the `# <platform>` comment up to the next blank line.
lines="$(awk -v platform="$platform" '
  /^### Install `scrub`$/ { in_section = 1; next }
  in_section && /^### / { exit }
  in_section && !in_block && /^```bash$/ { in_block = 1; next }
  in_block && /^```$/ { exit }
  in_block && taking && /^$/ { exit }
  in_block && taking { print }
  in_block && index($0, "# " platform) == 1 { taking = 1 }
' "$root/README.md")"
[ -n "$lines" ] || fail "README.md has no '# $platform' install lines under '### Install \`scrub\`'"

home="$(mktemp -d)"
work="$(mktemp -d)"
bindir="$(mktemp -d)"
trap 'rm -rf "$home" "$work" "$bindir"' EXIT

mac_bin=/usr/local/bin
script=""
while IFS= read -r line; do
  case "$line" in
    xattr\ *) continue ;;
  esac
  line="${line//<version>/$version}"
  if [ "$platform" = macOS ]; then
    line="${line//aarch64-apple-darwin/$target}"
    line="${line//"$mac_bin"/$bindir}"
  fi
  script+="$line"$'\n'
done <<<"$lines"

grep -qF -- "$name.tar.gz" <<<"$script" || fail "the README's $platform lines do not unpack $name.tar.gz"

cp "$archive" "$work/"
echo "running the README's $platform install lines in $work:"
printf '%s' "$script" | sed 's/^/  /'
(cd "$work" && HOME="$home" bash -euo pipefail -c "$script") ||
  fail "the README's $platform install lines failed"

# 3. The installed scrub is the archive's, executable, and prints the version.
if [ "$platform" = Linux ]; then
  installed="$home/.local/bin/scrub"
else
  installed="$bindir/scrub"
fi
[ -f "$installed" ] || fail "nothing was installed at $installed"
[ -x "$installed" ] || fail "$installed is not executable"
cmp -s "$installed" "$work/$name/scrub" || fail "$installed is not the archive's scrub"

if [ "${SCRUB_CHECK_NO_RUN:-}" = 1 ]; then
  echo "archive check passed (binary not run): $name.tar.gz"
  exit 0
fi
out="$("$@" "$installed" version)"
case "$out" in
  "scrub $version" | "scrub $version "*) ;;
  *) fail "installed scrub prints '$out', expected 'scrub $version ...'" ;;
esac
echo "archive check passed: $out"
