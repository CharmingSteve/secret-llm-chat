#!/usr/bin/env bash
set -uo pipefail

test_delete=false
case "${1:-}" in
  "") ;;
  --test-delete) test_delete=true ;;
  *) echo "Usage: $0 [--test-delete]" >&2; exit 2 ;;
esac
if (($# > 1)); then
  echo "Usage: $0 [--test-delete]" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root" || exit 1
failures=0
passes=0

pass() {
  printf 'PASS: %s\n' "$1"
  ((passes += 1))
}
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  ((failures += 1))
}

if python3 - <<'PY'
import sys
import yaml

with open("librechat.yaml", encoding="utf-8") as file:
    config = yaml.safe_load(file)

def has_guardrail(value):
    if isinstance(value, dict):
        return "guardrailConfig" in value or any(has_guardrail(item) for item in value.values())
    if isinstance(value, list):
        return any(has_guardrail(item) for item in value)
    return False

models = config.get("endpoints", {}).get("bedrock", {}).get("models", [])
if has_guardrail(config) or not models or any("anthropic.claude" in model.lower() for model in models):
    sys.exit(1)
PY
then
  pass "LibreChat configuration has no guardrailConfig or Claude model defaults"
else
  fail "Could not verify guardrail and model configuration (requires python3-yaml)"
fi

container_id() {
  docker compose ps -q --status running "$1" 2>/dev/null || true
}

api_id="$(container_id api)"
mongodb_id="$(container_id mongodb)"
ollama_id="$(container_id ollama)"
if [[ -n "$api_id" && -n "$mongodb_id" && -n "$ollama_id" ]]; then
  pass "LibreChat API, MongoDB, and Ollama containers are running"
else
  fail "API, MongoDB, and Ollama must be running before verification"
fi

container_ids=()
for service in api mongodb ollama; do
  id="$(container_id "$service")"
  [[ -n "$id" ]] && container_ids+=("$id")
done
host_container_dir="${DOCKER_CONTAINER_DIR:-/var/lib/docker/containers}"
[[ -d "$host_container_dir" ]] || fail "Docker metadata directory is not readable: $host_container_dir"
for id in "${container_ids[@]}"; do
  label="$(docker inspect -f '{{.Name}}' "$id" 2>/dev/null || echo unknown)"
  driver="$(docker inspect -f '{{.HostConfig.LogConfig.Type}}' "$id" 2>/dev/null || echo inspection-failed)"
  if [[ "$driver" == "none" ]]; then
    pass "$label uses Docker log driver 'none'"
  else
    fail "$label uses Docker log driver '$driver'"
  fi
  if ! find "$host_container_dir" -path "*/$id/*-json.log" -print -quit 2>/dev/null | grep -q .; then
    pass "$label has no persistent JSON container log"
  else
    fail "$label has a persistent JSON container log"
  fi
done

if [[ -n "$api_id" ]]; then
  for expected in DEBUG_LOGGING=false DEBUG_CONSOLE=false LOG_TO_FILE=false SEARCH=false; do
    if docker exec "$api_id" printenv 2>/dev/null | grep -qxF "$expected"; then
      pass "API environment contains $expected"
    else
      fail "API environment does not contain $expected"
    fi
  done
  for path in /app/api/logs /app/client/public/images; do
    fs_type="$(docker exec "$api_id" sh -c \
      "awk '\$5 == \"$path\" { for (i = 7; i <= NF; i++) if (\$i == \"-\") { print \$(i + 1); exit } }' /proc/self/mountinfo" \
      2>/dev/null || true)"
    if [[ "$fs_type" == "tmpfs" ]]; then
      pass "$path is mounted on tmpfs"
    else
      fail "$path is not mounted on tmpfs"
    fi
  done
  app_log_count="$(docker exec "$api_id" sh -c \
    'find /app/api/logs -type f \( -name "*.log" -o -name "*.json" \) -print 2>/dev/null | wc -l' \
    2>/dev/null | tr -d '[:space:]' || true)"
  if [[ "$app_log_count" == "0" ]]; then
    pass "/app/api/logs contains no .log or .json files"
  else
    fail "/app/api/logs contains $app_log_count log/json files"
  fi
else
  fail "Cannot verify API logs because the api container is unavailable"
fi

secondary_images="$(docker ps --format '{{.Names}} {{.Image}}' 2>/dev/null |
  grep -Ei 'meili(search)?|pgvector|vectordb|qdrant|weaviate|chroma' || true)"
if [[ -z "$secondary_images" ]]; then
  pass "No secondary search or vector database is running"
else
  fail "A secondary search/history container is running"
fi

