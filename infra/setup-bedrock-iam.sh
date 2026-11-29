#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly USER_NAME="${BEDROCK_IAM_USER:-librechat-bedrock-svc}"
readonly POLICY_NAME="LibreChatBedrockInvokeOnly"
POLICY_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/iam-policy-bedrock.json"
readonly POLICY_FILE

command -v aws >/dev/null 2>&1 || {
  echo "ERROR: Install the AWS CLI and configure administrator credentials." >&2
  exit 1
}
command -v jq >/dev/null 2>&1 || {
  echo "ERROR: jq is required." >&2
  exit 1
}
account_id="$(aws sts get-caller-identity --query Account --output text)"
readonly account_id
readonly region="${BEDROCK_AWS_DEFAULT_REGION:-$(aws configure get region)}"
[[ "$region" != "None" && -n "$region" ]] || {
  echo "ERROR: Set BEDROCK_AWS_DEFAULT_REGION or configure an AWS region." >&2
  exit 1
}

policy_document="$(sed \
  -e "s/\${AWS_ACCOUNT_ID}/${account_id}/g" \
  -e "s/\${BEDROCK_AWS_DEFAULT_REGION}/${region}/g" \
  "$POLICY_FILE")"
tmp_policy="$(mktemp)"
trap 'rm -f "$tmp_policy"' EXIT
printf '%s\n' "$policy_document" >"$tmp_policy"
jq -e . "$tmp_policy" >/dev/null

if ! aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1; then
  aws iam create-user --user-name "$USER_NAME" >/dev/null
fi
aws iam put-user-policy \
  --user-name "$USER_NAME" \
  --policy-name "$POLICY_NAME" \
  --policy-document "file://$tmp_policy" >/dev/null

access_key_count="$(aws iam list-access-keys --user-name "$USER_NAME" \
  --query 'length(AccessKeyMetadata)' --output text)"
if ((access_key_count == 0)); then
  credentials_json="$(aws iam create-access-key --user-name "$USER_NAME")"
  access_key="$(jq -er '.AccessKey.AccessKeyId' <<<"$credentials_json")"
  secret_key="$(jq -er '.AccessKey.SecretAccessKey' <<<"$credentials_json")"
  unset credentials_json
  printf '\nPaste these one-time values into the Pi-only .env; they are never written here.\n'
  printf '\nBEDROCK_AWS_ACCESS_KEY_ID=%s\nBEDROCK_AWS_SECRET_ACCESS_KEY=%s\n\n' "$access_key" "$secret_key"
  unset access_key secret_key
elif ((access_key_count == 1)); then
  printf 'IAM user and policy are configured; one access key already exists and cannot be shown again.\n'
else
  echo "ERROR: More than one access key exists; remove the obsolete key before continuing." >&2
  exit 1
fi

printf 'Set BEDROCK_AWS_DEFAULT_REGION=%s, enable required models, and verify Bedrock model invocation logging is OFF.\n' "$region"
