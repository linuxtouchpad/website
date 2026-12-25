#!/usr/bin/env bash
set -euo pipefail

SITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${JEKYLL_IMAGE:-docker.io/jekyll/jekyll:pages}"
PORT="${PORT:-4000}"
LIVERELOAD_PORT="${LIVERELOAD_PORT:-35729}"

TTY_FLAGS=()
if [[ -t 0 && -t 1 ]]; then
  TTY_FLAGS=(-it)
fi

if [[ -n "${CONTAINER_RUNTIME:-}" ]]; then
  ENGINE="${CONTAINER_RUNTIME}"
elif command -v podman >/dev/null 2>&1; then
  ENGINE="podman"
elif command -v docker >/dev/null 2>&1; then
  ENGINE="docker"
else
  echo "Error: neither podman nor docker is installed." >&2
  exit 1
fi

RUNTIME=("${ENGINE}" run --rm "${TTY_FLAGS[@]}")
if [[ "${ENGINE}" == "docker" ]]; then
  RUNTIME+=(--user "$(id -u):$(id -g)")
fi

echo "Starting local Jekyll preview (${ENGINE}) at http://localhost:${PORT}"
exec "${RUNTIME[@]}" \
  -p "${PORT}:4000" \
  -p "${LIVERELOAD_PORT}:35729" \
  -v "${SITE_DIR}:/srv/jekyll" \
  -e HOME=/tmp \
  -e BUNDLE_FROZEN=true \
  -e BUNDLE_DEPLOYMENT=true \
  -e JEKYLL_NO_BUNDLER_REQUIRE=true \
  --entrypoint jekyll \
  "${IMAGE}" \
  serve --future --livereload --host 0.0.0.0 --destination /tmp/_site "$@"
