#!/usr/bin/env bash
# Build a Wiki.js image, either to test locally or to push to Amazon ECR. See dev/build/README.md.
#
#   dev/build/build.sh local          build, start the local test stack, apply the settings preload
#   dev/build/build.sh ecr            build and push to ECR (needs ECR_REGISTRY)
#   dev/build/build.sh seed           apply the settings preload to the running local stack again
#   dev/build/build.sh logs           follow the local wiki's log
#   dev/build/build.sh down           stop the local stack, keeping its data
#   dev/build/build.sh reset          stop the local stack and delete its data
#
# Options: --skip-ui (reuse assets/ and blocks/compiled/ as they are), --no-seed (local only).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOCAL_DIR="$ROOT/dev/build/local"

PLATFORM="${PLATFORM:-linux/amd64}"
NODE_IMAGE="${NODE_IMAGE:-node:26}"

export WIKI_LOCAL_IMAGE="${WIKI_LOCAL_IMAGE:-wiki:local}"
export WIKI_LOCAL_PORT="${WIKI_LOCAL_PORT:-8080}"
export WIKI_ADMIN_EMAIL="${WIKI_ADMIN_EMAIL:-admin@example.com}"
export WIKI_ADMIN_PASS="${WIKI_ADMIN_PASS:-localadmin}"

COMPOSE=(docker compose -f "$LOCAL_DIR/docker-compose.yml" --project-name wiki-local)
LOCAL_NETWORK=wiki-local_default

SKIP_UI=false
SEED=true

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

# -> The frontend and blocks are built in throwaway Linux containers, each with its node_modules in a
#    Docker volume: the checkout's own node_modules may be a Windows install, and stays untouched.
build_ui() {
  if [[ "$SKIP_UI" == true ]]; then
    [[ -d "$ROOT/assets" && -d "$ROOT/blocks/compiled" ]] ||
      fail '--skip-ui needs assets/ and blocks/compiled/ from an earlier build.'
    step 'Skipping the frontend and blocks builds (--skip-ui)'
    return
  fi
  step 'Building the frontend (assets/)'
  docker run --rm -v "$ROOT":/src -v wiki-build-frontend-modules:/src/frontend/node_modules \
    -w /src/frontend "$NODE_IMAGE" sh -c 'npm ci --no-audit --no-fund && npm run build'
  step 'Building the blocks (blocks/compiled/)'
  docker run --rm -v "$ROOT":/src -v wiki-build-blocks-modules:/src/blocks/node_modules \
    -w /src/blocks "$NODE_IMAGE" sh -c 'npm ci --no-audit --no-fund && npm run build'
}

wait_ready() {
  step "Waiting for the wiki on http://localhost:$WIKI_LOCAL_PORT"
  for _ in $(seq 1 120); do
    if curl -fsS -o /dev/null "http://localhost:$WIKI_LOCAL_PORT/_ready" 2>/dev/null; then
      echo 'Ready.'
      return
    fi
    sleep 5
  done
  "${COMPOSE[@]}" logs --tail 50 wiki
  fail 'The wiki did not become ready within 10 minutes (log above).'
}

seed() {
  step 'Applying the settings preload (dev/build/local/seed/settings)'
  local status=0
  docker run --rm --network "$LOCAL_NETWORK" \
    -v "$LOCAL_DIR/seed":/seed:ro \
    -e WIKI_URL=http://wiki:3000 -e WIKI_ADMIN_EMAIL -e WIKI_ADMIN_PASS \
    "$NODE_IMAGE" node /seed/apply-settings.mjs || status=$?
  if [[ $status -eq 75 ]]; then
    step 'Restarting the wiki: a setting applied only takes effect on start'
    "${COMPOSE[@]}" restart wiki
    wait_ready
  elif [[ $status -ne 0 ]]; then
    fail 'The settings preload failed (see above).'
  fi
}

cmd_local() {
  build_ui
  step "Building the image $WIKI_LOCAL_IMAGE ($PLATFORM)"
  docker build -f "$ROOT/dev/build/Dockerfile" --platform "$PLATFORM" -t "$WIKI_LOCAL_IMAGE" "$ROOT"
  step 'Starting the local stack'
  "${COMPOSE[@]}" up -d
  wait_ready
  [[ "$SEED" == true ]] && seed
  cat <<EOF

Local wiki:  http://localhost:$WIKI_LOCAL_PORT  ($WIKI_ADMIN_EMAIL / $WIKI_ADMIN_PASS on a fresh database)
Mail inbox:  http://localhost:${WIKI_LOCAL_MAIL_PORT:-8026}
EOF
}

cmd_ecr() {
  [[ -n "${ECR_REGISTRY:-}" ]] ||
    fail 'Set ECR_REGISTRY, e.g. ECR_REGISTRY=123456789012.dkr.ecr.us-east-1.amazonaws.com'
  local repo="${ECR_REPOSITORY:-wiki}"
  local sha
  sha="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo build)"
  local tag="${TAG:-$sha-$(date +%Y%m%d%H%M)}"
  local image="$ECR_REGISTRY/$repo"

  if command -v aws >/dev/null; then
    aws sts get-caller-identity >/dev/null ||
      fail 'The AWS CLI has no valid credentials: run `aws sso login` (or `aws configure`).'
  fi

  build_ui
  step "Building and pushing $image:$tag ($PLATFORM)"
  docker buildx build -f "$ROOT/dev/build/Dockerfile" --platform "$PLATFORM" \
    -t "$image:$tag" -t "$image:latest" --push "$ROOT"
  cat <<EOF

Pushed:  $image:$tag
         $image:latest
EOF
}

COMMAND="${1:-}"
[[ -n "$COMMAND" ]] || usage 1
shift
for arg in "$@"; do
  case "$arg" in
    --skip-ui) SKIP_UI=true ;;
    --no-seed) SEED=false ;;
    -h | --help) usage ;;
    *) fail "Unknown option: $arg" ;;
  esac
done

case "$COMMAND" in
  local) cmd_local ;;
  ecr) cmd_ecr ;;
  seed) seed ;;
  logs) "${COMPOSE[@]}" logs -f wiki ;;
  down) "${COMPOSE[@]}" down ;;
  reset) "${COMPOSE[@]}" down -v ;;
  -h | --help | help) usage ;;
  *) fail "Unknown command: $COMMAND (try --help)" ;;
esac
