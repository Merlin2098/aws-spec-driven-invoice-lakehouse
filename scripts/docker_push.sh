#!/usr/bin/env bash
# Build the Lambda container image and push it to ECR.
# Must be run from the repo root after `terraform apply` has created the ECR
# repository.
#
# Usage:
#   bash scripts/docker_push.sh [--tag <tag>] [--region <region>]
#
# Defaults:
#   --tag    : short Git commit SHA (git rev-parse --short HEAD)
#   --region : us-east-1

set -euo pipefail

REGION="us-east-1"
TAG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)    TAG="$2";    shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$TAG" ]]; then
  TAG=$(git rev-parse --short HEAD)
fi

REPO_URL=$(terraform -chdir=infra output -raw ecr_repository_url)

echo "==> Building image: $REPO_URL:$TAG"
docker build \
  --platform linux/amd64 \
  --provenance=false \
  -f docker/Dockerfile \
  -t "$REPO_URL:$TAG" \
  -t "$REPO_URL:latest" \
  .

echo "==> Authenticating with ECR"
aws ecr get-login-password --region "$REGION" | \
  docker login --username AWS --password-stdin "$REPO_URL"

echo "==> Pushing $REPO_URL:$TAG"
docker push "$REPO_URL:$TAG"
docker push "$REPO_URL:latest"

echo "==> Done. Deploy with:"
echo "    terraform -chdir=infra apply -var=\"image_tag=$TAG\""
