output "public_ip" {
  description = "Put this into ansible/inventory.ini"
  value       = aws_instance.app.public_ip
}

output "ami" {
  description = "Which image was used: check the owner is Oracle"
  value       = "${data.aws_ami.oracle_linux_9.name} (${data.aws_ami.oracle_linux_9.id})"
}

output "ssh" {
  value = "ssh -i ~/.ssh/streetcode_aws ec2-user@${aws_instance.app.public_ip}"
}
