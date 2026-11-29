module "eks" {
  source                     = "./modules/eks"
  project_name               = replace(var.project_name, "-", "_")
  region                     = var.region
  private_subnets            = var.private_subnets
  instance_type              = var.instance_type
  hosted_zone_name           = var.hosted_zone_name
  k8s_version                = var.k8s_version
}
