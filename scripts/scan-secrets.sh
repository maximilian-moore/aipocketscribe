#!/usr/bin/env bash
# Scan git history and tracked files for secret-shaped strings.
# - Uses `grep -e` so patterns starting with `--` work on macOS BSD grep.
# - Scans full git history for high-confidence token/key/connection-string patterns.
# - Scans tracked files, including docs, for quoted credential
#   literals, filtering only test files and obvious placeholder strings so
#   normal code assignments (e.g. `api_key = request.headers[...]`) and test
#   fixtures do not cause false positives.
# A safety net, not a guarantee - use gitleaks as well if you can install it.

set -uo pipefail
echo "Scanning full git history for likely secrets..."
echo

HISTORY_PATTERNS=(
  'sk-ant-[A-Za-z0-9_-]{20,}'
  'sk-[A-Za-z0-9]{32,}'
  'ghp_[A-Za-z0-9]{30,}'
  'github_pat_[A-Za-z0-9_]{30,}'
  'AKIA[0-9A-Z]{16}'
  'AIza[0-9A-Za-z_-]{30,}'
  'xox[baprs]-[A-Za-z0-9-]{10,}'
  'eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}'
  '-----BEGIN [A-Z ]*PRIVATE KEY-----'
  'postgres(ql)?://[^:]+:[^@]+@'
  'mongodb(\+srv)?://[^:]+:[^@]+@'
)

FOUND=0
for p in "${HISTORY_PATTERNS[@]}"; do
  HITS=$(git log -p --all 2>/dev/null | grep -nEi -e "$p" | grep -v '\.example' | head -5)
  if [ -n "$HITS" ]; then
    FOUND=1
    echo "POSSIBLE MATCH (history) [$p]"
    echo "$HITS" | cut -c1-160
    echo
  fi
done

GENERIC_PATTERN='(password|passwd|secret|api_key|apikey|access_token)["'\'' ]*[:=]["'\'' ]*["'\''][^"'\'' ,;)}$]{8,}["'\'']'
TRACKED_HITS=$(git grep -nEi -e "$GENERIC_PATTERN" -- \
  ':!*.example' ':!**/test_*.py' ':!**/*_test.dart' \
  2>/dev/null | grep -Eiv 'autocomplete|your_secret|placeholder|example|changeme' | head -10)
if [ -n "$TRACKED_HITS" ]; then
  FOUND=1
  echo "POSSIBLE MATCH (tracked files) [$GENERIC_PATTERN]"
  echo "$TRACKED_HITS" | cut -c1-160
  echo
fi

echo "--- Files ever committed that look sensitive ---"
git log --all --pretty=format: --name-only 2>/dev/null | sort -u \
  | grep -Ei '(^|/)\.env($|\.)|\.pem$|\.p12$|\.pfx$|id_rsa|\.key$|(^|/)credentials\.json$|(^|/)secrets?\.(json|ya?ml)$' \
  | grep -v '\.example' || echo "(none)"
echo

# Signing material is a secret even when the file is empty: a keystore,
# provisioning profile, or key.properties in history, in HEAD, or in the index
# is already a leak. Match names only, so a test fixture cannot hide behind
# the content filters above.
SIGNING_NAME='\.jks$|\.keystore$|\.p12$|\.mobileprovision$|\.cer$|(^|/)key\.properties$'
SIGNING_HITS=$(
  {
    git log --all --pretty=format: --name-only 2>/dev/null
    git ls-files 2>/dev/null
    git diff --cached --name-only 2>/dev/null
  } | grep -Ei -e "$SIGNING_NAME" | sort -u
) || true
if [ -n "$SIGNING_HITS" ]; then
  FOUND=1
  echo "SIGNING ARTIFACT (history, tracked, or staged)"
  echo "$SIGNING_HITS"
  echo
fi

if [ "$FOUND" -eq 1 ]; then
  echo "RESULT: possible secrets found."
  echo "ROTATE every affected credential at its source before doing anything else."
  echo "Deleting the commit does not un-leak it. Rotation does."
  exit 1
fi
echo "RESULT: no obvious secrets found. This is not a guarantee - review manually too."
