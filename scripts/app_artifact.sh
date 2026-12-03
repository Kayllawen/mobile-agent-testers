#!/usr/bin/env bash
# Encrypt app builds on an untrusted runner; decrypt them on a separate runner.
# The results key stays on the user's machine. This CI-only key is a GitHub secret.
set -euo pipefail

usage() {
  echo "Usage: bash scripts/app_artifact.sh encrypt <input> <prefix> | decrypt <prefix> <output>" >&2
  exit 2
}

[ "$#" = 3 ] || usage
mode=$1
case "$mode" in
  encrypt)
    input=$2; prefix=$3
    [ -f "$input" ] || { echo "App artifact not found: $input" >&2; exit 1; }
    [ -s app_artifact_public.pem ] || { echo "Run setup first: app_artifact_public.pem is missing" >&2; exit 1; }
    mkdir -p "$(dirname "$prefix")"
    key=$(openssl rand -hex 32)
    echo "::add-mask::$key"
    openssl enc -aes-256-cbc -pbkdf2 -salt -in "$input" -out "$prefix.enc" -pass fd:3 3<<<"$key"
    printf '%s' "$key" | openssl pkeyutl -encrypt -pubin -inkey app_artifact_public.pem \
      -pkeyopt rsa_padding_mode:oaep -out "$prefix.key.bin"
    ;;
  decrypt)
    prefix=$2; output=$3
    [ -n "${APP_ARTIFACT_PRIVATE_KEY:-}" ] || { echo "APP_ARTIFACT_PRIVATE_KEY secret is missing" >&2; exit 1; }
    [ -f "$prefix.enc" ] && [ -f "$prefix.key.bin" ] || { echo "Encrypted app artifact is incomplete: $prefix" >&2; exit 1; }
    mkdir -p "$(dirname "$output")"
    key=$(openssl pkeyutl -decrypt -inkey <(printf '%s' "$APP_ARTIFACT_PRIVATE_KEY") \
      -pkeyopt rsa_padding_mode:oaep -in "$prefix.key.bin")
    openssl enc -d -aes-256-cbc -pbkdf2 -in "$prefix.enc" -out "$output" -pass fd:3 3<<<"$key"
    ;;
  *) usage ;;
esac
