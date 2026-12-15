#!/usr/bin/env bash
# HC-35: put the Jenkins instance profile on the live API VM, or take it off.
#   jenkins-profile.sh attach|detach <instance id> <instance profile name>
#
# Called by terraform_data.jenkins_on_live_vm (main.tf): the AWS provider has
# no resource that associates a profile with an instance it does not manage.
# Idempotent; refuses to replace a profile it did not put there.
set -euo pipefail
action=$1 instance=$2 profile=$3

read -r assoc arn < <(aws ec2 describe-iam-instance-profile-associations \
  --filters "Name=instance-id,Values=$instance" Name=state,Values=associated,associating \
  --query 'IamInstanceProfileAssociations[0].[AssociationId,IamInstanceProfile.Arn]' \
  --output text)

case $action in
  attach)
    if [[ $assoc == None ]]; then
      aws ec2 associate-iam-instance-profile --instance-id "$instance" \
        --iam-instance-profile "Name=$profile" >/dev/null
      echo "attached $profile to $instance"
    elif [[ $arn == */$profile ]]; then
      echo "$profile already on $instance"
    else
      echo "$instance already has $arn; not replacing it" >&2
      exit 1
    fi
    ;;
  detach)
    if [[ $assoc != None && $arn == */$profile ]]; then
      aws ec2 disassociate-iam-instance-profile --association-id "$assoc" >/dev/null
      echo "detached $profile from $instance"
    else
      echo "$profile is not on $instance, nothing to do"
    fi
    ;;
  *)
    echo "usage: $0 attach|detach <instance id> <profile name>" >&2
    exit 2
    ;;
esac
