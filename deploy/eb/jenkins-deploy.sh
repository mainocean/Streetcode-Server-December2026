#!/usr/bin/env bash
# HC-35: push the images Jenkins built to ECR and roll them out to EB.
#   deploy/eb/jenkins-deploy.sh <local api image> <local web image> <tag>
#
# Runs on the Jenkins host agent (streetcode-dev VM). AWS access comes from
# the VM's instance role (streetcode-jenkins, Terraform eb.tf): the AWS CLI
# container shares the host network so it can reach IMDS; ordinary build
# containers cannot (hop limit 1). No access keys anywhere.
set -euo pipefail

if [ $# -ne 3 ]; then
  echo "usage: $0 <local api image> <local web image> <tag>" >&2
  exit 2
fi
LOCAL_API=$1 LOCAL_WEB=$2 TAG=$3

REGION=${AWS_REGION:-eu-north-1}
EB_APP=${EB_APP:-streetcode}
EB_ENV=${EB_ENV:-streetcode-staging}
AWS_CLI_IMAGE=${AWS_CLI_IMAGE:-public.ecr.aws/aws-cli/aws-cli:2.44.0}

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
export DOCKER_CONFIG="$work/docker"   # ECR login token never lands in ~/.docker
trap 'rm -rf "$work"' EXIT

aws() {
  docker run --rm --network host -e AWS_REGION="$REGION" \
    -v "$work:/work" -w /work "$AWS_CLI_IMAGE" "$@"
}

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGISTRY="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"
API_IMAGE="$REGISTRY/streetcode-api:$TAG"
WEB_IMAGE="$REGISTRY/streetcode-web:$TAG"
BUCKET="streetcode-eb-versions-$ACCOUNT"

echo "== push to $REGISTRY"
aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRY"
docker tag "$LOCAL_API" "$API_IMAGE"
docker tag "$LOCAL_WEB" "$WEB_IMAGE"
docker push -q "$API_IMAGE"
docker push -q "$WEB_IMAGE"
docker image rm "$API_IMAGE" "$WEB_IMAGE" >/dev/null

echo "== bundle $TAG"
"$here/package.sh" "$API_IMAGE" "$WEB_IMAGE" "$work/eb-$TAG.zip"
aws s3 cp --only-show-errors "/work/eb-$TAG.zip" "s3://$BUCKET/eb-$TAG.zip"
aws elasticbeanstalk create-application-version \
  --application-name "$EB_APP" --version-label "$TAG" \
  --description "Jenkins ${BUILD_URL:-manual}" \
  --source-bundle "S3Bucket=$BUCKET,S3Key=eb-$TAG.zip" >/dev/null

echo "== deploy $TAG to $EB_ENV"
aws elasticbeanstalk update-environment \
  --environment-name "$EB_ENV" --version-label "$TAG" >/dev/null
aws elasticbeanstalk wait environment-updated --environment-names "$EB_ENV"

read -r version health < <(aws elasticbeanstalk describe-environments \
  --environment-names "$EB_ENV" \
  --query 'Environments[0].[VersionLabel,Health]' --output text)
echo "EB $EB_ENV: version $version, health $health"
if [ "$version" != "$TAG" ] || [ "$health" = "Red" ]; then
  aws elasticbeanstalk describe-events --environment-name "$EB_ENV" \
    --max-items 15 --query 'Events[].[EventDate,Severity,Message]' --output text >&2
  exit 1
fi
