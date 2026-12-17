# HC-26: the staging VMs run 09:00-02:00 Kyiv time, every day (meeting 07,
# 14.12.2026). Stop/start keeps the disks, so the data in MS SQL survives.
# The public address changes on every start (no Elastic IP since the edge VM
# is gone); nothing depends on it: admins reach the VM through SSM, and the
# Elastic Beanstalk API reaches MS SQL by the private address, which stays.
# Outside the window anyone on the team may start them by hand.
#
# EventBridge Scheduler calls the EC2 API directly (universal target), so
# there is no Lambda to build, patch or pay for. A schedule in Europe/Kyiv
# follows the switch to summer time by itself.

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  scheduled_instance_ids = [aws_instance.app.id]
  scheduled_instance_arns = [
    for id in local.scheduled_instance_ids :
    "arn:${data.aws_partition.current.partition}:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/${id}"
  ]
}

resource "aws_scheduler_schedule_group" "env" {
  name = "streetcode-env"

  tags = {
    Card = "HC-26"
  }
}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    # Only schedules of this account and of this group may use the role.
    # Scheduler sets aws:SourceArn to the schedule group ARN, not to the
    # schedule ARN: a schedule/<group>/* pattern never matches.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_scheduler_schedule_group.env.arn]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "streetcode-env-scheduler"
  description        = "EventBridge Scheduler: stop and start the Streetcode staging VMs (HC-26)"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json

  tags = {
    Card = "HC-26"
  }
}

# Least privilege: stop and start these two VMs, nothing else. The disks are
# encrypted with the AWS managed key aws/ebs, whose key policy already lets
# EC2 use it on behalf of any principal of the account: no KMS grant needed.
data "aws_iam_policy_document" "scheduler_ec2" {
  statement {
    actions   = ["ec2:StartInstances", "ec2:StopInstances"]
    resources = local.scheduled_instance_arns
  }
}

resource "aws_iam_role_policy" "scheduler_ec2" {
  name   = "stop-start-staging-vms"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler_ec2.json
}

resource "aws_scheduler_schedule" "start" {
  name        = "streetcode-start"
  group_name  = aws_scheduler_schedule_group.env.name
  description = "Start the staging VMs every morning (HC-26)"
  state       = var.schedule_enabled ? "ENABLED" : "DISABLED"

  schedule_expression          = var.schedule_start_cron
  schedule_expression_timezone = var.schedule_timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${data.aws_partition.current.partition}:scheduler:::aws-sdk:ec2:startInstances"
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ InstanceIds = local.scheduled_instance_ids })

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 5
    }
  }
}

resource "aws_scheduler_schedule" "stop" {
  name        = "streetcode-stop"
  group_name  = aws_scheduler_schedule_group.env.name
  description = "Stop the staging VMs every night (HC-26)"
  state       = var.schedule_enabled ? "ENABLED" : "DISABLED"

  schedule_expression          = var.schedule_stop_cron
  schedule_expression_timezone = var.schedule_timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${data.aws_partition.current.partition}:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ InstanceIds = local.scheduled_instance_ids })

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 5
    }
  }
}
