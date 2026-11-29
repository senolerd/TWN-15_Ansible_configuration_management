project_name = "ansible-jenkins"
region       = "us-east-1"
environment = "prod"
instance_type = "t3.small"
keypair_name = "devops-key" #on aws
domain_name = "senolerd.xyz"


# VPC settings
vpc_cidr = "10.10.0.0/16"
subnets = {
  # Private subnets are created for further possible expanding 
  subnet1 = { cidr = "10.10.1.0/24", az = "us-east-1a", is_public = false }
  subnet2 = { cidr = "10.10.2.0/24", az = "us-east-1a", is_public = true }
}

# Jenkins bootstrap settings
jenkins_apt_pkcs= ["openjdk-25-jre", "ansible", "python3-boto3", "nodejs", "npm", "docker" ]
jenkins_plugins=["ssh-agent", "ssh-steps"]

# Ansible bootstrap settings
ansible_ctl_apt_pkcs=["ansible", "python3-boto3"]

# Workstations bootstrap settings
workstation_apt_pkcs=[] # leaving this to overlay ansible playbook
workstation_public_ports = ["80", "443", "8080"]
