# Full addon list for default console EKS install
# - Amazon EKS Pod Identity Agent
# - Amazon VPC CNI (role needed)
# - kube-proxy 
# - CoreDNS 
# - External DNS (role needed)

# - Node monitoring agent
# - Metrics Server

# Pull cluster version matching addon versions 
data "aws_eks_addon_version" "this" {
  for_each           = toset(["vpc-cni", "kube-proxy", "coredns", "eks-pod-identity-agent", "external-dns"])
  addon_name         = each.key
  kubernetes_version = var.k8s_version
  most_recent        = false
}

##############################################################

# EKS Pod Identity Trust Policy
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

##############################################################

###### Pod Identity agent addon (Default for installing with EKS console normal mode)
resource "aws_eks_addon" "eks-pod-identity-agent" {
  cluster_name                = aws_eks_cluster.eks.name
  addon_name                  = "eks-pod-identity-agent"
  addon_version               = data.aws_eks_addon_version.this["eks-pod-identity-agent"].version
  resolve_conflicts_on_update = "PRESERVE"
}


###### Amazon VPC CNI (Default for installing with EKS console normal mode)

resource "aws_iam_role" "vpc-cni-pod-identity-role" {
  name               = "pod-identity-role-for-${aws_eks_cluster.eks.name}-vpc-cni"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy_attachment" "vpc-cni-role-policy-attachment" {
  role       = aws_iam_role.vpc-cni-pod-identity-role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy" # it is aws managed
}

resource "aws_eks_addon" "vpc-cni" {
  depends_on    = [aws_eks_addon.eks-pod-identity-agent, aws_iam_role_policy_attachment.vpc-cni-role-policy-attachment]
  cluster_name  = aws_eks_cluster.eks.name
  addon_name    = "vpc-cni"
  addon_version = data.aws_eks_addon_version.this["vpc-cni"].version
  # addon_version               = "v1.22.3-eksbuild.1"
  resolve_conflicts_on_update = "OVERWRITE"

  configuration_values = jsonencode({
    env = {
      ENABLE_PREFIX_DELEGATION = "true"
      # By default, each pod uses one IP slot on the node’s network interfaces, and a t3.medium only has about 15 slots, 
      # so it caps at 17 pods. Prefix delegation makes each slot hold a block of 16 IPs instead of one, so the same node 
      # can run about 110 pods. I hit the 17-pod limit deploying kube-prometheus-stack, and this was the fix.”
      WARM_PREFIX_TARGET = "1"
    }
  })

  pod_identity_association {
    role_arn        = aws_iam_role.vpc-cni-pod-identity-role.arn
    service_account = "aws-node"
  }
  namespace_config {
    namespace = "kube-system"
  }
}




###### kube-proxy (Default for installing with EKS console normal mode)
resource "aws_eks_addon" "kube-proxy" {
  depends_on                  = [aws_eks_cluster.eks]
  cluster_name                = aws_eks_cluster.eks.name
  addon_name                  = "kube-proxy"
  addon_version               = data.aws_eks_addon_version.this["kube-proxy"].version
  resolve_conflicts_on_update = "PRESERVE"
}


