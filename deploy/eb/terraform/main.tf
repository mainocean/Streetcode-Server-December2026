# HC-35 + HC-38: staging on AWS Elastic Beanstalk behind a load balancer.
#
#   internet -> Route 53: streetcodelab.brewly.online (dns.tf)
#            -> Application Load Balancer, TLS with an ACM certificate,
#               in every AZ of the default VPC
#            -> EB instances, eb_min_instances..eb_max_instances (Docker on AL2023)
#                 web (nginx: client static, HC-25 rewrite, /healthz)
#                   -> oauth2-proxy (GitHub team sign-in, #36)
#                   -> api (Streetcode API image from ECR)
#            -> streetcode-dev VM: MS SQL on 1433 (from the EB group only) + Jenkins
#
# Several instances: one can fail or be replaced and the site stays up,
# Jenkins deploys one batch at a time (RollingWithAdditionalBatch) without
# downtime, and the group scales out on CPU.
#
# EB replaces the instances every morning (scheduled scale 0 -> N), and they
# run in several AZs, so the uploads live on a regional EFS shared by all.
# The cookie session of oauth2-proxy needs no sticky sessions: every
# instance has the same cookie secret from SSM.

locals {
  # Every name starts with var.name_prefix: the test copy (streetcode-test)
  # and a later live stack (streetcode) can exist side by side
  eb_name       = var.name_prefix
  eb_env_name   = "${var.name_prefix}-staging"
  eb_ssm_prefix = var.ssm_prefix
  # Parameters the app cannot start without. Create them before the first
  # apply (deploy/eb/README.md): EB fails the deployment on a missing one.
  # Terraform only references them, so no secret value lands in the state.
  # Names are the final variable names: EB escapes "$" in the .env it writes,
  # so docker-compose cannot assemble values from parts (no interpolation).
  eb_required_secrets = {
    STREETCODE_ConnectionStrings__DefaultConnection = "db_connection_string"
    STREETCODE_Blob__BlobStoreKey                   = "blob_store_key"
    OAUTH2_PROXY_CLIENT_SECRET                      = "oauth2_proxy_client_secret"
    OAUTH2_PROXY_COOKIE_SECRET                      = "oauth2_proxy_cookie_secret"
  }
  eb_ssm_refs = merge(local.eb_required_secrets, var.eb_optional_secrets)
}

# ---------------------------------------------------------------- images ---

resource "aws_ecr_repository" "eb" {
  #checkov:skip=CKV_AWS_136:AES256 at rest is enough for staging images; a CMK costs $1 a month per key
  for_each = toset(["${var.name_prefix}-api", "${var.name_prefix}-web"])

  name = each.key
  # A tag always means the same image: Jenkins tags by build number + commit
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "eb" {
  for_each   = aws_ecr_repository.eb
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 15 images: storage is billed per GB"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 15
      }
      action = { type = "expire" }
    }]
  })
}

# ------------------------------------------------------ application bundles ---

