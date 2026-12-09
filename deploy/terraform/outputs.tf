output "public_ip" {
  description = "Put this into ansible/inventory.ini"
  value       = aws_instance.app.public_ip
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
