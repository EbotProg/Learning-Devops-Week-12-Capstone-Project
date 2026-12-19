output "cluster_name" {
  value = module.eks.cluster_name
}

output "region" {
  value = var.region
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

output "nat_public_ip" {
  description = "Add to Atlas -> Network Access (changes every time the platform is recreated)"
  value       = module.vpc.nat_public_ips[0]
}

output "lbc_role_arn" {
  value = module.lbc_irsa.iam_role_arn
}

output "eso_role_arn" {
  value = module.eso_irsa.iam_role_arn
}
