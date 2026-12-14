# HC-35: Elastic Beanstalk staging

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

variable "eb_acme_email" {
  description = "Let's Encrypt account e-mail (expiry notices). Set it in terraform.tfvars"
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.eb_acme_email))
    error_message = "eb_acme_email must be an e-mail address."
  }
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
  description = "Extra API settings => SSM parameter name under /streetcode/staging/, only for parameters that exist (e.g. { STREETCODE_Payment__Token = \"monobank_token\" })"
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
