#!/bin/bash
# HC-35: let docker compose pull our images from ECR with the instance role
set -euo pipefail

REGION=$(/opt/elasticbeanstalk/bin/get-config environment -k AWS_REGION)
REGISTRY=$(/opt/elasticbeanstalk/bin/get-config environment -k ECR_REGISTRY)

aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "$REGISTRY"
