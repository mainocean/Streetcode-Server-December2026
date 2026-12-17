#!/usr/bin/env bash
# HC-35: push the images Jenkins built to ECR and roll them out to EB.
#   deploy/eb/jenkins-deploy.sh <local api image> <local web image> <tag>
#
# Runs on the Jenkins host agent (streetcode-dev VM). AWS access comes from
# the VM's instance role (streetcode-jenkins, Terraform eb.tf): the AWS CLI
# container shares the host network so it can reach IMDS; ordinary build
# containers cannot (hop limit 1). No access keys anywhere.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 <local api image> <local web image> <tag>" >&2
  exit 2
fi
LOCAL_API=$1 LOCAL_WEB=$2 TAG=$3

REGION=${AWS_REGION:-eu-north-1}
# Same prefix as var.name_prefix in deploy/eb/terraform
NAME_PREFIX=${NAME_PREFIX:-streetcode-test}
EB_APP=${EB_APP:-$NAME_PREFIX}
EB_ENV=${EB_ENV:-$NAME_PREFIX-staging}
AWS_CLI_IMAGE=${AWS_CLI_IMAGE:-public.ecr.aws/aws-cli/aws-cli:2.44.0}

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
export DOCKER_CONFIG="$work/docker"   # ECR login token never lands in ~/.docker
trap 'rm -rf "$work"' EXIT

# From an admin machine (test copy) the CLI container gets the named
# profile read-only; on the Jenkins host it uses the instance role.
profile_args=()
if [[ -n "${AWS_PROFILE:-}" ]]; then
  profile_args=(-e AWS_PROFILE="$AWS_PROFILE" -v "$HOME/.aws:/root/.aws:ro")
fi

# :z relabels the private temp dir for containers: on the Jenkins host
# (Oracle Linux, SELinux enforcing) the CLI container cannot read user_tmp_t
# files otherwise, and the bundle upload fails with "not readable".
aws() {
  docker run --rm --network host -e AWS_REGION="$REGION" "${profile_args[@]}" \
    -v "$work:/work:z" -w /work "$AWS_CLI_IMAGE" "$@"
}

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGISTRY="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"
API_IMAGE="$REGISTRY/$NAME_PREFIX-api:$TAG"
WEB_IMAGE="$REGISTRY/$NAME_PREFIX-web:$TAG"
BUCKET="$NAME_PREFIX-eb-versions-$ACCOUNT"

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
# HC-38: a rolling deploy behind the ALB (extra batch, then one instance at
# a time) takes longer than the CLI waiter allows (20 x 20 s), so poll for
# up to 25 minutes until EB is Ready again. The first pause lets EB leave
# Ready, otherwise the loop could stop before the update even starts.
sleep 30
for i in $(seq 1 75); do
  status=$(aws elasticbeanstalk describe-environments \
    --environment-names "$EB_ENV" \
    --query 'Environments[0].Status' --output text)
  [[ "$status" = "Ready" ]] && break
  echo "EB $EB_ENV: $status ($i/75)"
  sleep 20
done
[[ "$status" = "Ready" ]] || { echo "EB $EB_ENV still $status after 25 minutes" >&2; exit 1; }

read -r version health < <(aws elasticbeanstalk describe-environments \
  --environment-names "$EB_ENV" \
  --query 'Environments[0].[VersionLabel,Health]' --output text)
# HC-38: judge the application by the load balancer's targets, not by the
# environment colour. EB adds Auto Scaling history to the colour: build 18
# deployed fine, both targets healthy, and still read Red because a launch
# had hit the vCPU quota an hour before. The colour is printed for the log.
lb=$(aws elasticbeanstalk describe-environment-resources --environment-name "$EB_ENV" \
  --query 'EnvironmentResources.LoadBalancers[0].Name' --output text)
tg=$(aws elbv2 describe-target-groups --load-balancer-arn "$lb" \
  --query 'TargetGroups[0].TargetGroupArn' --output text)
targets=$(aws elbv2 describe-target-health --target-group-arn "$tg" \
  --query 'TargetHealthDescriptions[].TargetHealth.State' --output text)
echo "EB $EB_ENV: version $version, health $health, targets: ${targets:-none}"
unhealthy=$(tr -s '\t ' '\n' <<<"$targets" | grep -cv '^healthy$' || true)
if [[ "$version" != "$TAG" ]] || [[ -z "$targets" ]] || (( unhealthy > 0 )); then
  aws elasticbeanstalk describe-events --environment-name "$EB_ENV" \
    --max-items 15 --query 'Events[].[EventDate,Severity,Message]' --output text >&2
  exit 1
fi
