#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly repo_root
readonly profile="${AWS_PROFILE:?Set AWS_PROFILE to a restricted Bedrock profile}"
command -v aws >/dev/null 2>&1 || {
  echo "ERROR: Install the AWS CLI and configure the $profile profile." >&2
  exit 1
}
region="${BEDROCK_AWS_DEFAULT_REGION:-}"
if [[ -z "$region" ]]; then
  region="$(aws configure get region --profile "$profile" || true)"
fi
if [[ -z "$region" || "$region" == "None" ]]; then
  region="${AWS_REGION:-us-east-1}"
fi
readonly region

identity_arn="$(aws sts get-caller-identity --profile "$profile" --query Arn --output text)"
if [[ "$identity_arn" == arn:aws:iam::*:root ]]; then
  echo "ERROR: Refusing to copy root credentials into the application environment." >&2
  exit 1
fi

if [[ -e "$repo_root/.env" ]]; then
  echo "ERROR: $repo_root/.env already exists; refusing to overwrite local configuration." >&2
  exit 1
fi

credentials_file="$(mktemp)"
environment_file="$(mktemp)"
trap 'rm -f "$credentials_file" "$environment_file"' EXIT
aws configure export-credentials \
  --profile "$profile" \
  --format env-no-export >"$credentials_file"

access_key=""
secret_key=""
session_token=""
while IFS='=' read -r name value; do
  case "$name" in
    AWS_ACCESS_KEY_ID) access_key="$value" ;;
    AWS_SECRET_ACCESS_KEY) secret_key="$value" ;;
    AWS_SESSION_TOKEN) session_token="$value" ;;
  esac
done <"$credentials_file"

[[ -n "$access_key" && -n "$secret_key" ]] || {
  echo "ERROR: The $profile profile did not export complete credentials." >&2
  exit 1
}

jwt_secret="$(openssl rand -hex 32)"
jwt_refresh_secret="$(openssl rand -hex 32)"
creds_key="$(openssl rand -hex 32)"
creds_iv="$(openssl rand -hex 16)"

while IFS= read -r line; do
  case "$line" in
    COMPOSE_FILE=*)
      if [[ "$(uname -s)" == "Darwin" ]]; then
        printf 'COMPOSE_FILE=docker-compose.yml\n'
      else
        printf '%s\n' "$line"
      fi
      ;;
    DATA_DIR=*)
      if [[ "$(uname -s)" == "Darwin" ]]; then
        printf 'DATA_DIR=./data/mongodb\n'
      else
        printf '%s\n' "$line"
      fi
      ;;
    HOST_BIND_ADDRESS=*)
      if [[ "$(uname -s)" == "Darwin" ]]; then
        printf 'HOST_BIND_ADDRESS=127.0.0.1\n'
      else
        printf '%s\n' "$line"
      fi
      ;;
    HOST_PORT=*)
      if [[ "$(uname -s)" == "Darwin" ]]; then
        printf 'HOST_PORT=3081\n'
      else
        printf '%s\n' "$line"
      fi
      ;;
    JWT_SECRET=*) printf 'JWT_SECRET=%s\n' "$jwt_secret" ;;
    JWT_REFRESH_SECRET=*) printf 'JWT_REFRESH_SECRET=%s\n' "$jwt_refresh_secret" ;;
    CREDS_KEY=*) printf 'CREDS_KEY=%s\n' "$creds_key" ;;
    CREDS_IV=*) printf 'CREDS_IV=%s\n' "$creds_iv" ;;
    BEDROCK_AWS_DEFAULT_REGION=*) printf 'BEDROCK_AWS_DEFAULT_REGION=%s\n' "$region" ;;
    BEDROCK_AWS_ACCESS_KEY_ID=*) printf 'BEDROCK_AWS_ACCESS_KEY_ID=%s\n' "$access_key" ;;
    BEDROCK_AWS_SECRET_ACCESS_KEY=*) printf 'BEDROCK_AWS_SECRET_ACCESS_KEY=%s\n' "$secret_key" ;;
    DOMAIN_CLIENT=*) printf 'DOMAIN_CLIENT=http://localhost:3081\n' ;;
    DOMAIN_SERVER=*) printf 'DOMAIN_SERVER=http://localhost:3081\n' ;;
    *) printf '%s\n' "$line" ;;
  esac
done <"$repo_root/.env.example" >"$environment_file"

if [[ -n "$session_token" ]]; then
  printf 'BEDROCK_AWS_SESSION_TOKEN=%s\n' "$session_token" >>"$environment_file"
fi

if [[ "$(uname -s)" == "Darwin" ]]; then
  mkdir -p "$repo_root/data/mongodb"
fi
chmod 600 "$environment_file"
mv "$environment_file" "$repo_root/.env"

unset access_key secret_key session_token jwt_secret jwt_refresh_secret creds_key creds_iv
printf 'Created %s with credentials from AWS profile "%s" in %s.\n' \
  "$repo_root/.env" "$profile" "$region"