expected_collections=' actions agents assistants balances bans bookmarks conversations credentials files groups keys messages migrations presets projects prompts roles sessions sharedlinks tenants tokens toolcalls transactions users '
if [[ -n "$mongodb_id" ]]; then
  collections="$(docker exec "$mongodb_id" mongosh --quiet LibreChat --eval \
    'db.getCollectionNames().sort().forEach((name) => print(name))' 2>/dev/null || true)"
  unexpected=false
  while IFS= read -r collection; do
    [[ -z "$collection" ]] && continue
    if [[ "$expected_collections" != *" $collection "* ]] || [[ "$collection" =~ (audit|analytics|log|event|history|trace) ]]; then
      fail "Unexpected MongoDB collection detected: $collection"
      unexpected=true
    fi
  done <<<"$collections"
  [[ "$unexpected" == false && -n "$collections" ]] &&
    pass "MongoDB collections contain no unexpected audit/analytics/history collection"
  [[ -n "$collections" ]] || fail "Could not enumerate MongoDB collections"
else
  fail "Cannot verify MongoDB collections"
fi

mount_source="$(findmnt -no SOURCE -T /mnt/secure-chat 2>/dev/null || true)"
mount_target="$(findmnt -no TARGET -T /mnt/secure-chat 2>/dev/null || true)"
mount_type=""
[[ -n "$mount_source" ]] && mount_type="$(lsblk -no TYPE "$mount_source" 2>/dev/null | head -n 1 || true)"
if [[ "$mount_target" == "/mnt/secure-chat" && "$mount_type" == "crypt" && "$mount_source" == "/dev/mapper/secure_chat" ]]; then
  pass "/mnt/secure-chat is backed by the secure_chat dm-crypt mapping"
else
  fail "/mnt/secure-chat is not an active secure_chat dm-crypt mount"
fi

if $test_delete && [[ -n "$mongodb_id" ]]; then
  marker="zero-retention-canary-$(cat /proc/sys/kernel/random/uuid)"
  quoted_marker="$(printf '%q' "$marker")"
  if docker exec "$mongodb_id" mongosh --quiet LibreChat --eval \
    "const marker=$quoted_marker; db.conversations.insertOne({conversationId:marker,marker,user:marker,title:marker}); db.messages.insertOne({conversationId:marker,messageId:marker,marker,text:marker});" \
    >/dev/null 2>&1; then
    pass "Deletion canary was inserted into conversations and messages"
  else
    fail "Could not insert deletion canary"
  fi
  if docker exec "$mongodb_id" mongosh --quiet LibreChat --eval \
    "const marker=$quoted_marker; const c=db.conversations.deleteMany({marker}); const m=db.messages.deleteMany({marker}); if(c.deletedCount!==1||m.deletedCount!==1) quit(1);" \
    >/dev/null 2>&1; then
    pass "Deletion canary was removed through deleteMany"
  else
    fail "Could not delete both canary records"
  fi
  compact_ok=true
  for collection in messages conversations; do
    if ! docker exec "$mongodb_id" mongosh --quiet LibreChat --eval \
      "const r=db.runCommand({compact:'$collection',force:true}); if(!r.ok) quit(1);" \
      >/dev/null 2>&1; then
      fail "MongoDB compaction failed for $collection"
      compact_ok=false
    fi
  done
  $compact_ok && pass "MongoDB compact completed for both chat collections"
  count="$(docker exec "$mongodb_id" mongosh --quiet LibreChat --eval \
    "const marker=$quoted_marker; print(db.conversations.countDocuments({marker})+db.messages.countDocuments({marker}));" \
    2>/dev/null || true)"
  if [[ "$count" == "0" ]]; then
    pass "MongoDB canary count is zero"
  else
    fail "MongoDB still contains canary records"
  fi
  data_dir=/mnt/secure-chat/mongodb
  if [[ -d "$data_dir" ]] && find "$data_dir" -type f -name '*.wt' -print -quit | grep -q .; then
    if find "$data_dir" -type f -name '*.wt' -print0 |
      xargs -0 -r grep -aFl -- "$marker" >/dev/null 2>&1; then
      fail "WiredTiger files still contain the raw canary marker"
    else
      pass "WiredTiger files do not contain the raw canary marker after compaction"
    fi
  else
    fail "Cannot scan WiredTiger .wt files under $data_dir"
  fi
elif $test_delete; then
  fail "Cannot run deletion test because MongoDB is unavailable"
fi

log_target="$(findmnt -no TARGET -T /var/log 2>/dev/null || true)"
log_fstype="$(findmnt -no FSTYPE -T /var/log 2>/dev/null || true)"
if [[ "$log_target" == "/var/log" && "$log_fstype" == "tmpfs" ]]; then
  pass "/var/log is mounted directly on tmpfs"
else
  fail "/var/log is persistent or not mounted directly on tmpfs"
fi
disk_swap="$(swapon --show=NAME,TYPE --noheadings 2>/dev/null |
  awk '$2 != "zram" && $1 !~ "^/dev/zram" {print}' || true)"
if [[ -z "$disk_swap" ]]; then
  pass "No disk-backed swap is active"
else
  fail "Disk-backed swap is active"
fi

printf '\nVerification summary: %d passed, %d failed.\n' "$passes" "$failures"
((failures == 0))
