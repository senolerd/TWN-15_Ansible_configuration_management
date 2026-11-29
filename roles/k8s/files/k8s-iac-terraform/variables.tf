variable "project_name" { 
  type = string 
  default = "n/a"
  }

variable "region" { 
  type = string 
  default = "n/a"
  }

variable "vpc_cidr" { 
  type = string 
  default = "n/a"
  }

variable "private_subnets" {
  type = list(string)
  }

variable "instance_type" { 
  type = string
  }

variable "hosted_zone_name" {
  description = "Domain name that hosted from AWS account holder"
  type = string
  default = "did-you-forgot-to-change-me.com"
  }

variable "k8s_version" { 
  type = string 
  default = "1.36"
  }