resource "aws_s3_bucket" "eb_versions" {
  #checkov:skip=CKV_AWS_18:bundles are rebuilt by every Jenkins run; access logs would cost more than the data
  #checkov:skip=CKV2_AWS_62:no consumer for bucket events
  #checkov:skip=CKV_AWS_144:single-region staging, bundles are reproducible
  #checkov:skip=CKV_AWS_21:immutable, unique keys per build; versioning adds nothing
  #checkov:skip=CKV_AWS_145:SSE-S3 is enough for deploy bundles without secrets
  bucket = "${var.name_prefix}-eb-versions-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "eb_versions" {
  bucket                  = aws_s3_bucket.eb_versions.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "eb_versions" {
  bucket = aws_s3_bucket.eb_versions.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

#trivy:ignore:AWS-0132 SSE-S3 is enough for deploy bundles without secrets
resource "aws_s3_bucket_server_side_encryption_configuration" "eb_versions" {
  bucket = aws_s3_bucket.eb_versions.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "eb_versions" {
  bucket = aws_s3_bucket.eb_versions.id
  rule {
    id     = "expire-old-bundles"
    status = "Enabled"
    filter {}
    expiration {
      days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_s3_bucket_policy" "eb_versions_tls" {
  bucket = aws_s3_bucket.eb_versions.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyPlainHttp"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.eb_versions.arn, "${aws_s3_bucket.eb_versions.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

# ------------------------------------------------------------------ network ---

resource "aws_security_group" "alb" {
  #checkov:skip=CKV2_AWS_5:attached through the EB setting aws:elbv2:loadbalancer SecurityGroups
  name        = "${var.name_prefix}-alb"
  description = "Streetcode ALB: HTTPS for the team, HTTP only to redirect"
  vpc_id      = data.aws_vpc.default.id
}

# Port 80 only answers with a redirect to HTTPS (nginx, by X-Forwarded-Proto)
resource "aws_vpc_security_group_ingress_rule" "alb" {
  for_each = { http = 80, https = 443 }

  security_group_id = aws_security_group.alb.id
  description       = each.key == "https" ? "HTTPS to the site; oauth2-proxy still asks for a GitHub sign-in" : "HTTP: redirect to HTTPS"
  cidr_ipv4         = coalesce(var.http_cidr, var.admin_cidr)
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
}

resource "aws_vpc_security_group_egress_rule" "alb_to_eb" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To the EB instances: nginx and health checks"
  referenced_security_group_id = aws_security_group.eb.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}

resource "aws_security_group" "eb" {
  #checkov:skip=CKV2_AWS_5:attached through the EB setting aws:autoscaling:launchconfiguration SecurityGroups
  name = "${var.name_prefix}-eb"
  # The description is the HC-35 one on purpose: changing it replaces the
  # group, which the running environment and the SQL rule on the live VM use
  description = "Streetcode EB instance: HTTPS for the team, HTTP for ACME and the redirect"
  vpc_id      = data.aws_vpc.default.id
}

# The instances keep a public address for outbound traffic (no NAT gateway,
# ~$35 a month), but nothing reaches them from outside except the ALB
resource "aws_vpc_security_group_ingress_rule" "eb_from_alb" {
  #checkov:skip=CKV_AWS_260:source is the ALB security group, not 0.0.0.0/0
  security_group_id            = aws_security_group.eb.id
  description                  = "HTTP from the load balancer"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}

# Outbound by purpose instead of "everything". DNS (VPC resolver), NTP and
# IMDS are link-local or VPC services that security groups do not filter.
#trivy:ignore:AWS-0104 HTTPS to AWS APIs, GitHub and registries has no fixed address list
resource "aws_vpc_security_group_egress_rule" "eb_https" {
  security_group_id = aws_security_group.eb.id
  description       = "HTTPS out: ECR, S3, SSM, EB, GitHub sign-in, image and package registries"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "eb_mssql" {
  security_group_id            = aws_security_group.eb.id
  description                  = "MS SQL on the API VM"
  referenced_security_group_id = data.aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 1433
  to_port                      = 1433
}

resource "aws_vpc_security_group_egress_rule" "eb_efs" {
  security_group_id            = aws_security_group.eb.id
  description                  = "NFS to the stack EFS"
  referenced_security_group_id = aws_security_group.efs.id
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
}

# MS SQL stays on the API VM. Only the EB instance reaches it, by group.
# This is the one change this module makes to a live resource (a rule on
# the live streetcode-app group), so it is off until var.live_sql_access.
resource "aws_vpc_security_group_ingress_rule" "app_mssql_from_eb" {
  count = var.live_sql_access ? 1 : 0

  security_group_id            = data.aws_security_group.app.id
  description                  = "MS SQL from the EB instance only"
  referenced_security_group_id = aws_security_group.eb.id
  ip_protocol                  = "tcp"
  from_port                    = 1433
  to_port                      = 1433
}

# ---------------------------------------------------------- persistent data ---

# Regional EFS (HC-38): the instances run in several AZs and all of them
# serve the same uploads. Replaces the One Zone file system of HC-35; the
# test uploads on it are not copied (deploy/eb/README.md).
resource "aws_efs_file_system" "eb" {
  #checkov:skip=CKV_AWS_184:encrypted with the AWS managed key; a CMK costs $1 a month
  creation_token  = "${var.name_prefix}-eb-regional"
  encrypted       = true
  throughput_mode = "elastic"

  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }

  tags = {
    Name = "${var.name_prefix}-eb-regional"
  }
}

resource "aws_efs_backup_policy" "eb" {
  file_system_id = aws_efs_file_system.eb.id
  backup_policy {
    # Staging data, the course ends 22.01.2027: no AWS Backup charges
    status = "DISABLED"
  }
}

resource "aws_security_group" "efs" {
  name        = "${var.name_prefix}-efs"
  description = "Streetcode EFS: NFS from the EB instance only"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "efs_from_eb" {
  security_group_id            = aws_security_group.efs.id
  description                  = "NFS from the EB instance"
  referenced_security_group_id = aws_security_group.eb.id
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
}

# One mount target per AZ the instances may land in
resource "aws_efs_mount_target" "eb" {
  for_each = toset(data.aws_subnets.default.ids)

  file_system_id  = aws_efs_file_system.eb.id
  subnet_id       = each.value
  security_groups = [aws_security_group.efs.id]
}

# Mounts must use TLS and come from the EB instance role
resource "aws_efs_file_system_policy" "eb" {
  file_system_id = aws_efs_file_system.eb.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyPlainNfs"
        Effect    = "Deny"
        Principal = { AWS = "*" }
        Action    = "*"
        Resource  = aws_efs_file_system.eb.arn
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "EbInstanceReadWrite"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.eb_ec2.arn }
        # ClientRootAccess: the prebuild hook runs as root and creates the
        # blobs directory (uid 10001). Without it EFS squashes root to
        # nfsnobody and the hook fails on chown.
        Action   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite", "elasticfilesystem:ClientRootAccess"]
        Resource = aws_efs_file_system.eb.arn
      },
    ]
  })
}

# ---------------------------------------------------------------------- IAM ---

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# The EB instance: EB agent basics, SSM sessions instead of SSH, pull from
# our two ECR repositories, read our SSM parameters, mount our EFS.
resource "aws_iam_role" "eb_ec2" {
  name               = "${var.name_prefix}-eb-ec2"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# AWSElasticBeanstalkWebTier is not attached: besides the EB basics it
# allows bedrock:InvokeModel and aws-marketplace:Subscribe on "*". Its EB
# part is copied into the inline policy below instead.
resource "aws_iam_role_policy_attachment" "eb_ec2_managed" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
  role       = aws_iam_role.eb_ec2.name
  policy_arn = each.value
}

data "aws_iam_policy_document" "eb_ec2" {
  #checkov:skip=CKV_AWS_356:"*" only where AWS has no resource-level permissions (ECR auth token, EB health read)
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "EcrPull"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [for r in aws_ecr_repository.eb : r.arn]
  }
  statement {
    sid       = "ReadStagingParameters"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.eb_ssm_prefix}/*"]
  }
  # AmazonSSMManagedInstanceCore allows ssm:GetParameter(s) on "*". Without
  # this deny the instance could read every parameter in the account,
  # the live /streetcode/staging secrets included.
  statement {
    sid           = "NoOtherParameters"
    effect        = "Deny"
    actions       = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    not_resources = ["arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.eb_ssm_prefix}/*"]
  }
  # The EB part of AWSElasticBeanstalkWebTier: logs, bundles, health
  statement {
    sid       = "EbBundles"
    actions   = ["s3:Get*", "s3:List*", "s3:PutObject"]
    resources = ["arn:aws:s3:::elasticbeanstalk-*", "arn:aws:s3:::elasticbeanstalk-*/*"]
  }
  statement {
    sid       = "EbLogs"
    actions   = ["logs:PutLogEvents", "logs:CreateLogStream", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
    resources = ["arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/elasticbeanstalk*"]
  }
  statement {
    sid     = "EbHealth"
    actions = ["elasticbeanstalk:PutInstanceStatistics"]
    resources = [
      "arn:aws:elasticbeanstalk:${var.region}:${data.aws_caller_identity.current.account_id}:application/${local.eb_name}",
      "arn:aws:elasticbeanstalk:${var.region}:${data.aws_caller_identity.current.account_id}:environment/${local.eb_name}/${local.eb_env_name}",
    ]
  }
  statement {
    sid       = "EbHealthRead"
    actions   = ["elasticbeanstalk:DescribeEvents", "elasticbeanstalk:DescribeEnvironmentHealth"]
    resources = ["*"]
  }
  statement {
    sid       = "DecryptWithTheSsmKey"
    actions   = ["kms:Decrypt"]
    resources = [data.aws_kms_alias.ssm.target_key_arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
  statement {
    sid       = "DescribeEfsForTheMountHelper"
    actions   = ["elasticfilesystem:DescribeMountTargets"]
    resources = [aws_efs_file_system.eb.arn]
  }
}

resource "aws_iam_role_policy" "eb_ec2" {
  name   = "${var.name_prefix}-eb-ec2"
  role   = aws_iam_role.eb_ec2.id
  policy = data.aws_iam_policy_document.eb_ec2.json
}

resource "aws_iam_instance_profile" "eb_ec2" {
  name = "${var.name_prefix}-eb-ec2"
  role = aws_iam_role.eb_ec2.name
}

# EB service role: health reporting and managed platform updates
data "aws_iam_policy_document" "eb_service_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["elasticbeanstalk.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = ["elasticbeanstalk"]
    }
  }
}

