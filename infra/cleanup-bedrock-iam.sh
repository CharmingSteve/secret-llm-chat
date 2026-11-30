#!/usr/bin/env bash
set -Eeuo pipefail

readonly USER_NAME="${BEDROCK_IAM_USER:-librechat-bedrock-svc}"
readonly ROLE_NAME="${BEDROCK_IAM_ROLE:-librechat-pi-bedrock}"
readonly POLICY_NAME="LibreChatBedrockInvokeOnly"

command -v aws >/dev/null 2>&1 || {
  echo "ERROR: Install and configure the AWS CLI." >&2
  exit 1
}
command -v jq >/dev/null 2>&1 || {
  echo "ERROR: jq is required." >&2
  exit 1
}

[[ "$USER_NAME" =~ ^[A-Za-z0-9+=,.@_-]{1,64}$ && "$ROLE_NAME" =~ ^[A-Za-z0-9+=,.@_-]{1,64}$ ]] || {
  echo "ERROR: IAM user and role names contain invalid characters." >&2
  exit 1
}

user_exists="$(aws iam list-users --query "Users[?UserName=='$USER_NAME'].UserName | [0]" --output text)"
if [[ "$user_exists" != "None" ]]; then
  access_keys="$(aws iam list-access-keys --user-name "$USER_NAME" --output json | jq -r '.AccessKeyMetadata[].AccessKeyId')"
  while IFS= read -r key_id; do
    [[ -n "$key_id" ]] || continue
    aws iam delete-access-key --user-name "$USER_NAME" --access-key-id "$key_id"
  done <<<"$access_keys"
  policies="$(aws iam list-user-policies --user-name "$USER_NAME" --output json | jq -r '.PolicyNames[]')"
  for policy in AssumeLibreChatBedrockRole "$POLICY_NAME"; do
    if grep -qxF "$policy" <<<"$policies"; then
      aws iam delete-user-policy --user-name "$USER_NAME" --policy-name "$policy"
    fi
  done
  aws iam delete-user --user-name "$USER_NAME"
fi

role_exists="$(aws iam list-roles --query "Roles[?RoleName=='$ROLE_NAME'].RoleName | [0]" --output text)"
if [[ "$role_exists" != "None" ]]; then
  policies="$(aws iam list-role-policies --role-name "$ROLE_NAME" --output json | jq -r '.PolicyNames[]')"
  if grep -qxF "$POLICY_NAME" <<<"$policies"; then
    aws iam delete-role-policy --role-name "$ROLE_NAME" --policy-name "$POLICY_NAME"
  fi
  aws iam delete-role --role-name "$ROLE_NAME"
fi
echo "Removed the Bedrock service user and role."
