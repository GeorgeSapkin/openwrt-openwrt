#!/usr/bin/env bash
set -euo pipefail

while IFS= read -r -d '' file; do
  case "${file##*/}" in
    Makefile) ;;
    *) continue ;;
  esac

  # Skip deletions
  [ -f "$file" ] || continue

  # Skip if PKG_RELEASE is already touched in the unstaged diff
  if git diff -U0 -- "$file" | grep -qE '^[+-][[:space:]]*PKG_RELEASE[[:space:]]*[:?+]?='; then
    continue
  fi

  python3 - "$file" <<'PY'
import re, sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8", newline="") as f:
    content = f.read()

pattern = re.compile(r'^([ \t]*PKG_RELEASE[ \t]*[:?+]?=[ \t]*)(\d+)([ \t]*(?:#.*)?)$', re.M)
match = pattern.search(content)
if not match:
    sys.exit(0)

prefix, num, suffix = match.groups()
bumped = f"{prefix}{int(num) + 1}{suffix}"
updated = content[:match.start()] + bumped + content[match.end():]

with open(path, "w", encoding="utf-8", newline="") as f:
    f.write(updated)

print(f"Bumped PKG_RELEASE in {path}: {num} -> {int(num) + 1}")
PY
done < <(git diff --name-only -z --diff-filter=AMR)
