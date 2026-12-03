# TWN-15 — Ansible configuration management for a Java + MariaDB app on AWS (EC2 and EKS)

Chapter 15 (Ansible) of the TechWorld with Nana DevOps Bootcamp. Ansible takes one application from an empty AWS account to a running deployment in two ways: once on plain **EC2** and once on **EKS**. The application is [Spring PetClinic](https://github.com/spring-projects/spring-petclinic), a Java/Gradle web app backed by MariaDB.

The app itself isn't the interesting part. The interesting part is how Ansible is used around it:
- On EC2, Ansible bootstraps a **remote Ansible controller inside the VPC**. The controller reaches the private database host through a **dynamic EC2 inventory** and authenticates to AWS with an **IAM instance profile** instead of copied keys.
- On EKS, Ansible orchestrates the whole chain: a temporary **build host**, an image in **ECR**, a **Terraform**-managed cluster, **Gateway API + AWS Load Balancer Controller** ingress, a pinned **Helm** database and a per-commit app deployment.

**How it's used:** a vars file is a *deployment request*. It says which commit of which repo goes where (EC2 or EKS, which region, which sizes). Ansible does the rest. Deploying a new commit means writing a new vars file and running one command. Any CI system could make that call, but CI isn't the topic of this repo. See the [vars file reference](#vars-file-reference) for the full interface.

> **Note for graders:** the bootcamp's `bootcamp-java-mysql-project` doesn't build as shipped (Gradle 4.10 wrapper with Spring Boot 3.2.1, `javax.*` imports, JUnit 4). This repo deploys the maintained Spring PetClinic instead, which exercises the same Java + MySQL-compatible database deployment.

## Technologies used

- **Cloud (AWS):** EC2, VPC (public/private subnets, NAT gateway), IAM (instance profiles, EKS Pod Identity), ECR, EKS, ALB, ACM, Route 53
- **Configuration management:** Ansible (roles, `amazon.aws.aws_ec2` dynamic inventory, Ansible Vault, `block`/`rescue`), Ansible Galaxy (`geerlingguy.mysql`)
- **Infrastructure as Code:** Terraform (EKS cluster, add-ons, node group, IAM), driven from Ansible
- **Containers & Kubernetes:** Podman (Docker-compatible), Kubernetes, Helm, Gateway API, AWS Load Balancer Controller, ExternalDNS
- **Application stack:** Java 17 (Eclipse Temurin / OpenJDK), Gradle, Spring Boot, MariaDB, systemd
- **OS:** Ubuntu and RHEL 10 (both tested for the EC2 flow)

## Table of contents

- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [EC2 flow](#ec2-flow)
- [EKS flow](#eks-flow)
- [Vars file reference](#vars-file-reference)
- [Getting started](#getting-started)
- [Security notes](#security-notes)
- [Known limitations / next steps](#known-limitations--next-steps)
- [Credits](#credits)

## Architecture

**EC2 flow** (`playbooks/deploy_ec2.yml`):

```
 Workstation (ansible-playbook)
   │  Play 1 (localhost): VPC, subnets, IGW, NAT GW, security groups,
   │                      IAM role + instance profile, controller EC2
   │
   │  Play 2 (SSH, public-IP inventory)
   ▼
┌─────────────────────────────── VPC ─────────────────────────────────────┐
│  public subnet                                                          │
│  ┌───────────────────────────┐    nested ansible-playbook runs          │
│  │ Ansible controller (EC2)  │──── (private-IP inventory, SSH) ──┐      │
│  │  - instance profile       │                                   │      │
│  │  - builds PetClinic jar   │                                   ▼      │
│  └───────────────────────────┘   ┌────────────────────┐  ┌───────────┐  │
│                                  │ Frontend EC2       │  │ MariaDB   │  │
│      Internet ── :8080 ───────▶  │ java -jar (systemd)│─▶│ EC2 :3306 │  │
│                                  └────────────────────┘  └───────────┘  │
│                                    public subnet         private subnet │
└─────────────────────────────────────────────────────────────────────────┘
```

**EKS flow** (`playbooks/deploy_eks.yml`):

```
 Workstation (ansible-playbook, localhost play)
   │
   ├─▶ VPC + NAT GW (reuses the infrastructures role)
   ├─▶ Builder EC2 (delegate_to) ── gradle build ── podman build/push ──▶ ECR :<commit>
   ├─▶ Terraform: EKS cluster, add-ons, node group, Pod Identity roles
   ├─▶ Helm/K8s: Gateway API CRDs, AWS LBC, GatewayClass + Gateway (ALB)
   ├─▶ Helm: Bitnami MariaDB (chart + image pinned)
   └─▶ K8s: namespace petclinic-commit-<sha> ── Deployment, Service, HTTPRoute
                                                         │
          Route 53 record (ExternalDNS) ◀────────────────┤
          ALB + ACM certificate (LBC) ◀──────────────────┘
          https://petclinic-<sha>.<route53_domain>
```

**Design intent:** both flows start from the same per-environment vars file and the same network role, so the comparison is fair: the same app, the same network, two runtime platforms. On EC2, configuration is pushed from *inside* the VPC, because the database sits in a private subnet the workstation can't reach. On EKS, Ansible is the orchestrator and hands each layer to the tool that fits it: Terraform for the cluster, Helm for packaged software, plain manifests for the app.

## Repository layout

| Path | Purpose |
|---|---|
| `playbooks/deploy_ec2.yml` | EC2 flow: AWS infrastructure (play 1), then controller, database and app (play 2) |
| `playbooks/deploy_eks.yml` | EKS flow: one localhost play that runs the `eks` role |
| `playbooks/destroy_ec2.yml` | Tears down an EC2 deployment: everything tagged `project=<project_name>`, in dependency order |
| `playbooks/destroy_eks.yml` | Tears down the EKS platform: ALB via the Gateway, Terraform stack, ECR repository, builder and network |
| `roles/infrastructures/` | VPC, subnets, IGW, route tables, security groups, NAT gateway, controller IAM role and EC2 instance |
| `roles/ansible_controller/` | Turns the controller EC2 into an Ansible control node; its `files/` holds the nested playbooks that provision and configure the DB and frontend hosts |
| `roles/mariadb/` | Runs `geerlingguy.mysql` from the controller against the private DB host |
| `roles/java/` | Builds PetClinic on the controller and deploys it to the frontend as a systemd service |
| `roles/eks/` | EKS flow: builder host, image build/push, Terraform, Gateway API/LBC, MariaDB, app |
| `roles/eks/files/eks-iac-terraform/` | Terraform for the EKS cluster, add-ons, node group, LBC and ExternalDNS IAM |
| `inventories/` | `aws_ec2` dynamic inventories: public IPs (workstation → controller) and private IPs (controller → DB/frontend) |
| `EC2_dev_petclinic_vars.yml` | Vars file for the EC2 flow (region, subnets, AMIs, instance types, packages, app commit) |
| `K8s_petclinic_<commit>_vars.yml` | One vars file per deployed app commit for the EKS flow |
| `vault.yml_example` | Template for the Ansible Vault file holding the DB passwords |
| `requirements.yml` | Collections and roles installed **on the controller** |
| `collections/requirements.yml` | Collections needed **on the workstation** that runs the playbooks, with the minimum versions both flows were tested with. ansible-lint installs them automatically |
| `.ansible-lint` | Lint config: placeholder values for vars that are normally supplied at run time, and paths excluded from linting |
| `.ansible-lint-ignore` | Accepted lint exceptions, one `file rule` per line |
| `exercises/` | Earlier chapter-15 assignments, each with its own README (see below) |

### Exercises

| Path | What it is |
|---|---|
| `exercises/10-Nexus_artifactory_install_tarball/` | Install or upgrade Nexus Repository Manager 3 from the tarball |
| `exercises/20-Podman_over_EC2/` | Pull a private OCI image and run it in a Podman pod on EC2 |
| `exercises/30-Terraform_Ansible_EC2_Podman/` | Terraform provisions EC2, then hands off to Ansible via `local-exec` |
| `exercises/40-Terraform_Eks_Ansible_Platform/` | Unfinished: early EKS platform attempt; its ideas continue in `roles/eks/` |
| `exercises/50-Ansible_integration_in_Jenkins/` | Jenkins hands the job to an Ansible control node that uses a dynamic EC2 inventory: the pattern the EC2 flow builds on |

## EC2 flow

### Play 1: infrastructure (localhost)

1. **Credential check:** `aws_caller_info`. The play ends early with a clear message if AWS credentials are missing.
2. **Network:** a VPC with two public and two private subnets, an internet gateway, a public route table and a NAT gateway for the private subnets.
3. **Security groups:**
   - Controller: SSH only from the workstation's current public IP (`/32`, looked up at run time).
   - Frontend: `8080` from anywhere, SSH only from the controller's security group.
   - Database: `3306` only from the frontend's security group, SSH only from the controller's.
4. **Controller identity:** an IAM role and instance profile with a least-privilege inline policy (see [Security notes](#security-notes)).
5. **Controller EC2:** in a public subnet, with the instance profile attached and IMDSv2 enforced. Then `refresh_inventory`, so play 2 finds the new host through the dynamic inventory.

### Play 2: everything else runs on the controller

| Role | What it does |
|---|---|
| `ansible_controller` | Installs Ansible, boto3, AWS CLI v2 and JDK 17 (Temurin from Adoptium on RHEL 10, OpenJDK on Ubuntu). Copies over the vars file, private-IP inventory, `ansible.cfg`, nested playbooks, SSH key and a `0600` secrets file. Then runs four nested playbooks: create the DB EC2 (private subnet), prepare it, create the frontend EC2 (public subnet), prepare it. |
| `mariadb` | Nested run of `geerlingguy.mysql` against the DB host: database, app user, bind address. Runs on both RHEL and Debian via OS-specific role variables. |
| `java` | Checks out PetClinic at the commit in the vars file, builds it with Gradle **on the controller** and names the jar after the commit. A nested run then deploys it: copy the jar, point an `app.jar` symlink at it, write `/etc/<project>.env` (`0600`, root) and a systemd unit with `EnvironmentFile=`. Finally it deletes the SSH key and secrets file from the controller and waits for HTTP 200 on `:8080`. |

**Why a remote controller with nested runs.** The DB host has no public IP, so the workstation can't reach it. The controller sits in the VPC and uses a private-IP inventory instead. Each nested run is a small, separately debuggable playbook that can be re-run on the controller by hand. The trade-off is that the outer run only sees each nested run's exit code and output. Three things make that visible:
- **Real change status:** each nested task sets `changed_when` from the nested `PLAY RECAP`, so a re-run that changes nothing reports `ok`.
- **Readable failures:** one `rescue` prints the failed run's output line by line (`ansible_failed_result.stdout_lines`) and names the failed step.
- **No silent empty runs:** `host_pattern_mismatch = error` in both `ansible.cfg` files turns an empty inventory into a failure instead of a silent "success".

**Secrets in nested runs.** Passwords never appear on a command line. The controller gets a `0600` `secrets.yml` that the nested plays load with `vars_files`, and `geerlingguy.mysql` runs with `mysql_hide_passwords: true`. That's why the nested-run tasks don't need `no_log` and still show useful output.

**Database host from the inventory, not from files.** The frontend's JDBC URL takes the DB address from the dynamic inventory: `hostvars[groups['ec2_tags_<project>_db'] | first].private_ip_address`. Groups are built from the EC2 tags `project` and `infra_role` with `keyed_groups`.

## EKS flow

All of it runs as a single localhost play: `AWS_REGION` and a per-project kubeconfig (`K8S_AUTH_KUBECONFIG`) are set once in the play's `environment`.

1. **Network:** reuses the VPC and NAT gateway task files from `infrastructures` through `import_role` with `tasks_from`.
2. **Builder host:** a temporary EC2 in a public subnet, SSH only from the workstation IP, IMDSv2. Its instance profile can only push to the one ECR repository. It's added with `add_host` and driven with `delegate_to`.
3. **Image:** checks out the commit, runs `./gradlew clean build`, builds an image on a Chainguard JRE base with Podman, labels it with the commit and pushes it to ECR as `:<commit>`. A re-run for the same commit skips the build.
4. **Cluster (Terraform via `community.general.terraform`):**
   - EKS with API authentication mode and worker nodes in the private subnets.
   - Add-ons: VPC CNI with prefix delegation, kube-proxy, CoreDNS, the Pod Identity agent and ExternalDNS. Their versions are resolved from `k8s_version` with the `aws_eks_addon_version` data source.
   - A managed node group, and an access entry that makes the caller cluster admin.
   - Pod Identity roles for the VPC CNI, the LBC and ExternalDNS.
   - ExternalDNS runs with `policy: sync` and `txtOwnerId` set to the project name, so it only changes or deletes Route 53 records its own cluster created.
5. **Ingress:**
   - Gateway API CRDs (standard channel v1.7.0, installed only if missing).
   - The AWS Load Balancer Controller via Helm.
   - An internet-facing `LoadBalancerConfiguration`, a `GatewayClass` and one shared `Gateway` with HTTP :80 and HTTPS :443 (`*.<route53_domain>`).
6. **Database:** the Bitnami MariaDB chart. Credentials come from a pre-created Secret via `auth.existingSecret`, so they don't end up in the Helm values. The **chart version and the image digest are pinned**: Bitnami's free images are now only published as a moving `latest` tag, and the digest keeps runs reproducible.
7. **App:** a namespace per commit (`petclinic-commit-<sha>`) with a Secret, a Deployment (image `:<sha>` from ECR, DB password via `secretKeyRef`), a Service, a `TargetGroupConfiguration` (IP targets, `/actuator/health`) and an `HTTPRoute` for `petclinic-<sha>.<route53_domain>`. ExternalDNS creates the Route 53 record from the HTTPRoute.

**One vars file per commit.** `app_version` lives in the vars file, and so does the namespace and hostname derived from it, so `K8s_petclinic_0d064b0_vars.yml` and `K8s_petclinic_500158f_vars.yml` deploy two versions side by side behind the same ALB, each under its own hostname.

## Vars file reference

The vars file is the tool's whole interface. The playbooks contain no environment-specific values. Copy an existing file, change the keys below, and run.

**Both flows**

| Key | Example | Meaning |
|---|---|---|
| `app_repo` | `https://github.com/spring-projects/spring-petclinic.git` | Git repository of the app |
| `app_version` | `"500158f"` | Commit (or branch) to deploy. On EKS it is also the image tag, and part of the namespace and hostname |
| `project_name` | `dev_spring_petclinic` | Prefix for every AWS resource and the `project` tag that inventory groups are built from. On EKS also the cluster name. **Underscores only, no hyphens** |
| `region` | `us-east-1` | AWS region. On EC2 it's also written into both inventory files |
| `vpc_cidr` | `10.0.0.0/16` | CIDR of the project VPC |
| `project_subnets` | `[{name, cidr, is_public, az}, ...]` | Subnets to create. Hosts go into the first public or private one. EKS needs private subnets in at least two AZs |
| `key_pair_name` | `devops-key` | Existing EC2 key pair, attached to every instance |
| `private_key_path` | `~/devops.priv` | Local path to that key pair's private key |

**EC2 flow only.** The same group of keys exists for each of the three hosts, with the prefix `ansible_controller_`, `frontend_` or `db_`:

| Key suffix | Example | Meaning |
|---|---|---|
| `_ami` | `ami-09303e6f355e49ec1` | AMI. Ubuntu and RHEL 10 are both supported |
| `_remote_user` | `ec2-user` / `ubuntu` | SSH user of that AMI |
| `_instance_t` | `t2.micro` | Instance type. The controller's IAM policy only allows launching the `frontend_` and `db_` types |
| `_ports` | `[8080]` | Ports opened to that host's allowed source (controller: workstation IP; frontend: internet; DB: frontend's security group) |
| `_debian_packages` / `_redhat_packages` | `["java-21-openjdk-headless"]` | Packages installed on that OS family (controller and frontend) |

**EKS flow only**

| Key | Example | Meaning |
|---|---|---|
| `ecr_repo` | `petclinic` | ECR repository. The builder's IAM policy can push only here |
| `builder_ami`, `builder_remote_user`, `builder_instance_t` | `ami-0d97d7f07b25dd693`, `ubuntu`, `t2.small` | Temporary build host |
| `builder_debian_packages` / `builder_redhat_packages` | `["unzip", "openjdk-17-jdk-headless", "podman"]` | Build tools on the builder |
| `k8s_version` | `"1.35"` | EKS version. Add-on versions are derived from it |
| `worker_ec2_type` | `t3.medium` | Node group instance type |
| `route53_domain` | `example.com` | Hosted zone for ExternalDNS. Needs a matching ACM certificate for `*.<domain>`. The app is served at `petclinic-<app_version>.<domain>` |
| `app_namespace` | `petclinic` | Namespace prefix: `<app_namespace>-commit-<app_version>` |
| `kube_config_dir` | `~/.kube` | Where the per-project kubeconfig is written (`<kube_config_dir>/<project_name>`) |

**Secrets** come from a separate file (`vault.yml`, see [Secrets](#secrets)), never from the vars file: `vault_db_root_password` and `vault_db_user_password`.

## Getting started

### Prerequisites

- An AWS account and local AWS credentials (environment variables, profile or SSO). They need permission to create VPC, EC2, IAM, ECR and EKS resources.
- An existing EC2 key pair. Set its name in `key_pair_name` and the path to the private key in `private_key_path`.
- For the EKS flow:
  - A public Route 53 hosted zone for `route53_domain`.
  - **Required:** an issued **ACM certificate covering `*.<route53_domain>`** in the same region. The Gateway always has an HTTPS :443 listener, and the LBC finds its certificate in ACM by the listener hostname. Without the certificate the load balancer can't be built as declared, so don't expect HTTP to work as a fallback.
- Local tools: `ansible-core`, Python `boto3`/`botocore` and `kubernetes`, AWS CLI v2. For the EKS flow, also `terraform` and `helm`.
- Local collections: `ansible-galaxy collection install -r collections/requirements.yml`. The minimum versions matter: without them, older collections bundled with a pip or Homebrew `ansible` package would count as installed. The controller installs its own collections from `requirements.yml`.

### Secrets

```bash
cp vault.yml_example vault.yml        # vault.yml is git-ignored
$EDITOR vault.yml                     # set vault_db_root_password / vault_db_user_password
ansible-vault encrypt vault.yml
```

### Run

```bash
# EC2 flow: the vars file is passed by name because it is also copied to the controller
ansible-playbook -i inventories/public_ip_aws_ec2.yml \
  -e ext_vars_file=EC2_dev_petclinic_vars.yml \
  playbooks/deploy_ec2.yml --ask-vault-pass

# EKS flow: one vars file per app commit
ansible-playbook playbooks/deploy_eks.yml \
  -e @K8s_petclinic_0d064b0_vars.yml --ask-vault-pass

# Destroy an EC2 deployment: same vars file, asks you to type the project name
ansible-playbook playbooks/destroy_ec2.yml \
  -e ext_vars_file=EC2_dev_petclinic_vars.yml

# Destroy the EKS platform: any of the project's EKS vars files
ansible-playbook playbooks/destroy_eks.yml \
  -e @K8s_petclinic_0d064b0_vars.yml
```

Both teardowns delete in dependency order and are safe to re-run: a second run finds nothing and skips.

- **EC2:** instances, NAT gateway (and its Elastic IP), internet gateway, controller IAM role, security groups, subnets, route tables, VPC.
- **EKS:**
  1. The app namespace and the Gateway. The Gateway's finalizer holds the delete until the Load Balancer Controller has removed the ALB, its target groups and security groups, which would otherwise block the VPC delete.
  2. `terraform destroy` for the cluster, node group, add-ons and Pod Identity roles.
  3. The ECR repository, the builder EC2, the network, and finally the builder IAM role.

  The Kubernetes steps run only if `aws eks describe-cluster` finds the cluster, so a re-run after a partial failure still cleans up the AWS side.

### What to edit first

- `region` and the subnet AZs in the vars file. A pre-task writes `region` into both inventory files, so changing it shows up as a git diff in `inventories/`.
- `project_name`: use underscores, not hyphens. It becomes part of group names, IAM role names and the EKS cluster name.
- On EC2, the AMIs and remote users switch between Ubuntu and RHEL 10. Both variants are already in the vars file, with one commented out.
- On EKS: `route53_domain`, `k8s_version`, `worker_ec2_type` and `app_version`.

## Security notes

- **No AWS keys leave the workstation.** The controller and the builder authenticate through IAM instance profiles with IMDSv2 required and a hop limit of 1.
- **Least-privilege controller policy.** `ec2:RunInstances` is allowed only for the frontend/DB instance types and only in the project region, and `ec2:CreateTags` only at launch. There's no `iam:PassRole`, so the controller can't launch instances with a stronger role. A dry run confirmed it: `RunInstances` for `c5a.16xlarge` returns `UnauthorizedOperation`, while `t2.micro` returns "Request would have succeeded".
- **Least-privilege builder policy.** `ecr:GetAuthorizationToken` plus push actions on the one repository ARN.
- **Network isolation:**
  - The database is in a private subnet and accepts `3306` only from the frontend's security group.
  - SSH to the DB and frontend is allowed only from the controller's security group.
  - SSH to the controller and builder is allowed only from the workstation's `/32`.
- **Secrets handling:**
  - DB passwords live in Ansible Vault and never appear on a command line or in a systemd unit.
  - On EC2, they sit in `/etc/<project>.env` (`0600`, root), read through `EnvironmentFile=`.
  - On EKS, they're Kubernetes Secrets, referenced by `existingSecret` and `secretKeyRef`.
  - The temporary SSH key and secrets file are deleted from the controller at the end of a run.
- **Reproducible dependencies.** The Helm chart version and the MariaDB image digest are pinned, and add-on versions are derived from the cluster version.

## Known limitations / next steps

- **The EKS teardown can leave Route 53 records behind.** It deletes only the current commit's namespace, and doesn't wait for ExternalDNS to sync before the cluster goes away.
- **The ECR repository name isn't scoped to the project.** Two projects with the same `ecr_repo` share one repository, and destroying either one deletes it.
- **If a run fails midway**, the SSH key and `secrets.yml` stay on the controller (owner-only) until the next successful run.
- **MariaDB on EKS** is a single pod without persistence, so data is lost when the pod restarts. That's fine for a demo, not for production.
- **The builder EC2 is kept after the build.** It keeps running, and costing money, until `destroy_eks.yml` removes it.
- **The Chainguard JRE base image is used as `:latest`.** Pinning it by digest would match the MariaDB approach.

## Credits

- [Spring PetClinic](https://github.com/spring-projects/spring-petclinic): the demo application
- [geerlingguy.mysql](https://github.com/geerlingguy/ansible-role-mysql): MariaDB installation on EC2
- [Bitnami MariaDB Helm chart](https://github.com/bitnami/charts/tree/main/bitnami/mariadb), [AWS Load Balancer Controller](https://github.com/kubernetes-sigs/aws-load-balancer-controller), [Gateway API](https://gateway-api.sigs.k8s.io/), [ExternalDNS](https://github.com/kubernetes-sigs/external-dns), [Chainguard JRE image](https://images.chainguard.dev/directory/image/jre/overview)
- Course: TechWorld with Nana DevOps Bootcamp, chapter 15 (Ansible)

All playbooks, roles, inventories, Terraform and the deployment design in this repo are my own work.
