#---------------- Input Variables ----------------

variable "key_name" {
  description = "Existing EC2 key pair (created by the ssh-keygen workflow) used by the bastion-SSH deploy path"
  type        = string
  default     = "github-bastion-key"
}

variable "ssh_allowed_cidr" {
  description = "CIDR allowed to SSH to the bastion. GitHub-hosted runners use changing IPs, so default is open; restrict if you can."
  type        = string
  default     = "0.0.0.0/0"
}
