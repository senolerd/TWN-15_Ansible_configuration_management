variable "region" { type = string }
variable "project_name" { type = string }
variable "instance_type" { type = string }
variable "private_subnets" { type = list(string) }
variable "hosted_zone_name" { type = string }
variable "k8s_version" { 
  type = string 
  default = "1.36"
  }
