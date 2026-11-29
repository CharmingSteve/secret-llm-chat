#!/usr/bin/env bash
set -Eeuo pipefail

readonly USER_NAME="${BEDROCK_IAM_USER:-librechat-bedrock-svc}"
readonly POLICY_NAME="LibreChatBedrockInvokeOnly"

command -v aws >/dev/null 2>&1 || {
  echo "ERROR: Install and configure the AWS CLI." >&2
  exit 1
}
command -v jq >/dev/null 2>&1 || {
  echo "ERROR: jq is required." >&2
  exit 1
}

if ! aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1; then
  echo "The Bedrock service account is already absent."
  exit 0
fi

access_keys=()
while IFS= read -r key_id; do
  [[ -n "$key_id" ]] && access_keys+=("$key_id")
done < <(
  aws iam list-access-keys --user-name "$USER_NAME" --output json |
    jq -er '.AccessKeyMetadata[].AccessKeyId // empty'
)
for key_id in "${access_keys[@]}"; do
  aws iam delete-access-key --user-name "$USER_NAME" --access-key-id "$key_id"
done
aws iam delete-user-policy --user-name "$USER_NAME" --policy-name "$POLICY_NAME" >/dev/null
aws iam delete-user --user-name "$USER_NAME" >/dev/null
echo "Removed the Bedrock service account, access keys, and inline policy."
