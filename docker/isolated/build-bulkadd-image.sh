#!/usr/bin/env bash
# Builds the isolated-stack TEST image of coreapi for the case users import / export (Task 3, 2026-12-10).
# Test image only: never tag it as a release image, never push it.
#
#   1. in the worktree D:/sec0/be-bulkadd:   npx nest build coreapi          -> dist/apps/coreapi/main.js
#   2. a build context with only Dockerfile.bulkadd (as Dockerfile) and that main.js
#   3. docker build -t etabella-coreapi-bulkadd:<short commit> <context>
# Then the isolated stack's coreapi only (from the isolated stack's folder in the main checkout):
#   docker compose --env-file compose.env.local -f docker-compose.yml \
#     -f "D:\sec0\be-bulkadd\docker\isolated\compose.bulkadd.local.yml" up -d --no-deps coreapi
# (update the image tag in compose.bulkadd.local.yml first when the commit changes).
#
# Usage (Git Bash, from anywhere): docker/isolated/build-bulkadd-image.sh <context dir outside the repo>
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
ctx="${1:?give an empty build context folder outside the repository}"
tag="etabella-coreapi-bulkadd:$(git -C "$repo" rev-parse --short=9 HEAD)"

(cd "$repo" && npx nest build coreapi)
mkdir -p "$ctx"
cp "$here/Dockerfile.bulkadd" "$ctx/Dockerfile"
cp "$repo/dist/apps/coreapi/main.js" "$ctx/main.js"
docker build -t "$tag" "$ctx"
echo "built $tag"
