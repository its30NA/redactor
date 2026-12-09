#!/usr/bin/env bash
# Fail unless a release tag is well formed and matches every version in the tree.
#
# Usage: tools/release/check-version.sh <tag> [repo-root]      (for example v2.0.0)
# Checks: the tag is vMAJOR.MINOR.PATCH with an optional -prerelease suffix, and equals the
# workspace version in Cargo.toml, app/src-tauri/tauri.conf.json and app/ui/package.json, the
# version of every workspace package in Cargo.lock, the root version in
# app/ui/package-lock.json (top-level field and packages[""]), and the newest release in the
# Flatpak metainfo (the first <release> in packaging/flatpak/io.github.its30na.redactor.metainfo.xml,
# the version Flatpak and software centres show). Every <release version="V" date="D"> in the
# metainfo must also match a CHANGELOG.md heading `## [V] - D`: software centres show the
# metainfo's date, the release notes the CHANGELOG's.
set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "usage: $0 <tag> [repo-root]" >&2
  exit 2
fi

tag="$1"
root="${2:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

if ! [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
  echo "tag '$tag' is not of the form vMAJOR.MINOR.PATCH[-prerelease]" >&2
  exit 1
fi
version="${tag#v}"

# First `version = "..."` line inside [workspace.package].
cargo_version="$(awk '
  /^\[workspace\.package\]/ { in_pkg = 1; next }
  /^\[/ { in_pkg = 0 }
  in_pkg && /^version[[:space:]]*=/ { gsub(/.*=[[:space:]]*"|".*/, ""); print; exit }
' "$root/Cargo.toml")"
tauri_version="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$root/app/src-tauri/tauri.conf.json" | head -n1)"
ui_version="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$root/app/ui/package.json" | head -n1)"

# app/ui/package-lock.json (lockfile v3, two-space indent): the top-level "version" and the
# "version" of the root entry packages[""].
ui_lock_top="$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$root/app/ui/package-lock.json" | head -n1)"
ui_lock_root="$(awk '
  /^    "": \{/ { in_root = 1; next }
  in_root && /^    \}/ { exit }
  in_root && /^      "version":/ { gsub(/.*:[[:space:]]*"|".*/, ""); print; exit }
' "$root/app/ui/package-lock.json")"

status=0
check() {
  if [ "$2" != "$version" ]; then
    echo "version mismatch: $1 is '$2', the tag says '$version'" >&2
    status=1
  fi
}
check "Cargo.toml [workspace.package]" "$cargo_version"
check "app/src-tauri/tauri.conf.json" "$tauri_version"
check "app/ui/package.json" "$ui_version"
check "app/ui/package-lock.json (top level)" "$ui_lock_top"
check "app/ui/package-lock.json (packages[\"\"])" "$ui_lock_root"

# The metainfo's <release ...> start tags, one per line (attributes in any order, over one or
# more lines). AppStream lists releases newest first; the first one's version attribute.
metainfo=packaging/flatpak/io.github.its30na.redactor.metainfo.xml
releases="$(tr '\n' ' ' 2>/dev/null < "$root/$metainfo" | grep -o '<release[[:space:]][^>]*>' || true)"
attr() { printf '%s' "$1" | sed -n "s/.*[[:space:]]$2=\"\\([^\"]*\\)\".*/\\1/p"; }
metainfo_version="$(attr "$(printf '%s\n' "$releases" | head -n1)" version)"
check "$metainfo (newest <release>)" "$metainfo_version"

# Each <release> and the date of its version's `## [V] - D` heading in CHANGELOG.md.
changelog=CHANGELOG.md
release_dates=0
if [ ! -f "$root/$changelog" ]; then
  echo "$changelog not found" >&2
  status=1
else
  while IFS= read -r element; do
    [ -n "$element" ] || continue
    rel_version="$(attr "$element" version)"
    rel_date="$(attr "$element" date)"
    if [ -z "$rel_version" ] || [ -z "$rel_date" ]; then
      echo "$metainfo: $element needs both a version and a date" >&2
      status=1
      continue
    fi
    # "=<date>" for the first heading `## [V]` (the date after " - ", empty when none); nothing
    # when CHANGELOG.md has no heading for V.
    log_date="$(awk -v head="## [$rel_version]" '
      index($0, head) == 1 {
        rest = substr($0, length(head) + 1)
        sub(/^[[:space:]]*-[[:space:]]*/, "", rest)
        sub(/[[:space:]]+$/, "", rest)
        print "=" rest
        exit
      }
    ' "$root/$changelog")"
    if [ -z "$log_date" ]; then
      echo "date mismatch: $metainfo dates $rel_version $rel_date, $changelog has no '## [$rel_version] - <date>' heading" >&2
      status=1
    elif [ "${log_date#=}" != "$rel_date" ]; then
      echo "date mismatch: $metainfo dates $rel_version $rel_date, $changelog dates it '${log_date#=}'" >&2
      status=1
    else
      release_dates=$((release_dates + 1))
    fi
  done <<< "$releases"
fi

# Workspace packages are the members whose manifest says `version.workspace = true`; each must
# appear exactly once in Cargo.lock with the tag's version.
members=()
for manifest in "$root"/crates/*/Cargo.toml "$root/app/src-tauri/Cargo.toml"; do
  [ -f "$manifest" ] || continue
  grep -q '^version\.workspace[[:space:]]*=[[:space:]]*true' "$manifest" || continue
  members+=("$(sed -n 's/^name[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -n1)")
done
if [ "${#members[@]}" -eq 0 ]; then
  echo "no workspace packages with version.workspace = true found" >&2
  status=1
fi
for name in "${members[@]}"; do
  lock_versions="$(awk -v want="name = \"$name\"" '
    $0 == want { getline; if ($1 == "version") { gsub(/"/, "", $3); print $3 } }
  ' "$root/Cargo.lock")"
  count="$(printf '%s' "$lock_versions" | grep -c . || true)"
  if [ "$count" -ne 1 ]; then
    echo "Cargo.lock: expected one entry for workspace package '$name', found $count" >&2
    status=1
    continue
  fi
  check "Cargo.lock ($name)" "$lock_versions"
done

if [ "$status" -eq 0 ]; then
  echo "tag $tag matches all versions (${#members[@]} workspace packages in Cargo.lock), and the" \
    "$release_dates release dates in the metainfo match $changelog"
fi
exit "$status"
