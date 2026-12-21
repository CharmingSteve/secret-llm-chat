#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly USER_NAME="${BEDROCK_IAM_USER:-librechat-bedrock-svc}"
readonly ROLE_NAME="${BEDROCK_IAM_ROLE:-librechat-pi-bedrock}"
readonly POLICY_NAME="LibreChatBedrockInvokeOnly"
[[ "$USER_NAME" =~ ^[A-Za-z0-9+=,.@_-]{1,64}$ && "$ROLE_NAME" =~ ^[A-Za-z0-9+=,.@_-]{1,64}$ ]] || {
  echo "ERROR: IAM user and role names contain invalid characters." >&2
  exit 1
}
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

printf 'Available configured-provider models in %s:\n' "$region"
aws bedrock list-foundation-models --region "$region" --output json |
  jq -r '.modelSummaries[] |
    select(.providerName == "Anthropic" or .providerName == "Amazon" or .providerName == "Mistral AI" or .providerName == "DeepSeek" or .providerName == "Qwen" or .providerName == "Z.AI" or .providerName == "OpenAI" or .providerName == "MiniMax" or .providerName == "Moonshot AI") |
    select(.modelLifecycle.status == "ACTIVE") |
    [.modelId, .modelName] | @tsv'
printf '%s\n' \
  'Review model pricing and license terms, then use an authorized admin identity' \
  'to invoke each chosen model in the Bedrock console to initiate any subscription.' \
  'The runtime service user is not granted Marketplace subscription permissions.'

policy_document="$(sed \
  -e "s/\${BEDROCK_AWS_DEFAULT_REGION}/${region}/g" \
  -e "s/\${BEDROCK_AWS_ACCOUNT_ID}/${account_id}/g" \
  "$POLICY_FILE")"
tmp_policy="$(mktemp)"
tmp_trust="$(mktemp)"
tmp_assume="$(mktemp)"
tmp_error="$(mktemp)"
trap 'rm -f "$tmp_policy" "$tmp_trust" "$tmp_assume" "$tmp_error"' EXIT
printf '%s\n' "$policy_document" >"$tmp_policy"
jq -e . "$tmp_policy" >/dev/null

user_exists="$(aws iam list-users --query "Users[?UserName=='$USER_NAME'].UserName | [0]" --output text)"
if [[ "$user_exists" == "None" ]]; then
  aws iam create-user --user-name "$USER_NAME" >/dev/null
fi
user_arn="arn:aws:iam::${account_id}:user/${USER_NAME}"
role_arn="arn:aws:iam::${account_id}:role/${ROLE_NAME}"
jq -n --arg user "$user_arn" \
  '{Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{AWS:$user},Action:"sts:AssumeRole"}]}' >"$tmp_trust"
jq -n --arg role "$role_arn" \
  '{Version:"2012-10-17",Statement:[{Effect:"Allow",Action:"sts:AssumeRole",Resource:$role}]}' >"$tmp_assume"

role_exists="$(aws iam list-roles --query "Roles[?RoleName=='$ROLE_NAME'].RoleName | [0]" --output text)"
if [[ "$role_exists" == "None" ]]; then
  created=false
  for attempt in 1 2 3 4 5; do
    if aws iam create-role --role-name "$ROLE_NAME" \
      --assume-role-policy-document "file://$tmp_trust" > /dev/null 2>"$tmp_error"; then
      created=true
      break
    fi
    if ! grep -q 'Invalid principal in policy' "$tmp_error" || [[ "$attempt" == 5 ]]; then
      cat "$tmp_error" >&2
      exit 1
    fi
    printf 'Waiting for IAM user propagation (attempt %s of 5).\n' "$attempt" >&2
    sleep 3
  done
  [[ "$created" == true ]] || exit 1
else
  aws iam update-assume-role-policy --role-name "$ROLE_NAME" \
    --policy-document "file://$tmp_trust"
fi
aws iam put-role-policy --role-name "$ROLE_NAME" --policy-name "$POLICY_NAME" \
  --policy-document "file://$tmp_policy"
aws iam put-user-policy --user-name "$USER_NAME" --policy-name "AssumeLibreChatBedrockRole" \
  --policy-document "file://$tmp_assume"

printf 'Configured IAM user %s and Bedrock role %s in %s.\n' "$USER_NAME" "$ROLE_NAME" "$region"
printf '%s\n' 'Create and transfer an access key securely; it is not printed by this script.'