resource "aws_iam_role" "eb_service" {
  name               = "${var.name_prefix}-eb-service"
  assume_role_policy = data.aws_iam_policy_document.eb_service_assume.json
}

resource "aws_iam_role_policy_attachment" "eb_service" {
  for_each = toset([
    "arn:aws:iam::aws:policy/service-role/AWSElasticBeanstalkEnhancedHealth",
    "arn:aws:iam::aws:policy/AWSElasticBeanstalkManagedUpdatesCustomerRolePolicy",
  ])
  role       = aws_iam_role.eb_service.name
  policy_arn = each.value
}

# Jenkins runs on the API VM host and deploys from there with the VM's
# instance role (IMDS hop limit 1: build containers cannot use it).
# Put on the live VM only with jenkins_on_live_vm = true (see below).
resource "aws_iam_role" "jenkins" {
  name               = "${var.name_prefix}-jenkins"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

data "aws_iam_policy_document" "jenkins" {
  #checkov:skip=CKV_AWS_356:"*" only for ECR auth and read-only Describe*; ASG writes are limited by the environment tag
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImageScanFindings",
      "ecr:DescribeImages",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [for r in aws_ecr_repository.eb : r.arn]
  }
  # UpdateEnvironment reads the bundle with the caller's rights, ACL included
  statement {
    sid       = "UploadBundles"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:GetObjectAcl", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.eb_versions.arn}/*"]
  }
  statement {
    sid = "Deploy"
    actions = [
      "elasticbeanstalk:CreateApplicationVersion",
      "elasticbeanstalk:DescribeApplicationVersions",
      "elasticbeanstalk:DescribeEnvironments",
      "elasticbeanstalk:DescribeEvents",
      "elasticbeanstalk:UpdateEnvironment",
    ]
    resources = [
      aws_elastic_beanstalk_application.eb.arn,
      "arn:aws:elasticbeanstalk:${var.region}:${data.aws_caller_identity.current.account_id}:applicationversion/${local.eb_name}/*",
      "arn:aws:elasticbeanstalk:${var.region}:${data.aws_caller_identity.current.account_id}:environment/${local.eb_name}/${local.eb_env_name}",
    ]
  }
  # UpdateEnvironment runs with the caller's rights on the stack EB made for
  # the environment. Read-only everywhere, changes only on that stack and
  # its Auto Scaling group. If a deploy still fails with AccessDenied, add
  # the one action CloudTrail names, not AdministratorAccess-AWSElasticBeanstalk.
  statement {
    sid = "DeployReadOnly"
    actions = [
      "autoscaling:Describe*",
      "cloudformation:DescribeStack*",
      "cloudformation:GetTemplate",
      "cloudformation:ListStackResources",
      "ec2:Describe*",
      "elasticbeanstalk:DescribeEnvironmentResources",
      "elasticbeanstalk:ListPlatformVersions",
      "elasticloadbalancing:Describe*",
      "logs:DescribeLogGroups",
    ]
    resources = ["*"]
  }
  statement {
    sid = "DeployOnTheEnvironmentStack"
    actions = [
      "cloudformation:CancelUpdateStack",
      "cloudformation:UpdateStack",
    ]
    # Only this environment's stack, not every EB stack in the account
    resources = ["arn:aws:cloudformation:${var.region}:${data.aws_caller_identity.current.account_id}:stack/awseb-${aws_elastic_beanstalk_environment.staging.id}-stack/*"]
  }
  statement {
    sid = "DeployOnTheEnvironmentAsg"
    actions = [
      "autoscaling:ResumeProcesses",
      "autoscaling:SuspendProcesses",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "autoscaling:ResourceTag/elasticbeanstalk:environment-name"
      values   = [local.eb_env_name]
    }
  }
  # HC-38, rolling deploy behind the ALB: EB adds a temporary batch to the
  # group, takes instances out of the target group while it deploys to
  # them, then shrinks the group again. Only on resources tagged with this
  # environment. Check CloudTrail after the first rolling deploy and add
  # only the action it names.
  statement {
    sid = "RollingDeployOnTheEnvironmentAsg"
    actions = [
      "autoscaling:SetDesiredCapacity",
      "autoscaling:TerminateInstanceInAutoScalingGroup",
      "autoscaling:UpdateAutoScalingGroup",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "autoscaling:ResourceTag/elasticbeanstalk:environment-name"
      values   = [local.eb_env_name]
    }
  }
  statement {
    sid = "RollingDeployOnTheEnvironmentTargets"
    actions = [
      "elasticloadbalancing:DeregisterTargets",
      "elasticloadbalancing:RegisterTargets",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/elasticbeanstalk:environment-name"
      values   = [local.eb_env_name]
    }
  }
  # The first deploy to a new environment creates the CloudWatch log
  # groups for the streamed logs (nginx, docker, hooks) with the caller's
  # rights and sets their retention. Only this environment's groups.
  statement {
    sid = "EbLogGroupsOfTheEnvironment"
    actions = [
      "logs:CreateLogGroup",
      "logs:PutRetentionPolicy",
    ]
    resources = ["arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/elasticbeanstalk/${local.eb_env_name}/*"]
  }
  # Behind the ALB every deploy updates the environment stack (the new
  # version is a stack parameter), and CloudFormation fetches the stack
  # template and the version from EB buckets with the caller's rights, by
  # object version. Without this, UpdateStack fails with "S3 error: Access
  # Denied" (builds 14 to 16). Read-only part of the S3 statement in
  # AWSElasticBeanstalkManagedUpdatesCustomerRolePolicy.
  statement {
    sid = "EbStackTemplates"
    actions = [
      "s3:GetObject",
      "s3:GetObjectAcl",
      "s3:GetObjectVersion",
    ]
    resources = ["arn:aws:s3:::elasticbeanstalk-*/*"]
  }
  # EB copies the bundle into its own regional bucket
  statement {
    sid = "EbStorageBucket"
    actions = [
      "s3:CreateBucket",
      "s3:DeleteObject",
      "s3:GetBucketLocation",
      "s3:GetBucketPolicy",
      "s3:GetObject",
      "s3:GetObjectAcl",
      "s3:ListBucket",
      "s3:PutObject",
      "s3:PutObjectAcl",
    ]
    resources = [
      "arn:aws:s3:::elasticbeanstalk-${var.region}-${data.aws_caller_identity.current.account_id}",
      "arn:aws:s3:::elasticbeanstalk-${var.region}-${data.aws_caller_identity.current.account_id}/*",
    ]
  }
}

