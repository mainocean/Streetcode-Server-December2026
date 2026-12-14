output "public_ip" {
  description = "Elastic IP of the site: stays the same across stop/start (HC-23)"
  value       = aws_eip.site.public_ip
}

output "ami" {
  description = "Which image was used: the AMI imported from Oracle's AWS build"
  value       = "${data.aws_ami.oracle_linux_9.tags["Name"]} (${data.aws_ami.oracle_linux_9.id})"
}

output "instance_id" {
  description = "HostName of the streetcode-dev entry in ~/.ssh/config (SSH goes through SSM)"
  value       = aws_instance.app.id
}

output "ssh" {
  description = "Port 22 is closed: log in through the SSM ProxyCommand"
  value       = "ssh streetcode-dev"
}

output "edge_instance_id" {
  description = "HostName of the streetcode-edge entry in ~/.ssh/config (SSH goes through SSM)"
  value       = aws_instance.edge.id
}

output "schedule" {
  description = "HC-26: when the staging VMs start and stop"
  value       = "start ${var.schedule_start_cron}, stop ${var.schedule_stop_cron}, ${var.schedule_timezone}${var.schedule_enabled ? "" : " (paused)"}"
}
