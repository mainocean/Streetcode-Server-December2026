# HC-35: Elastic Beanstalk staging

variable "region" {
  description = "AWS region: the Free plan SCP allows only the project region"
  type        = string
  default     = "eu-north-1"
}

variable "aws_profile" {
  description = "AWS CLI profile of the IAM user that runs Terraform"
  type        = string
  default     = "streetcode"
}

variable "name_prefix" {
  description = "Prefix of every resource name. streetcode-test for the test copy; the live stack takes over with streetcode"
  type        = string
  default     = "streetcode-test"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,24}$", var.name_prefix))
    error_message = "name_prefix: 3-25 lowercase letters, digits and dashes (S3, ECR and EB name rules)."
  }
}

variable "ssm_prefix" {
  description = "SSM Parameter Store path of the stack's secrets, apart from the live /streetcode/staging"
  type        = string
  default     = "/streetcode-test/staging"

  validation {
    condition     = can(regex("^/[A-Za-z0-9_./-]+[^/]$", var.ssm_prefix))
    error_message = "ssm_prefix must start with / and not end with /."
  }
}

variable "app_instance_name" {
  description = "Name tag of the live API VM that keeps MS SQL and Jenkins (read-only here)"
  type        = string
  default     = "streetcode-dev"
}

variable "app_security_group_name" {
  description = "Security group of the live API VM (read-only here, see live_sql_access)"
  type        = string
  default     = "streetcode-app"
}

variable "live_sql_access" {
  description = "Add a rule to the live streetcode-app group: MS SQL 1433 from the EB instance. The only change this module makes to a live resource"
  type        = bool
  default     = false
}

variable "admin_cidr" {
  description = "Your public IP as /32: the default source allowed on the load balancer (80 and 443)"
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0))
    error_message = "admin_cidr must be a CIDR, e.g. 203.0.113.10/32."
  }
}

variable "http_cidr" {
  description = "Who may open the site through the load balancer (oauth2-proxy still asks for a GitHub sign-in). Defaults to admin_cidr"
  type        = string
  default     = null
}

variable "eb_instance_type" {
  description = "EB instance: nginx + oauth2-proxy + the API (MS SQL stays on the API VM). 2 GB is enough"
  type        = string
  default     = "t3.small"
}

variable "eb_aspnetcore_environment" {
  description = "Same as the API VM stack: Local turns on Swagger and skips the Hangfire downloads"
  type        = string
  default     = "Local"
}

variable "eb_oauth_client_id" {
  description = "Client ID of the GitHub OAuth App (public). Its secret goes to SSM, see deploy/eb/README.md"
  type        = string
}

variable "eb_oauth_github_org" {
  description = "Only members of this GitHub organisation may sign in"
  type        = string
  default     = "project-studying-dotnet"
}

variable "eb_oauth_github_team" {
  description = "...and of this team in it"
  type        = string
  default     = "net-team-december2026"
}

variable "eb_oauth_github_users" {
  description = "Fallback logins when the org blocks the team check for third-party OAuth Apps"
  type        = list(string)
  default     = []
}

variable "eb_optional_secrets" {
  description = "Extra API settings => SSM parameter name under ssm_prefix, only for parameters that exist (e.g. { STREETCODE_Payment__Token = \"monobank_token\" })"
  type        = map(string)
  default     = {}
}

variable "eb_stop_cron_utc" {
  description = "When EB scales to 0 instances, cron in UTC. 00:00 UTC = 02:00 Kyiv (winter)"
  type        = string
  default     = "0 0 * * *"
}

variable "eb_start_cron_utc" {
  description = "When EB scales back to 1 instance, cron in UTC. 07:00 UTC = 09:00 Kyiv (winter)"
  type        = string
  default     = "0 7 * * *"
}

variable "eb_schedule_enabled" {
  description = "Stop at eb_stop_cron_utc and start at eb_start_cron_utc every day. Off: the environment is switched by hand with eb_running"
  type        = bool
  default     = true
}

variable "eb_running" {
  description = "Instances between eb_min_instances and eb_max_instances (true) or none (false). With the schedule on, the next scheduled action overrides it"
  type        = bool
  default     = true
}

variable "jenkins_on_live_vm" {
  description = "Put the Jenkins instance profile on the live API VM (app_instance_name) so the Jenkinsfile can deploy to EB. False takes it off again"
  type        = bool
  default     = false
}

# ------------------------------------------------- HC-38: domain and ALB ---

variable "domain_name" {
  description = "Zone delegated to Route 53, e.g. streetcodelab.brewly.online (a subdomain of a domain whose DNS is elsewhere). Its NS records go to the parent zone (output route53_name_servers)"
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain_name))
    error_message = "domain_name must be a lower-case domain, e.g. streetcodelab.brewly.online."
  }
}

variable "site_subdomain" {
  description = "Host of the site under domain_name: empty -> the zone itself (streetcodelab.brewly.online), staging -> staging.<domain_name>"
  type        = string
  default     = ""
}

variable "eb_min_instances" {
  description = "Instances behind the ALB at least: 2 keeps the site up while one is replaced or deployed"
  type        = number
  default     = 2

  validation {
    condition     = var.eb_min_instances >= 1
    error_message = "eb_min_instances must be at least 1."
  }
}

variable "eb_max_instances" {
  description = "Upper limit for scaling out on CPU"
  type        = number
  default     = 4
  # Not below eb_min_instances: checked by a precondition on the environment
  # (Terraform 1.7 cannot compare two variables in a validation block)
}

variable "eb_scale_up_cpu" {
  description = "Average CPU, percent, over 5 minutes that adds an instance (below 20 percent one is removed)"
  type        = number
  default     = 60
}
