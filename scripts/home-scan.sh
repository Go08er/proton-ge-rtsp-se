#!/usr/bin/env bash
# home-scan.sh TREE HOME HOST
# Privacy scan of a kit or evidence tree. Prints one "form count" line per spelling: the number of files under TREE
# that hold HOME (forward-slash, backslash, escaped-backslash and UTF-16LE spellings), HOST (8-bit and UTF-16LE) or
# any other user home directory. A clean tree prints 0 on every line. Read only; the tree is never changed.
# Unit test: tests/tooling/test_home_scan.py (synthetic HOME and HOST values only).
set -uo pipefail

[[ $# -eq 3 && -d "$1" && -n "$2" && -n "$3" ]] || {
  printf 'Usage: %s TREE HOME HOST\n' "${0##*/}" >&2
  exit 2
}
tree="$1"
home="$2"
host="$3"

utf16le_pattern() {
  python3 -I -c 'import re, sys; print("".join(re.escape(c) + "\\x00" for c in sys.argv[1]))' "$1"
}

count_fixed() {
  { grep -rlaF -- "$1" "$tree" || true; } | wc -l
}

count_pcre() {
  { LC_ALL=C grep -rlaP -- "$1" "$tree" || true; } | wc -l
}

printf 'home-forward %s\n' "$(count_fixed "$home")"
printf 'home-backslash %s\n' "$(count_fixed "${home//\//\\}")"
printf 'home-escaped %s\n' "$(count_fixed "${home//\//\\\\}")"
printf 'home-utf16le %s\n' "$(count_pcre "$(utf16le_pattern "$home")")"
printf 'host-8bit %s\n' "$(count_fixed "$host")"
printf 'host-utf16le %s\n' "$(count_pcre "$(utf16le_pattern "$host")")"
# Any other user home directory except the public CI runner root; the prefix is built so this file holds no literal home path.
unix_home="/$(printf '%s' home)/"
printf 'other-home %s\n' "$(count_pcre "(?<![A-Za-z0-9._-])${unix_home}(?!runner/work/)[A-Za-z0-9_.-]+")"
