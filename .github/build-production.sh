#!/usr/bin/env bash
set -euo pipefail

compose=(docker compose --env-file deployment/production.env.example -f compose.production.yml)
log=$(mktemp)
trap 'rm -f "$log"' EXIT

prepare_images() {
  "${compose[@]}" pull postgres || return $?
  "${compose[@]}" build --build-arg FITNESS_IMAGE_PREFIX="$FITNESS_IMAGE_PREFIX" api web
}

# Pull Postgres here so the same fallback covers the later Compose startup.
if prepare_images 2>&1 | tee "$log"; then
  exit 0
else
  status=$?
fi
if ! grep -Eiq 'toomanyrequests|429 Too Many Requests' "$log"; then
  exit "$status"
fi

echo "::warning::Public ECR throttled an image request. Retrying Docker Official Images on Docker Hub."
export FITNESS_IMAGE_PREFIX=docker.io/library/
prepare_images
echo "FITNESS_IMAGE_PREFIX=$FITNESS_IMAGE_PREFIX" >> "$GITHUB_ENV"
