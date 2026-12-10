variable "region" {
  type    = string
  default = "eu-west-3"
}

variable "vpc_cidr" {
  type    = string
  default = "10.30.0.0/16"
}

variable "azs" {
  type    = list(string)
  default = ["eu-west-3a", "eu-west-3b", "eu-west-3c"]
}

variable "cluster_version" {
  type    = string
  default = "1.31"
}

variable "system_ami_type" {
  type    = string
  default = "AL2023_x86_64_STANDARD"
}

variable "system_instance_types" {
  type    = list(string)
  default = ["m7g.large"]
}

# No default on purpose: the operator IP must not be committed. Supply it via
#   export TF_VAR_cluster_public_access_cidrs='["<your-ip>/32"]'
# or a gitignored *.auto.tfvars file.
variable "cluster_public_access_cidrs" {
  description = "CIDR blocks allowed to reach the EKS public API endpoint."
  type        = list(string)
  sensitive   = true
}
