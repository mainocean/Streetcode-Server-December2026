variable "region" {
  description = "AWS region for all resources: the Free plan SCP allows only the project region"
  type        = string
  default     = "eu-north-1"
}

variable "aws_profile" {
  description = "AWS CLI profile of the IAM user that runs Terraform"
  type        = string
  default     = "streetcode"
}

variable "admin_cidr" {
  description = "Your public IP as /32: the default source allowed to open the site on port 80"
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && endswith(var.admin_cidr, "/32")
    error_message = "admin_cidr must be a single address, e.g. 203.0.113.10/32."
  }
}

variable "http_cidr" {
  description = "Who may open the site on port 80. Defaults to admin only: Swagger is on in the dev stand."
  type        = string
  default     = null
}

variable "ssh_public_key_path" {
  description = "Public half of the key used for SSH"
  type        = string
  default     = "~/.ssh/streetcode_aws.pub"
}

variable "instance_type" {
  description = "MS SQL + the API + image builds on the host: 8 GB. The Free plan runs only free-tier-eligible types"
  type        = string
  default     = "m7i-flex.large"
}

variable "root_volume_gb" {
  description = "Root disk size, GB: the Oracle AWS image itself is 37 GB"
  type        = number
  default     = 40
}

variable "ami_name_tag" {
  description = "Name tag of the AMI imported from Oracle's official AWS image"
  type        = string
  default     = "ol9u8-x86_64-aws-b294"
}

variable "edge_instance_type" {
  description = "Edge VM: host nginx only, 2 GB is plenty. The client is built on the API VM"
  type        = string
  default     = "t3.small"
}

variable "schedule_enabled" {
  description = "HC-26: start and stop the staging VMs on schedule. false keeps the schedules but pauses them"
  type        = bool
  default     = true
}

variable "schedule_timezone" {
  description = "Time zone of the schedule: Kyiv time, summer time included"
  type        = string
  default     = "Europe/Kyiv"
}

variable "schedule_start_cron" {
  description = "When the VMs start: every day at 09:00 (decided at meeting 07, 14.12.2026)"
  type        = string
  default     = "cron(0 9 * * ? *)"
}

variable "schedule_stop_cron" {
  description = "When the VMs stop: every day at 02:00, no days off"
  type        = string
  default     = "cron(0 2 * * ? *)"
}
