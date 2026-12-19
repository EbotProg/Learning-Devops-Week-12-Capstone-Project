variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "cluster_name" {
  type    = string
  default = "capstone"
}

variable "kubernetes_version" {
  description = <<-EOT
    Use a version in STANDARD support (extended support costs ~6x more per hour).
      aws eks describe-cluster-versions --region eu-north-1 \
        --query 'clusterVersions[].[clusterVersion,status]' --output table
  EOT
  type        = string
  default     = "1.36" # same as the Week 9 eksctl cluster
}

variable "vpc_cidr" {
  type    = string
  default = "192.168.0.0/16" # same range eksctl used in Week 9
}

variable "node_instance_type" {
  description = <<-EOT
    The AWS Free plan only launches free-tier-eligible types (t3.medium was rejected
    in Week 9). m7i-flex.large: 2 vCPU, 8 GiB, x86_64, 29 pods/node.
  EOT
  type        = string
  default     = "m7i-flex.large"
}

variable "app_secret_name" {
  description = "Secrets Manager secret the External Secrets Operator may read"
  type        = string
  default     = "crud/backend"
}
