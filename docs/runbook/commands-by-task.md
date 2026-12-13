# Console commands by task

Every command that moved a task on the
[HistoryCode Streetcode DevSecOps](https://trello.com/b/h3k7BiZk/historycode-streetcode-devsecops)
board, in the order it was run. The list is rebuilt from the shell history and
cleaned up: typos, repeated attempts and dead ends are left out.

Conventions:

- Run commands from the repository root unless the step says `cd`.
- `<instance_id>`, `<account_id>` and `<your_ip>` are placeholders: take the
  values from `terraform output`, `aws sts get-caller-identity` and
  `curl -s https://checkip.amazonaws.com`.
- `/tmp/...` files were one-off helpers (commit messages, PR bodies, small
  scripts). They are not kept; the step says what each one did.
- Push is always done by hand.

## Contents

| Task | Card | Status |
|---|---|---|
| HC-01 Fork server + client, Git Flow, rulesets | [card](https://trello.com/c/nOoYjM2D) | In Progress |
| HC-02 Committed `.env` with `SA_PASSWORD` | [card](https://trello.com/c/wvdWHCVz) | Done |
| HC-05 Security baseline in CI | [card](https://trello.com/c/MUJbtcyO) | In Progress |
| HC-03 Hardened API Dockerfile | [card](https://trello.com/c/gf8bJ5CD) | Done |
| HC-04 Local docker compose | [card](https://trello.com/c/eghVjqND) | In Progress |
| HC-17 Oracle Linux EC2 + Ansible | [card](https://trello.com/c/pCkU90DQ) | Done |
| HC-22 READMEs: Local and Staging | [card](https://trello.com/c/2d5nKTWU) | Done |
| HC-18 Weekly report | [card](https://trello.com/c/tlSp5D9Z) | To Do |
| Daily: start, open and stop staging | — | — |

## HC-01 — Fork server + client, Git Flow, rulesets

| # | Command | What it does |
|---|---|---|
| 1 | `gh repo fork project-studying-dotnet/Streetcode-Client-December2026` | Forks the client repo into `mainocean` |
| 2 | `git -C ~/projects/Streetcode-Client-December2026 remote -v` | Checks that `origin` is the fork and `upstream` is the original |
| 3 | `gh repo set-default mainocean/Streetcode-Server-December2026` | Makes `gh` target the fork, not the upstream repo |
| 4 | `gh repo set-default --view` | Shows which repo `gh` targets now |
| 5 | `gh api repos/mainocean/Streetcode-Server-December2026/branches -q '.[].name'` | Lists branches of the fork on GitHub |
| 6 | `git switch main && git pull` | Updates local `main` |
| 7 | `git switch -c develop` | Creates the Git Flow `develop` branch |
| 8 | `git push -u origin develop` | Publishes `develop` |
| 9 | `cd ~/projects/Streetcode-Client-December2026` | Moves to the client repo |
| 10 | `gh repo set-default mainocean/Streetcode-Client-December2026` | Same `gh` default for the client fork |

## HC-02 — Committed `.env` with `SA_PASSWORD`: remove, scan, rotate

| # | Command | What it does |
|---|---|---|
| 1 | `cd ~/projects/Streetcode-Server-December2026` | Server repo |
| 2 | `git switch -c fix/HC-02-remove-committed-env` | Task branch |
| 3 | `bash /tmp/gc/hc02-scan.sh` | Gitleaks over the full git history |
| 4 | `bash /tmp/gc/hc02-scan-custom.sh` | Gitleaks with a custom rule for `SA_PASSWORD` |
| 5 | `git rm --cached .env` | Stops tracking `.env`, keeps the local file |
| 6 | `printf '\n.env\n' >> .gitignore` | Ignores `.env` from now on |
| 7 | `git check-ignore -v .env` | Confirms which `.gitignore` rule matches |
| 8 | `cp /tmp/gc/.env.example .` | Adds a template without real values |
| 9 | `echo "Sc$(openssl rand -hex 12)!"` | Generates a new SA password that meets MS SQL complexity rules |
| 10 | `nano .env` | Puts the new password into the local `.env` |
| 11 | `git status --short \| grep -v example \| grep '?? .env'` | Must print nothing: `.env` is ignored |
| 12 | `git add .gitignore .env.example` | Stages only the safe files |
| 13 | `git diff --cached -- .gitignore` | Reviews the staged change |
| 14 | `timeout 60 git commit -F /tmp/gc/hc02-commit.txt` | Signed commit, message from a file |
| 15 | `git push -u origin fix/HC-02-remove-committed-env` | Publishes the branch |

## HC-05 — Security baseline: secret scan, workflow lint, pre-commit

| # | Command | What it does |
|---|---|---|
| 1 | `pre-commit install` | Installs the git hook from `.pre-commit-config.yaml` (gitleaks, hadolint, actionlint, zizmor, …) |
| 2 | `git switch main && git pull --ff-only` | Fresh `main` |
| 3 | `git rm .github/workflows/blank.yml .github/workflows/build.yml` | Removes the stale template workflows |
| 4 | `mkdir -p .github/workflows` | Keeps the folder after the removal |
| 5 | `cp /tmp/gc/hc05/secret-scan.yml .github/workflows/` | Adds the gitleaks workflow |
| 6 | `git add -A && pre-commit run` | Stages and runs all hooks on the staged files |
| 7 | `timeout 60 git commit -F /tmp/gc/hc05-commit.txt` | Commit |
| 8 | `git push -u origin ci/HC-05-security-baseline` | Publishes the branch |
| 9 | `bash /tmp/gc/hc05-pr.sh` | `gh pr create` with the prepared body |
| 10 | `gh pr checks 2 -R mainocean/Streetcode-Server-December2026` | Waits for CI on PR #2 |
| 11 | `git push origin --delete ci/HC-05-security-baseline` | Deletes the merged branch |
| 12 | `bash /tmp/gc/hc05-ruleset.sh` | `gh api` call that creates the branch ruleset for `main` |

## HC-03 — Hardened multi-stage Dockerfile for the API

| # | Command | What it does |
|---|---|---|
| 1 | `git switch -c ci/HC-03/harden_api_dockerfile` | Task branch from `develop` |
| 2 | `cp /tmp/sc/Dockerfile .` | New multi-stage Dockerfile |
| 3 | `cp /tmp/sc/.dockerignore .` | Keeps `.env`, `.git`, `bin/`, `obj/` out of the build context |
| 4 | `docker build -t streetcode-api:hc03 .` | Builds the image |
| 5 | `docker run --rm --entrypoint id streetcode-api:hc03` | Must show a non-root UID |
| 6 | `docker run --rm --entrypoint ls streetcode-api:hc03 -ld /app/data/blobs` | The blob folder belongs to the app user |
| 7 | `docker run --rm --entrypoint curl streetcode-api:hc03 --version` | `curl` is present for the healthcheck |
| 8 | `docker run --rm -i hadolint/hadolint < Dockerfile` | Dockerfile lint |
| 9 | `git add Dockerfile .dockerignore` | Stage |
| 10 | `git commit -F /tmp/sc/commit-hc03.txt` | Commit |
| 11 | `git push -u origin ci/HC-03/harden_api_dockerfile` | Publishes the branch |
| 12 | `gh pr create -t "ci/HC-03: harden the API Dockerfile" -F /tmp/sc/pr-hc03.md` | Opens PR #3 |
| 13 | `gh pr checks` | CI status of the PR |
| 14 | `gh pr merge 3 --merge --delete-branch` | Merges and deletes the branch |

## HC-04 — Local docker compose: API + MS SQL + client

| # | Command | What it does |
|---|---|---|
| 1 | `git switch develop && git pull` | Fresh `develop` |
| 2 | `git switch -c chore/HC-04/local_compose_stack` | Task branch |
| 3 | `cp /tmp/sc/docker-compose.yml ./docker-compose.yml` | Compose file: API + MS SQL |
| 4 | `cp .env.example .env` | Local `.env` from the template |
| 5 | `cut -d= -f1 .env` | Shows variable names only, never the values |
| 6 | `grep '^SA_PASSWORD=' .env \| cut -d= -f2- \| tr -d '\n' \| wc -c` | Password length without printing it (MS SQL needs 8+) |
| 7 | `docker compose up -d --build` | Builds and starts the stack |
| 8 | `docker compose ps` | Both containers `Up`, MS SQL `healthy` |
| 9 | `docker compose logs api \| tail -30` | Migrations and startup log |
| 10 | `curl -s -o /dev/null -w '%{http_code}\n' localhost:5000/swagger/index.html` | Must print `200` |
| 11 | `docker compose down -v` | Stops and removes the volumes (clean slate) |
| 12 | `git add docker-compose.yml` | Stage |
| 13 | `git commit -F /tmp/sc/commit-hc04.txt` | Commit |
| 14 | `git push -u origin chore/HC-04/local_compose_stack` | Publishes the branch |

Running the client against a local API:

| # | Command | What it does |
|---|---|---|
| 1 | `docker compose up -d mssql` | Only the database in Docker |
| 2 | `docker compose stop api` | Frees port 5000 if the API container runs |
| 3 | `npm install && npm start` | In `Streetcode-Client-December2026`: installs and starts the client |

## HC-17 — Oracle Linux EC2 + Ansible `provision` role, deploy the API

### Code

| # | Command | What it does |
|---|---|---|
| 1 | `git switch develop && git pull` | Fresh `develop` |
| 2 | `git switch -c ci/HC-17/aws_ec2_ansible_provision` | Task branch |
| 3 | `cp /tmp/sc/deploy/... deploy/...` (one `cp` per file) | Terraform (`versions`, `variables`, `main`, `outputs`, lock file) and Ansible (`site.yml`, `provision` and `deploy` roles) |
| 4 | `find deploy -type f \| wc -l` | File count check |
| 5 | `pipx install --include-deps ansible` | Installs Ansible |
| 6 | `cd deploy/ansible` | |
| 7 | `ansible-playbook -i inventory.ini.example site.yml --syntax-check` | Playbook syntax check |
| 8 | `ssh-keygen -t ed25519 -f ~/.ssh/streetcode_aws -C streetcode-aws` | Admin key pair for the VM |
| 9 | `git add deploy` | Stage |
| 10 | `git diff --cached --name-only \| wc -l` | Number of staged files |
| 11 | `git commit -F /tmp/sc/commit-hc17.txt` | Commit |
| 12 | `git push -u origin ci/HC-17/aws_ec2_ansible_provision` | Publishes the branch |
| 13 | `gh pr create -d -t "ci/HC-17: EC2 + Ansible" -F /tmp/b.md` | Opens draft PR #5 |

### AWS access

| # | Command | What it does |
|---|---|---|
| 1 | `aws --version` | AWS CLI v2 is installed |
| 2 | `aws configure --profile streetcode` | Access key of the IAM user, region `eu-north-1` |
| 3 | `export AWS_PROFILE=streetcode AWS_REGION=eu-north-1` | Profile and region for the shell session |
| 4 | `aws sts get-caller-identity --query Arn --output text` | Shows which IAM user is active |

### Oracle Linux 9 image (imported, no Marketplace AMI on the Free plan)

| # | Command | What it does |
|---|---|---|
| 1 | `bash /tmp/sc/ol9-download.sh` | Downloads the official Oracle Linux 9 VMDK and checks its checksum |
| 2 | `aws s3 mb s3://streetcode-ami-import-<account_id>` | Temporary bucket for the import |
| 3 | `aws s3 cp OL9U8_x86_64-aws-b294.vmdk s3://streetcode-ami-import-<account_id>/` | Uploads the disk |
| 4 | `bash /tmp/sc/vmimport-role.sh` | Creates the `vmimport` IAM role that VM Import needs |
| 5 | `aws ec2 import-image --disk-containers file://containers.json` | Turns the VMDK into an AMI |
| 6 | `bash /tmp/sc/tag-ami.sh` | Names and tags the new AMI |
| 7 | `aws ec2 describe-images --image-ids <ami_id>` | AMI is `available` |
| 8 | `aws s3 rb s3://streetcode-ami-import-<account_id> --force` | Deletes the bucket and the VMDK |
| 9 | `rm ~/ol9/OL9U8_x86_64-aws-b294.vmdk` | Frees local disk |

### Terraform

| # | Command | What it does |
|---|---|---|
| 1 | `cd ~/projects/Streetcode-Server-December2026/deploy/terraform` | |
| 2 | `cp terraform.tfvars.example terraform.tfvars` | Local variables file (git-ignored) |
| 3 | `curl -s https://checkip.amazonaws.com` | Your public IP for `admin_cidr` |
| 4 | `nano terraform.tfvars` | `admin_cidr = "<your_ip>/32"`, profile, key path |
| 5 | `terraform init` | Downloads providers |
| 6 | `terraform plan` | Shows what will be created |
| 7 | `terraform apply` | Creates the key pair, security group, EC2 |
| 8 | `aws ec2 get-console-output --instance-id <instance_id> --latest` | Boot log when the VM does not answer |

### Access through SSM (no inbound SSH)

| # | Command | What it does |
|---|---|---|
| 1 | `bash /tmp/sc/install-ssm-plugin.sh` | Installs the AWS Session Manager plugin |
| 2 | `cat /tmp/sc/ssh-config >> ~/.ssh/config` | Adds the `streetcode-dev` host with the SSM `ProxyCommand` |
| 3 | `ssh streetcode-dev` | Login through SSM |
| 4 | `cp /tmp/sc/ansible/inventory.ini deploy/ansible/` | Inventory pointing at `streetcode-dev` (git-ignored) |

### Ansible

| # | Command | What it does |
|---|---|---|
| 1 | `cd ~/projects/Streetcode-Server-December2026/deploy/ansible` | |
| 2 | `ansible-galaxy collection install -r requirements.yml` | Collections the roles use |
| 3 | `ansible-playbook site.yml` | `provision` + `deploy`; a second run must give `changed=0` |
| 4 | `curl -s -o /dev/null -w '%{http_code}\n' http://<public_ip>/swagger/index.html` | Must print `200` |
| 5 | `gh pr merge 5 -m -d` | Merges PR #5 and deletes the branch |

## HC-22 — Fork READMEs: how to run Local and Staging

Documentation only: the commands it describes are the HC-04 and HC-17 tables
above. The branch flow was the same as in HC-03 (`git switch -c`, commit, push,
`gh pr create`, `gh pr merge`).

## HC-18 — First weekly report

| # | Command | What it does |
|---|---|---|
| 1 | `git push -u upstream docs/HC-18/weekly_report_10_12` | Publishes the report branch to the course repo |

## Daily: start, open and stop staging

Run in one terminal: the variables from step 1–3 are used later.

| # | Command | What it does |
|---|---|---|
| 1 | `export AWS_PROFILE=streetcode AWS_REGION=eu-north-1` | Profile and region |
| 2 | `export AWS_DEFAULT_OUTPUT=text ID=<instance_id>` | Plain-text output and the instance ID |
| 3 | `Q='Reservations[0].Instances[0].PublicIpAddress'` | Query for the public IP |
| 4 | `aws ec2 start-instances --instance-ids $ID` | Starts the VM (Free plan credits are spent from now on) |
| 5 | `aws ec2 wait instance-running --instance-ids $ID` | Waits for `running` |
| 6 | `IP=$(aws ec2 describe-instances --instance-ids $ID --query $Q)` | Public IP: the Elastic IP, the same on every start (HC-23) |
| 7 | `curl -s https://checkip.amazonaws.com` | Your IP; run it on your machine, not on the VM |
| 8 | `grep admin_cidr deploy/terraform/terraform.tfvars` | IP that port 80 is open to |
| 9 | `sed -i 's#<old_ip>#<your_ip>#' terraform.tfvars` | Only if 7 and 8 differ; run in `deploy/terraform` |
| 10 | `terraform plan` | Must be `1 to change`: the security group rule only |
| 11 | `terraform apply` | Applies the new `admin_cidr` |
| 12 | `ssh streetcode-dev 'sudo docker ps'` | API and MS SQL are `Up` (they start on boot) |
| 13 | `curl -sI http://$IP/swagger/index.html \| head -1` | Must be `HTTP/1.1 200 OK` |
| 14 | `aws ec2 stop-instances --instance-ids $ID` | Stops the VM when you are done |

Troubleshooting:

- `curl` prints nothing → your IP is not in `admin_cidr` (steps 7–11).
- `ssh streetcode-dev 'curl -sI http://localhost/swagger/index.html'` gives
  `200` but your machine does not → same cause.
- Use `http://`, not `https://`: there is no TLS on staging yet (HC-23).
- Run `terraform plan` only while the VM is running, or Terraform proposes to
  replace it.
