# Staging on AWS Elastic Beanstalk (HC-35)

Replaces the edge VM (HC-31). One Elastic Beanstalk environment, single
instance, Docker on Amazon Linux 2023:

```
browser ──443──▶ EB instance (t3.small, EB's Elastic IP, <ip>.sslip.io)
                  web          nginx: TLS, React client, HC-25 rewrite
                   ├─▶ oauth2-proxy   GitHub team sign-in (#36)
                   └─▶ api            Streetcode API (/api, /swagger only)
                                │ 1433, from the EB security group only
                                ▼
                 streetcode-dev VM: MS SQL 2022 (Docker) + Jenkins
```

| Piece | Where | Why |
|---|---|---|
| Images | ECR `streetcode-api`, `streetcode-web` (immutable tags, scan on push) | Jenkins builds, EB pulls |
| Bundles | S3 `streetcode-eb-versions-<account>` (private, TLS only, 30 days) | one zip per build, pins image tags |
| Uploads, TLS state | EFS One Zone, TLS + IAM mount | EB replaces the instance every morning |
| Secrets | SSM Parameter Store `/streetcode/staging/*` (SecureString) | EB injects them at boot, nothing in git or Terraform state |
| Schedule | EB scheduled actions: 0 instances 00:00 UTC, 1 at 07:00 UTC | 02:00 / 09:00 Kyiv (winter time) |

No load balancer: an ALB costs about $18–20 a month around the clock and
ACM needs a domain we control. Moving to `LoadBalanced` later is one EB
setting plus an ACM certificate.

## Files

- `../terraform/eb.tf`: ECR, S3, EFS, security groups, IAM, the EB app and environment
- `bundle/`: what EB runs: `docker-compose.yml` and platform hooks
  - `prebuild/01_efs.sh` mounts EFS, `02_ecr_login.sh` logs Docker in to ECR,
    `03_tls.sh` gets or reuses the Let's Encrypt certificate
  - `predeploy/01_split_env.sh` gives each container only its own variables
- `web/`: nginx + client image (the old edge nginx config, now with TLS)
- `package.sh`: builds the bundle zip with pinned image references
- `jenkins-deploy.sh`: push to ECR, upload the bundle, update the environment

## First rollout

Run from your machine with the `streetcode` profile. Order matters.

### 1. GitHub OAuth App

The site address changes (EB gets its own Elastic IP). Use the existing
OAuth App or a new one; the callback URL is set in step 4, once the address
is known. Put the client ID into `deploy/terraform/terraform.tfvars`:

```hcl
eb_acme_email      = "you@example.com"
eb_oauth_client_id = "<client id>"
http_cidr          = "0.0.0.0/0"   # the team signs in from anywhere
```

### 2. Secrets in SSM

EB fails the deployment if a referenced parameter is missing, so create
them first. Values go through files, never the command line or shell
history. Keep secrets alphanumeric: EB escapes `$` in the `.env` it writes.

```bash
export AWS_PROFILE=streetcode AWS_REGION=eu-north-1
cd deploy/terraform && APP_IP=$(terraform output -raw app_private_ip 2>/dev/null) && cd -
# before the first apply the output does not exist yet:
#   aws ec2 describe-instances --filters Name=tag:Name,Values=streetcode-dev \
#     --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text
S=deploy/ansible/.secrets
umask 077; tmp=$(mktemp -d)

# the deploy role prefixes the generated SA password with "Sc1-"
fmt='Server=%s,1433;Database=StreetcodeDb;User Id=sa;Password=Sc1-%s;TrustServerCertificate=True;MultipleActiveResultSets=true'  # gitleaks:allow (format string)
printf "$fmt" "$APP_IP" "$(cat $S/sa_password)" > "$tmp/db"
tr -d '\n' < $S/blob_store_key      > "$tmp/blob"
tr -d '\n' < $S/gh_oauth_secret     > "$tmp/oauth"
tr -d '\n' < $S/oauth_cookie_secret > "$tmp/cookie"

put() { aws ssm put-parameter --type SecureString --overwrite \
          --name "/streetcode/staging/$1" --value "file://$2" >/dev/null; }
put db_connection_string       "$tmp/db"
put blob_store_key             "$tmp/blob"
put oauth2_proxy_client_secret "$tmp/oauth"
put oauth2_proxy_cookie_secret "$tmp/cookie"
rm -rf "$tmp"
```

Optional integrations (Monobank, Instagram, SMTP): create the parameter, then
map it in `terraform.tfvars`, e.g.
`eb_optional_secrets = { STREETCODE_Payment__Token = "monobank_token" }`.

### 3. Terraform

```bash
cd deploy/terraform
terraform plan -out eb.plan    # expect only additions + an in-place change
terraform apply eb.plan        #   on streetcode-dev (instance profile)
terraform output eb_site_url
```

The environment starts with the EB sample app; the real stack arrives with
the first Jenkins build (step 6).

### 4. Callback URL

In the GitHub OAuth App set the callback to
`<eb_site_url>/oauth2/callback`.

### 5. MS SQL on the private address

```bash
cd deploy/ansible && ansible-playbook site.yml --limit streetcode
```

The deploy role now also publishes MS SQL on the VM's private address
(`deploy_mssql_bind_address`). Check from the EB instance (SSM session):
`timeout 3 bash -c '</dev/tcp/<app ip>/1433' && echo open`.

### 6. Deploy

Trigger the Jenkins job (or push to `develop`). The last stage pushes both
images, uploads the bundle and waits for EB. Manual fallback from a machine
with Docker and AWS access: `deploy/eb/jenkins-deploy.sh <api img> <web img> <tag>`.

### 7. Check

- `<eb_site_url>` → GitHub sign-in → the client
- `<eb_site_url>/swagger/index.html` after sign-in
- `<eb_site_url>/dash` never reaches Hangfire (SPA page only)
- `eb-engine.log` / hook output: EB console → Logs → Request logs

### 8. Retire the edge VM (separate PR, after the team has moved)

Remove `aws_instance.edge`, its security group, `aws_eip.site` (releases
56.228.157.59) and the `edge` / `client` Ansible roles, and drop the port 80
rule on `streetcode-app` (the API VM no longer serves the site). Update
HC-26 so EventBridge stops only `streetcode-dev`.

## Operations

- **Rollback:** `aws elasticbeanstalk update-environment --environment-name streetcode-staging --version-label <older tag>`
  (labels: `aws elasticbeanstalk describe-application-versions --application-name streetcode`)
- **Secret change:** `put` the new value, then run `update-environment` with the
  current version label: EB reads secrets only when it deploys.
- **Schedule:** cron is UTC. After 28.03.2027 (summer time) the stack sleeps
  03:00–10:00 Kyiv unless `eb_stop_cron_utc` / `eb_start_cron_utc` change.
- **Certificate:** renewed by the morning instance when fewer than 30 days
  remain. If Let's Encrypt fails, the hook serves a 7-day self-signed one and
  says so in the deploy log.

## Cost (eu-north-1, approximate)

| Item | Per month |
|---|---|
| t3.small, ~17 h a day | ~$11 |
| Elastic IP (also billed while the env sleeps) | ~$3.6 |
| gp3 20 GB root disk | ~$1.7 |
| EFS One Zone, < 1 GB | < $0.2 |
| ECR (15 images per repo), S3 bundles, CloudWatch logs 7 days | ~$1–2 |

The edge VM (t3.small + 40 GB disk) goes away, so staging costs about the
same as before or less. EB itself is free.
