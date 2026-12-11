#!/usr/bin/env bash
# Builds the isolated-stack TEST image of coreapi for the role creation flow (final review F3, 2026-12-09).
# Test image only: never tag it as a release image, never push it.
#
# What Task 9 ran (image etabella-coreapi-rolecat:9112fadad, used by compose.rolecat.local.yml):
#   1. in the worktree D:/sec0/be-rolecat:   npx nest build coreapi          -> dist/apps/coreapi/main.js
#   2. a build context with only Dockerfile.rolecat (as Dockerfile) and that main.js
#   3. docker build -t etabella-coreapi-rolecat:<short commit> <context>
# Then the isolated stack's coreapi only (from the isolated stack's folder in the main checkout):
#   docker compose --env-file compose.env.local -f docker-compose.yml \
#     -f "D:\sec0\be-rolecat\docker\isolated\compose.rolecat.local.yml" up -d --no-deps coreapi
# (update the image tag in compose.rolecat.local.yml first when the commit changes).
#
# Usage (Git Bash, from anywhere): docker/isolated/build-rolecat-image.sh <context dir outside the repo>
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
ctx="${1:?give an empty build context folder outside the repository}"
tag="etabella-coreapi-rolecat:$(git -C "$repo" rev-parse --short=9 HEAD)"

(cd "$repo" && npx nest build coreapi)
mkdir -p "$ctx"
cp "$here/Dockerfile.rolecat" "$ctx/Dockerfile"
cp "$repo/dist/apps/coreapi/main.js" "$ctx/main.js"
docker build -t "$tag" "$ctx"
echo "built $tag"
