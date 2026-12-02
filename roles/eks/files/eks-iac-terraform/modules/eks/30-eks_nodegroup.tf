resource "aws_eks_node_group" "ng1" {
  cluster_name    = aws_eks_cluster.eks.name
  node_group_name = "ng-${aws_eks_cluster.eks.name}"
  node_role_arn   = aws_iam_role.role_for_nodegroup.arn
  subnet_ids      = var.private_subnets
  instance_types  = [var.instance_type]

  scaling_config {
    desired_size = 2
    max_size     = 2
    min_size     = 1
  }
  region = var.region

  update_config {
    max_unavailable = 1
  }

  depends_on = [
    aws_eks_addon.kube-proxy,
    aws_eks_addon.vpc-cni,
    aws_iam_role_policy_attachment.ng-role-AmazonEKSWorkerNodePolicy,
    aws_iam_role_policy_attachment.ng-role-AmazonEKS_CNI_Policy,
    aws_iam_role_policy_attachment.ng-role-AmazonEC2ContainerRegistryReadOnly,
    aws_eks_access_entry.eks_access_entry_for_whoami
  ]
  tags = {
    "managedBy" : "terraform"
  }
}

resource "aws_iam_role" "role_for_nodegroup" {
  name = "eks-nodegroup-role-${aws_eks_cluster.eks.name}"

  assume_role_policy = jsonencode({
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
    Version = "2012-10-17"
  })
}

resource "aws_iam_role_policy_attachment" "ng-role-AmazonEKSWorkerNodePolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.role_for_nodegroup.name
}

resource "aws_iam_role_policy_attachment" "ng-role-AmazonEKS_CNI_Policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.role_for_nodegroup.name
}

resource "aws_iam_role_policy_attachment" "ng-role-AmazonEC2ContainerRegistryReadOnly" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.role_for_nodegroup.name
}



###############################################################################################

# This IAM user (the IAM account used by Terraform now) access entry for EKS cluster
# EKS access entry and its role for the user whose access key is used for this Terraform config.
# Without this, EKS console looks so messy because this user doesn't have access to see
# whats going in that EKS cluster. 
data "aws_caller_identity" "whoami" {}

resource "aws_eks_access_entry" "eks_access_entry_for_whoami" {
  cluster_name  = aws_eks_cluster.eks.name
  principal_arn = data.aws_caller_identity.whoami.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "eks_access_policy_association_to_whoami" {
  depends_on    = [aws_eks_access_entry.eks_access_entry_for_whoami]
  cluster_name  = aws_eks_cluster.eks.name
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  principal_arn = data.aws_caller_identity.whoami.arn
  access_scope {
    type = "cluster"
  }
}


###### coredns (Default for installing with EKS console normal mode)
resource "aws_eks_addon" "coredns" {
  depends_on                  = [aws_eks_node_group.ng1]
  cluster_name                = aws_eks_cluster.eks.name
  addon_name                  = "coredns"
  addon_version               = data.aws_eks_addon_version.this["coredns"].version
  resolve_conflicts_on_update = "PRESERVE"
}


######  ExternalDNS is watcher for  gateway and ingress objects if there there is any 
#       hostname is defined. If so, it adds that to Route53

# Route53 Permissions Policy
resource "aws_iam_policy" "external-dns-policy" {
  name        = "ExternalDNSGatewayAPIPolicy-${aws_eks_cluster.eks.name}"
  description = "ExternalDNS access to Route53 records"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["route53:ChangeResourceRecordSets"]
        Resource = ["arn:aws:route53:::hostedzone/*"]
      },
      {
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:ListResourceRecordSets",
          "route53:ListTagsForResources"
        ]
        Resource = ["*"]
      }
    ]
  })
}

resource "aws_iam_role" "external-dns-role" {
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  name               = "external-dns-role-for-${aws_eks_cluster.eks.name}-external-dns"
}

resource "aws_iam_role_policy_attachment" "name" {
  policy_arn = aws_iam_policy.external-dns-policy.arn
  role       = aws_iam_role.external-dns-role.name
}

resource "aws_eks_addon" "external-dns" {
  cluster_name                = aws_eks_cluster.eks.name
  addon_name                  = "external-dns"
  addon_version               = data.aws_eks_addon_version.this["external-dns"].version
  resolve_conflicts_on_update = "PRESERVE"
  pod_identity_association {
    role_arn        = aws_iam_role.external-dns-role.arn
    service_account = "external-dns"
  }

  configuration_values = jsonencode({
    sources       = ["gateway-httproute"]
    domainFilters = [var.hosted_zone_name]
    policy        = "sync"
    txtOwnerId    = var.project_name
    # "sync" (create/update/delete) or "upsert-only" (create/update only)
  })
  namespace_config {
    namespace = "external-dns"
  }
}