resource "aws_iam_role_policy" "jenkins" {
  name   = "${var.name_prefix}-jenkins-deploy"
  role   = aws_iam_role.jenkins.id
  policy = data.aws_iam_policy_document.jenkins.json
}

resource "aws_iam_instance_profile" "jenkins" {
  name = "${var.name_prefix}-jenkins"
  role = aws_iam_role.jenkins.name
}

# The VM reaches SSM through Default Host Management today. Once it has an
# instance profile the agent may use that instead, so the profile must carry
# the SSM rights too, or ssh over SSM and the Jenkins tunnel stop working.
resource "aws_iam_role_policy_attachment" "jenkins_ssm" {
  role       = aws_iam_role.jenkins.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# The provider has no resource that puts a profile on an instance it does
# not manage, and the live VM belongs to deploy/terraform. The script is
# idempotent and refuses to replace a profile someone else attached;
# setting the variable back to false takes the profile off again.
resource "terraform_data" "jenkins_on_live_vm" {
  count = var.jenkins_on_live_vm ? 1 : 0

  input = {
    instance = data.aws_instance.app.id
    profile  = aws_iam_instance_profile.jenkins.name
    script   = "${path.module}/scripts/jenkins-profile.sh"
    env = {
      AWS_PROFILE = var.aws_profile
      AWS_REGION  = var.region
    }
  }

  provisioner "local-exec" {
    command     = "${self.input.script} attach ${self.input.instance} ${self.input.profile}"
    environment = self.input.env
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${self.input.script} detach ${self.input.instance} ${self.input.profile}"
    environment = self.input.env
  }

  depends_on = [aws_iam_role_policy_attachment.jenkins_ssm, aws_iam_role_policy.jenkins]
}

# ------------------------------------------------------------ Beanstalk ---

data "aws_elastic_beanstalk_solution_stack" "docker" {
  most_recent = true
  name_regex  = "^64bit Amazon Linux 2023 (.*) running Docker$"
}

resource "aws_elastic_beanstalk_application" "eb" {
  name        = local.eb_name
  description = "Streetcode staging (HC-35)"

  appversion_lifecycle {
    service_role          = aws_iam_role.eb_service.arn
    max_count             = 15
    delete_source_from_s3 = true
  }
}

resource "aws_elastic_beanstalk_environment" "staging" {
  #checkov:skip=CKV_AWS_340:managed updates are on (dynamic setting, checkov cannot read it)
  #checkov:skip=CKV_AWS_312:enhanced health is on (dynamic setting, checkov cannot read it)
  name                = local.eb_env_name
  application         = aws_elastic_beanstalk_application.eb.name
  solution_stack_name = data.aws_elastic_beanstalk_solution_stack.docker.name
  tier                = "WebServer"

  # Jenkins deploys new versions; Terraform must not roll them back
  lifecycle {
    ignore_changes = [solution_stack_name, version_label]

    precondition {
      condition     = var.eb_max_instances >= var.eb_min_instances
      error_message = "eb_max_instances must not be below eb_min_instances."
    }
  }

  dynamic "setting" {
    for_each = merge({
      # ---- shape and placement
      "aws:elasticbeanstalk:environment|EnvironmentType"       = "LoadBalanced"
      "aws:elasticbeanstalk:environment|LoadBalancerType"      = "application"
      "aws:elasticbeanstalk:environment|ServiceRole"           = aws_iam_role.eb_service.arn
      "aws:ec2:vpc|VPCId"                                      = data.aws_vpc.default.id
      "aws:ec2:vpc|Subnets"                                    = join(",", sort(data.aws_subnets.default.ids))
      "aws:ec2:vpc|ELBSubnets"                                 = join(",", sort(data.aws_subnets.default.ids))
      "aws:ec2:vpc|ELBScheme"                                  = "public"
      "aws:ec2:vpc|AssociatePublicIpAddress"                   = "true"
      "aws:ec2:instances|InstanceTypes"                        = var.eb_instance_type
      "aws:autoscaling:launchconfiguration|IamInstanceProfile" = aws_iam_instance_profile.eb_ec2.name
      "aws:autoscaling:launchconfiguration|SecurityGroups"     = aws_security_group.eb.id
      "aws:autoscaling:launchconfiguration|DisableIMDSv1"      = "true"
      "aws:autoscaling:launchconfiguration|RootVolumeType"     = "gp3"
      "aws:autoscaling:launchconfiguration|RootVolumeSize"     = "20"

      # ---- HC-38 load balancer: TLS ends here with the ACM certificate.
      # Port 80 goes to nginx too, which redirects to HTTPS.
      "aws:elbv2:loadbalancer|SecurityGroups"                                = aws_security_group.alb.id
      "aws:elbv2:loadbalancer|ManagedSecurityGroup"                          = aws_security_group.alb.id
      "aws:elbv2:listener:443|Protocol"                                      = "HTTPS"
      "aws:elbv2:listener:443|SSLCertificateArns"                            = aws_acm_certificate_validation.site.certificate_arn
      "aws:elbv2:listener:443|SSLPolicy"                                     = "ELBSecurityPolicy-TLS13-1-2-2021-06"
      "aws:elasticbeanstalk:environment:process:default|Port"                = "80"
      "aws:elasticbeanstalk:environment:process:default|Protocol"            = "HTTP"
      "aws:elasticbeanstalk:environment:process:default|HealthCheckPath"     = "/healthz"
      "aws:elasticbeanstalk:environment:process:default|MatcherHTTPCode"     = "200"
      "aws:elasticbeanstalk:environment:process:default|DeregistrationDelay" = "20"

      # ---- deploys without downtime: one instance at a time leaves the
      # target group, updates and comes back while the others serve. Not
      # RollingWithAdditionalBatch: its extra instance does not fit the
      # account's 8 vCPU quota (build 17 failed with "vCPU limit of 8").
      "aws:elasticbeanstalk:command|DeploymentPolicy" = "Rolling"
      "aws:elasticbeanstalk:command|BatchSizeType"    = "Fixed"
      "aws:elasticbeanstalk:command|BatchSize"        = "1"

      # ---- scale out on CPU between eb_min_instances and eb_max_instances
      "aws:autoscaling:trigger|MeasureName"    = "CPUUtilization"
      "aws:autoscaling:trigger|Statistic"      = "Average"
      "aws:autoscaling:trigger|Unit"           = "Percent"
      "aws:autoscaling:trigger|Period"         = "5"
      "aws:autoscaling:trigger|BreachDuration" = "5"
      "aws:autoscaling:trigger|UpperThreshold" = tostring(var.eb_scale_up_cpu)
      "aws:autoscaling:trigger|LowerThreshold" = "20"

      # ---- health, logs, patching
      "aws:elasticbeanstalk:healthreporting:system|SystemType"         = "enhanced"
      "aws:elasticbeanstalk:cloudwatch:logs|StreamLogs"                = "true"
      "aws:elasticbeanstalk:cloudwatch:logs|RetentionInDays"           = "7"
      "aws:elasticbeanstalk:cloudwatch:logs|DeleteOnTerminate"         = "true"
      "aws:elasticbeanstalk:managedactions|ManagedActionsEnabled"      = "true"
      "aws:elasticbeanstalk:managedactions|PreferredStartTime"         = "Sun:07:30"
      "aws:elasticbeanstalk:managedactions:platformupdate|UpdateLevel" = "minor"

      # ---- plain settings. The predeploy hook splits EB's .env by prefix:
      # STREETCODE_*/ASPNETCORE_* go to the API, OAUTH2_PROXY_* to
      # oauth2-proxy, the rest stays with the hooks on the host.
      "aws:elasticbeanstalk:application:environment|AWS_REGION"                = var.region
      "aws:elasticbeanstalk:application:environment|ECR_REGISTRY"              = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"
      "aws:elasticbeanstalk:application:environment|EFS_ID"                    = aws_efs_file_system.eb.id
      "aws:elasticbeanstalk:application:environment|ASPNETCORE_ENVIRONMENT"    = var.eb_aspnetcore_environment
      "aws:elasticbeanstalk:application:environment|OAUTH2_PROXY_CLIENT_ID"    = var.eb_oauth_client_id
      "aws:elasticbeanstalk:application:environment|OAUTH2_PROXY_REDIRECT_URL" = "https://${local.site_host}/oauth2/callback"
      "aws:elasticbeanstalk:application:environment|OAUTH2_PROXY_GITHUB_ORG"   = var.eb_oauth_github_org
      "aws:elasticbeanstalk:application:environment|OAUTH2_PROXY_GITHUB_TEAM"  = var.eb_oauth_github_team
      "aws:elasticbeanstalk:application:environment|OAUTH2_PROXY_GITHUB_USERS" = join(",", var.eb_oauth_github_users)

      # ---- on/off by hand: eb_running = false scales the group to 0
      "aws:autoscaling:asg|MinSize" = var.eb_running ? tostring(var.eb_min_instances) : "0"
      "aws:autoscaling:asg|MaxSize" = var.eb_running ? tostring(var.eb_max_instances) : "0"

      # ---- HC-26 schedule, in UTC (EB has no time zone setting):
      # 00:00 UTC = 02:00 Kyiv, 07:00 UTC = 09:00 Kyiv in winter time.
      # From 29.03.2027 (summer time) these become 03:00 and 10:00 Kyiv.
      "aws:autoscaling:scheduledaction|NightStop|MinSize"            = "0"
      "aws:autoscaling:scheduledaction|NightStop|MaxSize"            = "0"
      "aws:autoscaling:scheduledaction|NightStop|DesiredCapacity"    = "0"
      "aws:autoscaling:scheduledaction|NightStop|Recurrence"         = var.eb_stop_cron_utc
      "aws:autoscaling:scheduledaction|MorningStart|MinSize"         = tostring(var.eb_min_instances)
      "aws:autoscaling:scheduledaction|MorningStart|MaxSize"         = tostring(var.eb_max_instances)
      "aws:autoscaling:scheduledaction|MorningStart|DesiredCapacity" = tostring(var.eb_min_instances)
      "aws:autoscaling:scheduledaction|MorningStart|Recurrence"      = var.eb_start_cron_utc
      # The provider cannot remove named EB settings (they stay in EB), so
      # the schedule is always declared and switched off with Suspend.
      "aws:autoscaling:scheduledaction|NightStop|Suspend"    = var.eb_schedule_enabled ? "false" : "true"
      "aws:autoscaling:scheduledaction|MorningStart|Suspend" = var.eb_schedule_enabled ? "false" : "true"
      },
      # Rolling updates of the launch configuration need instances to roll
      # through: EB rejects them when the group maximum is 0 (MinInstancesInService
      # 0 must be below MaxSize 0). With eb_running = false they are off.
      var.eb_running ? {
        "aws:autoscaling:updatepolicy:rollingupdate|RollingUpdateEnabled" = "true"
        "aws:autoscaling:updatepolicy:rollingupdate|RollingUpdateType"    = "Health"
        "aws:autoscaling:updatepolicy:rollingupdate|MaxBatchSize"         = "1"
        } : {
        "aws:autoscaling:updatepolicy:rollingupdate|RollingUpdateEnabled" = "false"
    })
    content {
      namespace = split("|", setting.key)[0]
      # Scheduled actions carry a resource name: namespace|resource|option
      name     = length(split("|", setting.key)) == 3 ? split("|", setting.key)[2] : split("|", setting.key)[1]
      resource = length(split("|", setting.key)) == 3 ? split("|", setting.key)[1] : ""
      value    = setting.value
    }
  }

  # Secrets: EB reads them from SSM when the instance boots and passes them
  # to the containers through the generated .env. Values never touch
  # Terraform state or git.
  dynamic "setting" {
    for_each = local.eb_ssm_refs
    content {
      namespace = "aws:elasticbeanstalk:application:environmentsecrets"
      name      = setting.key
      value     = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.eb_ssm_prefix}/${setting.value}"
    }
  }

  depends_on = [
    aws_efs_mount_target.eb,
    aws_iam_role_policy.eb_ec2,
    aws_iam_role_policy_attachment.eb_ec2_managed,
    aws_iam_role_policy_attachment.eb_service,
  ]
}
