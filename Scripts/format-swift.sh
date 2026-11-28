#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if [ "$#" -gt 1 ]; then
  echo 'usage: format-swift.sh [format|check]' >&2
  exit 2
fi
case "${1:-format}" in
  format) set -- format --in-place ;;
  check) set -- lint --strict ;;
  *) echo 'usage: format-swift.sh [format|check]' >&2; exit 2 ;;
esac

# The swift-format pinned in mise.toml, locally and on CI: other installs
# (Xcode's, Homebrew's, another mise toolchain) can format differently.
pinned=$(sed -n 's|^"spm:swiftlang/swift-format" = "\([^"]*\)".*|\1|p' mise.toml 2>/dev/null) ||
  pinned=
if [ -z "$pinned" ]; then
  echo 'format-swift.sh: mise.toml does not pin swift-format' >&2
  exit 2
fi
formatter=$(mise which swift-format 2>/dev/null) || formatter=
version=$([ -n "$formatter" ] && "$formatter" --version 2>/dev/null) || version=
if [ "$version" != "$pinned" ]; then
  echo "format-swift.sh: swift-format $pinned is required (found ${version:-none});" \
    'run `mise install`' >&2
  exit 2
fi

file_list=$(mktemp "${TMPDIR:-/tmp}/swiftty-format.XXXXXX")
trap 'rm -f "$file_list"' EXIT
trap 'exit 1' HUP INT TERM
# Generated Unicode and Blowfish tables retain their generator's formatting.
# Finish discovery before a formatter can consume a partial file list.
if rg --files -0 Sources Tests Scripts -g '*.swift' \
  -g '!Tables.swift' -g '!KittyDiacritics.swift' -g '!BlowfishTables.swift' -g '!GraphemeBreakTables.swift' -g '!GraphemeBreakTestData.swift' \
  > "$file_list"; then
  :
else
  discovery_status=$?
  # rg reports 1 for no matches; an empty tree still checks Package.swift.
  if [ "$discovery_status" -ne 1 ] || [ -s "$file_list" ]; then
    exit "$discovery_status"
  fi
fi
if [ -s "$file_list" ]; then
  xargs -0 "$formatter" "$@" --configuration .swift-format < "$file_list"
fi
"$formatter" "$@" --configuration .swift-format Package.swift
