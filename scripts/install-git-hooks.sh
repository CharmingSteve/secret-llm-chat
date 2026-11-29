#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(git rev-parse --show-toplevel)"
hook_path="$repo_root/.git/hooks/pre-commit"

cat >"$hook_path" <<'HOOK'
#!/usr/bin/env bash
set -Eeuo pipefail

blocked_files="$(
  git diff --cached --name-only --diff-filter=ACMR |
    grep -E '(^|/)\.env$|(^|/)\.credentials|\.credentials$|(^|/)\.runner$' || true
)"
tracked_env="$(git ls-files | grep -E '(^|/)\.env$' || true)"
if [[ -n "$blocked_files" || -n "$tracked_env" ]]; then
  echo "ERROR: Refusing to commit credential or runner state:" >&2
  printf '%s\n' "$blocked_files" "$tracked_env" | sed '/^$/d' >&2
  exit 1
fi

staged_patch="$(
  git diff --cached --no-ext-diff --unified=0 --diff-filter=ACMR |
    grep '^+' |
    grep -v '^+++ ' || true
)"
if grep -Eq '(AKIA|ASIA)[0-9A-Z]{16}|-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY-----' <<<"$staged_patch"; then
  echo "ERROR: AWS access key or private key material was found in staged changes." >&2
  exit 1
fi
HOOK

chmod 700 "$hook_path"
printf 'Installed pre-commit secret guard at %s\n' "$hook_path"
