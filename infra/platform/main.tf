# =============================================================================
# PLATFORM stack — the expensive, hourly-billed part. Created for a session,
# destroyed after it. Replaces Week 9's eksctl cluster.yaml one-for-one:
#
#   eksctl cluster.yaml                     ->  here
#   -------------------------------------------------------------------------
#   VPC, public+private subnets, NAT        ->  module.vpc
#   EKS control plane, withOIDC: true       ->  module.eks (IRSA provider built in)
#   managedNodeGroups ng-default            ->  eks_managed_node_groups.default
#   addons vpc-cni/coredns/kube-proxy/      ->  cluster_addons
#          metrics-server
#   iam.serviceAccounts (LBC, ESO)          ->  module.lbc_irsa, module.eso_irsa
# =============================================================================

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

# -----------------------------------------------------------------------------
# Network
# -----------------------------------------------------------------------------
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr
  azs  = local.azs

  private_subnets = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 3, i)]     # /19 each: room for pod IPs (VPC CNI)
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 3, i + 4)] # /19 each

  enable_nat_gateway   = true
  single_nat_gateway   = true # cost trade-off: one NAT instead of one per AZ
  enable_dns_hostnames = true

  # Without these tags the Load Balancer Controller fails with
  # "couldn't auto-discover subnets" (eksctl added them for us in Week 9)
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
  }
}

# -----------------------------------------------------------------------------
# EKS
# -----------------------------------------------------------------------------
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = var.cluster_name
  cluster_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets # nodes in private subnets, like Week 9

  cluster_endpoint_public_access           = true # so CloudShell / your PC can reach the API
  enable_cluster_creator_admin_permissions = true # access entry for whoever runs apply
  enable_irsa                              = true # = eksctl's `withOIDC: true`

  cluster_addons = {
    vpc-cni = {
      before_compute = true # networking must exist before nodes join
    }
    coredns        = {}
    kube-proxy     = {}
    metrics-server = {} # needed by the HPA in the Helm chart
  }

  # The EKS metrics-server add-on listens on 10251. The module's default node SG rules
  # don't open it to the control plane, so the HPA couldn't read CPU metrics.
  node_security_group_additional_rules = {
    ingress_cluster_metrics_server = {
      description                   = "Control plane to metrics-server"
      protocol                      = "tcp"
      from_port                     = 10251
      to_port                       = 10251
      type                          = "ingress"
      source_cluster_security_group = true
    }
  }

  eks_managed_node_groups = {
    default = {
      ami_type       = "AL2023_x86_64_STANDARD" # x86_64: your images are amd64; AL2 isn't published for new versions
      instance_types = [var.node_instance_type]
      min_size       = 2
      desired_size   = 2
      max_size       = 3
      labels         = { role = "general" }
    }
  }
}

# -----------------------------------------------------------------------------
# IRSA roles (each controller gets its own role, bound to ONE ServiceAccount)
# -----------------------------------------------------------------------------
module "lbc_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name                              = "${var.cluster_name}-aws-load-balancer-controller"
  attach_load_balancer_controller_policy = true # the official controller policy, maintained by the module

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }
}

module "eso_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name                      = "${var.cluster_name}-external-secrets"
  attach_external_secrets_policy = true
  # Only the app's secret. The "-*" matches the 6 random characters AWS appends to secret ARNs.
  external_secrets_secrets_manager_arns = [
    "arn:aws:secretsmanager:${var.region}:${data.aws_caller_identity.current.account_id}:secret:${var.app_secret_name}-*"
  ]
  # SSM Parameter Store isn't used. The module's default would allow reading ALL
  # parameters, so point it at one name that doesn't exist instead.
  external_secrets_ssm_parameter_arns = [
    "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter/capstone-unused"
  ]

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["external-secrets:external-secrets"]
    }
  }
}
