# Staging on AWS Elastic Beanstalk (HC-35)

Replaces the edge VM (HC-31). One Elastic Beanstalk environment, single
instance, Docker on Amazon Linux 2023:

```
browser ──443──▶ EB instance (t3.small, EB's Elastic IP, <ip>.sslip.io)
                  web          nginx: TLS, React client, HC-25 rewrite
                   ├─▶ oauth2-proxy   GitHub sign-in (#36)
                   └─▶ api            Streetcode API (/api, /swagger only)
                                │ 1433, from the EB security group only
                                ▼
                 streetcode-dev VM: socat proxy → MS SQL 2022 (Docker) + Jenkins
```

| Piece | Where | Why |
|---|---|---|
| Images | ECR `<prefix>-api`, `<prefix>-web` (immutable tags, scan on push) | Jenkins builds, EB pulls |
| Bundles | S3 `<prefix>-eb-versions-<account>` (private, TLS only, 30 days) | one zip per build, pins image tags |
| Uploads, TLS state | EFS One Zone, TLS + IAM mount | survive instance replacement |
| Secrets | SSM Parameter Store `<ssm_prefix>/*` (SecureString) | EB injects them at boot, nothing in git or Terraform state |
| On/off | `eb_running`, or a daily schedule with `eb_schedule_enabled` | see [Switching on and off](#switching-on-and-off) |

`<prefix>` is `name_prefix`, `<ssm_prefix>` is `ssm_prefix`. The defaults
build the **test copy** (`streetcode-test`, `/streetcode-test/staging`)
next to the live staging: its own Terraform state in `deploy/eb/terraform`,
its own resource names, its own SSM path, its own OAuth App. The live stand
(`deploy/terraform`, the edge VM) is only read through data sources; the
one change to it is the 1433 rule below, and only with `live_sql_access`.

No load balancer yet, see [Load balancer and domain](#load-balancer-and-domain).

## Files

- `terraform/`: ECR, S3, EFS, security groups, IAM, the EB app and environment
  (separate root module, local state, `terraform.tfvars.example`)
- `bundle/`: what EB runs: `docker-compose.yml` and platform hooks
  - `prebuild/00_imds.sh` blocks the instance metadata service for containers,
    `01_efs.sh` mounts EFS (remounts if root cannot write),
    `02_ecr_login.sh` logs Docker in to ECR,
    `03_tls.sh` frees port 80 and gets or reuses the Let's Encrypt certificate
  - `predeploy/01_split_env.sh` gives each container only its own variables
- `web/`: nginx + client image (the old edge nginx config, now with TLS)
- `package.sh`: builds the bundle zip with pinned image references
- `jenkins-deploy.sh`: push to ECR, upload the bundle, update the environment
- `ssm-seed.sh`: creates the four SSM parameters
- `../ansible/roles/eb_sql_proxy`: MS SQL on the VM's private address for EB

## First rollout

Run from your machine with the `streetcode` profile (`eu-north-1`; other
regions are blocked by the organisation's SCP). Order matters.

### 1. GitHub OAuth App

One OAuth App per stack: it has a single callback host. Create it under the
organisation owner's account (or your own), callback set in step 5. An org
with OAuth App restrictions must approve it before org/team membership can
be checked; until then `eb_oauth_github_users` lets listed logins in.

### 2. Variables

```bash
cd deploy/eb/terraform
cp terraform.tfvars.example terraform.tfvars   # git-ignored
```

Set `admin_cidr` (your IP, `/32`), `eb_acme_email`, `eb_oauth_client_id`,
`live_sql_access = true`, and for the test copy `eb_schedule_enabled = false`.
Home IPs change: when the site stops loading, compare `admin_cidr` with
`curl -s https://checkip.amazonaws.com` and re-apply.

### 3. Secrets in SSM

EB fails the deployment if a referenced parameter is missing, so create
them first. Keep secrets alphanumeric: EB escapes `$` in the `.env` it writes.

```bash
SSM_PREFIX=/streetcode-test/staging deploy/eb/ssm-seed.sh
```

Optional integrations (Monobank, Instagram, SMTP): create the parameter under
the same prefix, then map it in `terraform.tfvars`, e.g.
`eb_optional_secrets = { STREETCODE_Payment__Token = "monobank_token" }`.

### 4. Terraform

```bash
cd deploy/eb/terraform
export AWS_PROFILE=streetcode
terraform init
terraform plan -out eb.plan   # additions only, plus the 1433 rule on streetcode-app
terraform apply eb.plan
terraform output eb_site_url
```

The environment starts with the EB sample app; the real stack arrives with
the first deploy (step 7).

### 5. Callback URL

In the GitHub OAuth App set the homepage to `<eb_site_url>` and the
callback to `<eb_site_url>/oauth2/callback`.

### 6. MS SQL for EB

MS SQL listens on 127.0.0.1 on the VM. A socat container on the host network
forwards the VM's private address to it, and firewalld lets the VPC in.
Neither touches the running API or MS SQL containers:

```bash
cd deploy/ansible && ansible-playbook site.yml --limit streetcode --tags eb_sql
```

Check from the EB instance (SSM Run Command):
`timeout 3 bash -c '</dev/tcp/<app private ip>/1433' && echo open`.
`No route to host` means firewalld; a timeout means the security group.

### 7. Deploy

Jenkins deploys when `EB_DEPLOY = 'true'` in the `Jenkinsfile` and the
`<prefix>-jenkins` profile is on `streetcode-dev`. Put it there with
`jenkins_on_live_vm = true` in `terraform.tfvars` and `terraform apply`;
`false` and another apply take it off. The profile also carries
`AmazonSSMManagedInstanceCore`: the VM reaches SSM through Default Host
Management, and once it has a profile the agent may switch to it, which
would cut off `ssh streetcode-dev` and the Jenkins tunnel. After the apply:

```bash
ssh streetcode-dev hostname    # SSM still works
```

Without Jenkins (or for the very first rollout) run the same script from a
machine with Docker and the profile:

```bash
docker build --pull -t streetcode-api:local .
docker build --pull --build-arg CLIENT_REF=main -t streetcode-web:local deploy/eb/web
AWS_PROFILE=streetcode deploy/eb/jenkins-deploy.sh streetcode-api:local streetcode-web:local 1-$(git rev-parse --short=7 HEAD)
```

Scan the images first, as Jenkins does:
`trivy image --scanners vuln --severity CRITICAL --ignore-unfixed --exit-code 1 <image>`.

### 8. Check

- `<eb_site_url>`: padlock, GitHub sign-in, then the client
- `<eb_site_url>/swagger/index.html` after sign-in; any GET returns 200
- `<eb_site_url>/dash` never reaches Hangfire (SPA page only)
- API → SQL: the API log shows `Starting Hangfire Server using job storage: 'SQL Server: ...'`
  and no `SqlException`
- Hook and container logs: CloudWatch `/aws/elasticbeanstalk/<prefix>-staging/*` (7 days)

### 9. Retire the edge VM (separate PR, after the team has moved)

Remove `aws_instance.edge`, its security group, `aws_eip.site` (releases
56.228.157.59) and the `edge` / `client` Ansible roles, and drop the port 80
rule on `streetcode-app` (the API VM no longer serves the site). Update
HC-26 so EventBridge stops only `streetcode-dev`.

### Jenkins CD (checked 15.12.2026)

Every green build of `develop` runs: build and test → API and web images →
Trivy (fixable CRITICAL fails the web image, marks the API unstable) → push to
ECR → bundle to S3 → `update-environment` → wait for Green. Build #11 deployed
`11-cefb5e0` this way. The test EB must be on (`eb_running = true`) when a
build runs, or the stage waits for an environment without instances.

## Switching on and off

| Variable | Effect |
|---|---|
| `eb_running = false` | the group goes to 0 instances (EB health turns Grey) |
| `eb_running = true` | one instance; EB Green in about 1.5 minutes |
| `eb_schedule_enabled = true` | 0 instances at `eb_stop_cron_utc`, 1 at `eb_start_cron_utc` (UTC) |

```bash
cd deploy/eb/terraform
AWS_PROFILE=streetcode terraform apply -var eb_running=false
AWS_PROFILE=streetcode terraform apply -var eb_running=true
```

A plain `terraform apply` takes `eb_running` from `terraform.tfvars`.

The schedule is always declared and paused with `Suspend`: the AWS provider
cannot remove named EB settings (`NightStop`, `MorningStart`), it only drops
them from the state while EB keeps running them. Check what EB really has:

```bash
aws elasticbeanstalk describe-configuration-settings --application-name streetcode-test \
  --environment-name streetcode-test-staging \
  --query "ConfigurationSettings[].OptionSettings[?Namespace=='aws:autoscaling:scheduledaction']"
```

Cron is UTC. After 28.03.2027 (summer time) 00:00/07:00 UTC become
03:00/10:00 Kyiv unless the cron variables change.

What survives a stop and start (checked 15.12.2026, 0 → 1 by hand): the
Elastic IP re-attaches to the new instance, the certificate is reused from
EFS (same serial, no new issue), files on EFS keep content and owner 10001,
the API reconnects to MS SQL.

## Operations

- **Rollback:** `aws elasticbeanstalk update-environment --environment-name streetcode-test-staging --version-label <older label>`
  (labels: `aws elasticbeanstalk describe-application-versions --application-name streetcode-test`)
- **Secret change:** rerun `ssm-seed.sh` (or `put-parameter` one value), then
  `update-environment` with the current version label: EB reads secrets only
  when it deploys.
- **Certificate:** renewed on deploy or instance start when fewer than 30
  days remain. If Let's Encrypt fails, the hook serves a 7-day self-signed
  one and says so in the deploy log.

## Troubleshooting (seen on the first rollout)

| Symptom | Cause | Fix (already in the code) |
|---|---|---|
| `apply` fails: invalid security group rule description | EC2 rejects apostrophes | plain ASCII descriptions |
| hook `01_efs.sh`: `cannot change owner /mnt/efs/blobs` | EFS policy without `ClientRootAccess` squashes root | `ClientRootAccess` in the file system policy; the hook remounts if root cannot write |
| self-signed certificate on the first deploy | the EB sample app held port 80 during the ACME challenge | `03_tls.sh` stops whatever publishes port 80 first |
| API: `No route to host` to 1433 | firewalld on `streetcode-dev` | rich rule for the VPC in `eb_sql_proxy` |
| Trivy gate fails on the web image | CVEs in the stable nginx line | nginx mainline + `apk upgrade` |
| site hangs, nothing in nginx logs | your public IP changed | update `admin_cidr`, apply |
| Jenkins: `Skipping file /work/eb-<tag>.zip. File/Directory is not readable` | SELinux enforcing on the Jenkins host (Oracle Linux): `container_t` may not read `user_tmp_t` | `jenkins-deploy.sh` mounts its temp dir with `:z` |
| EB event: `not authorized to perform: s3:GetObjectAcl` / `s3:GetBucketPolicy` / `s3:DeleteObject` | `UpdateEnvironment` works on the bundle and on EB's storage bucket with the caller's rights; an admin profile hides it | the Jenkins role has these actions on the two buckets only; add the next one EB names, not the EB admin policy |
| `apt-get upgrade` in the API image: `404 Not Found` | Debian 11 moved to `archive.debian.org` | the API `Dockerfile` uses the archive over HTTPS |

## Load balancer and domain

The HC-35 card plans an ALB in front of EB. It needs a certificate, and
neither ACM nor Let's Encrypt issues one for `*.elb.amazonaws.com` or
`sslip.io`, so it waits for a domain. The course account cannot buy one
(Route 53 Domains: `Free Tier accounts are not supported`), but hosted zones
and ACM work. Plan once a domain exists:

1. Delegate `staging.<domain>` to a Route 53 hosted zone (4 NS records at the registrar).
2. Terraform: ACM certificate with DNS validation, `EnvironmentType = LoadBalanced`,
   HTTPS listener and 80 → 443 redirect, `admin_cidr` on the ALB security group,
   instances open to the ALB only, a health check path in nginx that skips
   oauth2-proxy (there is none yet: today every path but the sign-in goes
   through it, and the ALB would see a 302).
3. `OAUTH2_PROXY_REDIRECT_URL = https://staging.<domain>/oauth2/callback`;
   nginx passes `X-Forwarded-Proto`. Sessions live in the cookie and every
   instance has the same cookie secret, so no Redis or sticky sessions.
4. Drop certbot (`03_tls.sh`, `letsencrypt` on EFS) and the Elastic IP.
5. Update the OAuth App homepage and callback (same app, same secret).

The ALB costs about $18–20 a month and runs around the clock, even when the
instances are at 0.

## Cost (eu-north-1, approximate)

| Item | Per month |
|---|---|
| t3.small, per hour it runs | ~$0.022 (~$16 around the clock) |
| Elastic IP (also billed while the env is off) | ~$3.6 |
| gp3 20 GB root disk (only while an instance exists) | ~$1.7 |
| EFS One Zone, < 1 GB | < $0.2 |
| ECR (15 images per repo), S3 bundles, CloudWatch logs 7 days | ~$1–2 |

The edge VM (t3.small + 40 GB disk) goes away when the live stand moves, so
staging costs about the same as before or less. EB itself is free.
