# Streetcode Server — DevOps fork

This fork of
[project-studying-dotnet/Streetcode-Server-December2026](https://github.com/project-studying-dotnet/Streetcode-Server-December2026)
is where the DevOps work for the SoftServe course *DevOps and CyberSecurity*
happens before it goes to the course repository as pull requests.

[![secret-scan](https://github.com/mainocean/Streetcode-Server-December2026/actions/workflows/secret-scan.yml/badge.svg?event=pull_request)](https://github.com/mainocean/Streetcode-Server-December2026/actions/workflows/secret-scan.yml)
[![.NET 6 (EOL)](https://img.shields.io/badge/.NET-6.0%20%28EOL%29-red?logo=dotnet)](https://dotnet.microsoft.com/en-us/platform/support/policy/dotnet-core)
[![License: MIT](https://img.shields.io/github/license/mainocean/Streetcode-Server-December2026)](LICENSE.md)

| What | Where |
|---|---|
| Course server repo (upstream) | https://github.com/project-studying-dotnet/Streetcode-Server-December2026 |
| Course client repo | https://github.com/project-studying-dotnet/Streetcode-Client-December2026 |
| Client fork | https://github.com/mainocean/Streetcode-Client-December2026 |
| Team board (UA-4843 .Net Project-Based Learning) | https://github.com/orgs/project-studying-dotnet/projects/31/views/1 |
| DevOps task board (HC-NN cards) | https://trello.com/b/h3k7BiZk/historycode-streetcode-devsecops |

**Branches.** `develop` is the default branch of this fork. Work goes into
`<type>/HC-NN/<short_name>` branches and reaches `develop` only through a pull
request. `main` mirrors the course repository.

## Architecture

![Infrastructure](docs/architecture/infrastructure.png)

How code reaches staging:

![Delivery flow](docs/architecture/delivery-flow.png)

## Environments

| | Local | Staging today | Staging planned |
|---|---|---|---|
| Where | your machine | AWS EC2 ×2, Oracle Linux 9, `eu-north-1`: edge + API | the same EC2 |
| Runtime | Docker Compose | Docker Compose | K3s |
| Provisioning | — | Terraform + Ansible (`deploy/`) | Terraform + Ansible + Helm |
| Address | `http://localhost:5000` | `http://<elastic_ip>` (client, `/api`, `/swagger`), admin IP only | `https://<elastic_ip>.sslip.io` |
| Access | local only | security group: port 80 from one IP | GitHub login (oauth2-proxy) |
| Card | HC-04 | HC-17, HC-23, HC-31 | HC-23 |

---

## Local environment

One command starts MS SQL 2022 and the API with Swagger. No Visual Studio or
SQL Server Management Studio is needed.

### Requirements

- Docker Engine 24+ with the Compose plugin (`docker compose version`).
- 4 GB of free RAM: MS SQL alone needs 2 GB.
- An x86_64 machine. The MS SQL image has no ARM build; on Apple Silicon it
  runs only under emulation (Rosetta in Docker Desktop).

### Start

```bash
cp .env.example .env
```

Set `SA_PASSWORD` in `.env`. MS SQL refuses to start unless the password has
8+ characters with upper case, lower case and a digit or a symbol. For example:

```bash
openssl rand -base64 18
```

Set `BLOB_STORE_KEY` in `.env` too: the AES key for stored files, exactly
32 characters. `appsettings.json` no longer ships one. For example:

```bash
openssl rand -hex 16
```

Optional integrations stay off while their variables are empty:
`MONOBANK_TOKEN` (donations), `INSTAGRAM_TOKEN` (Instagram feed) and
`SMTP_PASSWORD` (feedback emails). On staging, put a value into
`deploy/ansible/.secrets/<name>` (`monobank_token`, `instagram_token`,
`smtp_password`) before running the playbook.

Then build and start the stack:

```bash
docker compose up -d --build
```

The first start takes a few minutes: the API image is built and EF Core
migrations run when the API starts.

### Check

```bash
docker compose ps
```

`mssql` must be `healthy` and `api` must be `running`. Then open
http://localhost:5000/swagger.

### What the stack does

- `mssql`: MS SQL 2022 Developer with the data in the `mssql-data` volume.
  The port is bound to `127.0.0.1` only, so the database is never reachable
  from the network.
- `api`: built from the hardened `Dockerfile` (Release build, non-root user,
  read-only root filesystem, all capabilities dropped). It starts only after
  the database is healthy.
- `ASPNETCORE_ENVIRONMENT=Local`: Swagger is on, and the Hangfire jobs that
  download `houses.zip` from ukrposhta.ua are not scheduled.
- The connection string comes from `STREETCODE_ConnectionStrings__DefaultConnection`,
  so the password committed in `appsettings*.json` is never used.

### Stop and reset

```bash
docker compose down
```

Remove the database and uploaded files as well:

```bash
docker compose down -v
```

### Running the client against a local API

The client calls `https://localhost:5001/api` in development
(`src/app/api/agent.api.ts` in the client repo), while the compose API listens
on `http://localhost:5000`. Until the client reads its API address from
configuration (HC-25), run only the database in Docker and the API from the
SDK:

```bash
docker compose up -d mssql
```

```bash
export STREETCODE_ConnectionStrings__DefaultConnection="Server=127.0.0.1,1433;Database=StreetcodeDb;User Id=sa;Password=<SA_PASSWORD from .env>;TrustServerCertificate=True;MultipleActiveResultSets=true"
```

```bash
export STREETCODE_Blob__BlobStoreKey="<BLOB_STORE_KEY from .env>"
```

```bash
dotnet run --project Streetcode/Streetcode.WebApi --launch-profile Streetcode_Local
```

This needs the .NET 6 SDK and a trusted development certificate
(`dotnet dev-certs https --trust`). The `Local` profile allows CORS from
`http://localhost:3000`, where the client dev server runs.

---

## Staging environment

### Today: EC2 + Docker Compose

An Oracle Linux 9 VM on AWS, created by Terraform and configured by Ansible.
The code lives in `deploy/` (PR #5).

- **Terraform** (`deploy/terraform`): two VMs in the same subnet, both with
  an encrypted 40 GB `gp3` disk and IMDSv2 required. There is no inbound SSH:
  admin access goes through AWS SSM Session Manager.
  - **edge** (`t3.small`, HC-31): the only public entry point. Holds the
    Elastic IP (HC-23); port 80 is open to the admin IP only.
  - **API** (`m7i-flex.large`, 8 GB): the API, MS SQL and Jenkins. Port 80
    accepts the edge VM's security group only, not addresses.

  ```text
  browser ──:80──> edge: nginx ── /          client (static files)
                               ├─ /api/      ──:80──> API VM ──> MS SQL
                               └─ /swagger/  ──:80──> API VM
  ```
- **Ansible `provision`**: package updates, Docker CE + Compose, hardened
  `daemon.json`, SELinux enforcing, firewalld with only `ssh` and `http`,
  fail2ban, SSH without root or passwords, a `deploy` user.
- **Ansible `deploy`**: checks out `develop` into `/opt/streetcode`, writes
  `.env` with a generated SA password and file encryption key, publishes the API on port 80 and waits
  for Swagger to answer 200.
- **Ansible `jenkins`** (HC-15): Jenkins controller in Docker on `127.0.0.1:8081`,
  configured by JCasC, and a build agent on the host (`jenkins-agent` user,
  Trivy). See [5. Jenkins](#5-jenkins).
- **Ansible `client`** (HC-31): builds the React client from
  `Streetcode-Client-December2026` on the API VM in `node:20-alpine` (the edge
  VM has 2 GB and no Docker) and brings `dist/` to the control machine.
- **Ansible `edge`** (HC-31): host nginx on the edge VM, no Docker. Serves the
  client, proxies `/api/` and `/swagger/` to the API VM. `/dash` (Hangfire,
  HC-24) is not proxied. SELinux allows nginx to relay to HTTP ports only
  (`httpd_can_network_relay`).
- **Workaround for HC-25**: the client hard-codes the old team's Azure API in
  `src/app/api/agent.api.ts`. Until the developers make it configurable, nginx
  rewrites that address to `/api` in the JS it serves (`sub_filter`), so the
  client talks to our API.

#### Requirements

- AWS CLI v2 with the
  [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
  and a profile named `streetcode`.
- Terraform 1.6+.
- Ansible core 2.15+.
- An SSH key pair at `~/.ssh/streetcode_aws` (`ssh-keygen -t ed25519 -f ~/.ssh/streetcode_aws`).

#### 1. Create the VM

```bash
cd deploy/terraform
```

```bash
cp terraform.tfvars.example terraform.tfvars
```

Put your public IP into `admin_cidr` (`curl -s https://checkip.amazonaws.com`, then add `/32`).

```bash
terraform init
```

```bash
terraform apply
```

Note the outputs: `instance_id`, `edge_instance_id` and `public_ip`.

#### 2. Reach the VM through SSM

Add this entry to `~/.ssh/config`, with `HostName` set to the `instance_id` output:

```text
Host streetcode-dev
  HostName i-0123456789abcdef0
  User opc
  IdentityFile ~/.ssh/streetcode_aws
  IdentitiesOnly yes
  ProxyCommand aws ssm start-session --target %h --document-name AWS-StartSSHSession --parameters portNumber=%p --profile streetcode --region eu-north-1
```

Add a second entry, `Host streetcode-edge`, the same but with `HostName` set
to `edge_instance_id`.

Connect once by hand to each VM to accept its host key (`host_key_checking` is on):

```bash
ssh streetcode-dev
```

```bash
ssh streetcode-edge
```

#### 3. Provision and deploy

```bash
cd ../ansible
```

```bash
cp inventory.ini.example inventory.ini
```

```bash
ansible-galaxy collection install -r requirements.yml
```

```bash
ansible-playbook site.yml
```

Run the playbook a second time. It must finish with `changed=0`: the roles are
idempotent, so a repeated run only confirms the state.

#### 4. Check

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://<public_ip>/swagger/index.html
```

The answer must be `200`. The client opens at `http://<public_ip>/`. On the VM the stack lives in `/opt/streetcode` and
belongs to the `deploy` user, not to `opc`:

```bash
ssh streetcode-dev 'sudo docker ps'
```

#### 5. Jenkins

Jenkins is required by the course mentors and runs alongside the GitHub Actions
workflows, not instead of them. `ansible-playbook site.yml` installs it; to
apply only the Jenkins role:

```bash
ansible-playbook site.yml --tags jenkins
```

- **Controller**: `/opt/jenkins` on the VM, Docker Compose project `jenkins`,
  configured entirely by JCasC (`deploy/ansible/roles/jenkins/templates/casc.yaml.j2`):
  changes made in the UI are overwritten on the next restart. It runs no builds.
- **Agent**: the host itself, user `jenkins-agent` (in the `docker` group),
  reached from the controller over SSH with a generated key restricted to the
  Docker networks and a pinned host key. Only the host can use the instance
  role, which the ECR push will need.
- **Job** `streetcode-server`: polls `develop` every 5 minutes and runs the
  [`Jenkinsfile`](Jenkinsfile): build and test in the .NET 6 SDK container,
  `docker build`, Trivy report (fixable CRITICAL findings mark the build
  unstable).
- **No inbound port**: the UI listens on `127.0.0.1:8081` only. Open it through
  the SSM tunnel and go to <http://localhost:8081>:

```bash
ssh -N -L 8081:127.0.0.1:8081 streetcode-dev
```

- **Login**: `admin`; the password is generated once into
  `deploy/ansible/.secrets/jenkins_admin_password` on the control machine.

#### Day-to-day notes

- **Stop the VM when it is not needed** — the account runs on the AWS Free
  plan credits:
  `aws ec2 stop-instances --instance-ids <instance_id>`.
- **The public IP stays the same across stop/start**: it is an Elastic IP
  (HC-23), `terraform output public_ip`. It is billed while the VM is stopped
  too, about $3.65 a month.
- **Run `terraform plan` only while the VM is running.** A stopped instance
  reports no public IP, and Terraform then proposes to replace the VM.
- **Redeploy** the latest `develop` by running `ansible-playbook site.yml` again.
- **Every command by task**, including starting staging and updating
  `admin_cidr` when your IP changes:
  [docs/runbook/commands-by-task.md](docs/runbook/commands-by-task.md).
- **Secrets**: the SA password is generated once into
  `deploy/ansible/.secrets/` on the control machine. Terraform state,
  `terraform.tfvars`, `inventory.ini` and `.secrets/` are git-ignored.

### Planned: K3s staging (HC-23)

Agreed direction for a staging that developers can use every day, within the
AWS Free plan ($200 of credits, about $126 for two months):

- **Elastic IP** (done) + `https://<ip>.sslip.io`: a stable address without buying a domain.
- **K3s** on the same EC2, installed by an Ansible `k3s` role; Traefik ingress
  with **Let's Encrypt** certificates.
- **oauth2-proxy** in front of the app: only members of the
  `project-studying-dotnet` GitHub organisation get in.
- MS SQL as a StatefulSet, the API and the client as Deployments, **Redis** for
  sessions (HC-19).
- Images built by GitHub Actions and pushed to **GHCR**.
- **EventBridge Scheduler** stops the VM 02:00–08:00 Europe/Kyiv; **AWS
  Budgets** alerts on credit use.
- Security group opens 80/443 to the internet; fail2ban and the GitHub login
  protect the host and the app.

---

## Security notes

- Never commit `.env`. The SA password that used to be in the repository is
  public and must be treated as compromised.
- `appsettings*.json` carry no secrets (HC-11): connection strings, keys and
  tokens come from `STREETCODE_…` environment variables, set from `.env`.
- Jenkins (HC-15): the `jenkins-agent` user is in the `docker` group, which is
  equivalent to root on the VM. Acceptable for a single-purpose staging VM;
  do not reuse this setup on a shared host. The UI is never published: it
  listens on loopback and is reached through SSM only.
- The Hangfire dashboard at `/dash` has no authentication (`Program.cs`).
  Do not expose the API to the internet before it is closed (HC-24).

---

# Upstream README

The original README of the project follows.

<a href="https://softserve.academy/">
  <div align="center">
    <img src="StreetCodeLogo.jpg"
        title="Streetcode, a SoftServe IT Academy project"
        alt="Streetcode logo">
  </div>
</a>

# Streetcode
This is a Back-end part of our Streetcode project.
Front-end part: https://github.com/project-studying-dotnet/Streetcode-Client-December2026
>### **Vision**
>The largest platform about the history of Ukraine, built in the space of cities.

>### **Mission**
>To fill the gaps in the historical memory of Ukrainians.

[![Course issues](https://img.shields.io/github/issues/project-studying-dotnet/Streetcode-Server-December2026)](https://github.com/project-studying-dotnet/Streetcode-Server-December2026/issues)
[![Course pull requests](https://img.shields.io/github/issues-pr/project-studying-dotnet/Streetcode-Server-December2026)](https://github.com/project-studying-dotnet/Streetcode-Server-December2026/pulls)

---

## Table of Contents

- [Streetcode](#streetcode)
  - [Table of Contents](#table-of-contents)
  - [Installation](#installation)
    - [Required to install](#required-to-install)
    - [Environment](#environment)
    - [Clone](#clone)
    - [Setup](#setup)
    - [How to run local](#how-to-run-local)
    - [How to run Docker](#how-to-run-docker)
  - [Usage](#usage)
    - [How to work with swagger UI](#how-to-work-with-swagger-ui)
    - [How to run tests](#how-to-run-tests)
    - [How to Checkstyle](#how-to-checkstyle)
  - [Documentation](#documentation)
  - [Contributing](#contributing)
    - [Git flow](#github-flow)
    - [Issue flow](#issue-flow)
  - [Team](#team)
  - [FAQ](#faq)
  - [Support](#support)
  - [License](#license)

---

## Installation

### Required to install
* <a href="https://dotnet.microsoft.com/en-us/download/dotnet/6.0" target="_blank">ASP.NET Core Runtime 6.0.12</a>
* <a href="https://www.microsoft.com/en-us/sql-server/sql-server-downloads" target="_blank"> Microsoft SQL Server 2017</a>+
* <a href="https://nuke.build/" target="_blank"> Nuke Build 6.2.1+</a> ```dotnet tool install Nuke.GlobalTool --global --version <VERSION_NUMBER>```

### Environment
environmental variables
```properties
spring.datasource.url=${DATASOURCE_URL}
spring.datasource.username=${DATASOURCE_USER}
spring.datasource.password=${DATASOURCE_PASSWORD}
spring.mail.username=${EMAIL_ADDRESS}
spring.mail.password=${EMAIL_PASSWORD}
cloud.name=${CLOUD_NAME}
api.key=${API_KEY}
api.secret=${API_SECRET}
```

### Clone
  Clone this repo to your local machine using:
  ```
https://github.com/ita-social-projects/StreetCode
  ```
  Or if your have an associated SSH key:
  ```
git@github.com:ita-social-projects/StreetCode.git
  ```

### Setup
  1. Change connection string  
   (Go to **appsettings.json** and write your local database connection string)
  2. Create local database  
   (Run project and make sure that database was created filled with data)


### How to run local
 Run the Streetcode project than open your browser and enter https://localhost:5001/swagger/index.html url. If you had this page already opened, just reload it.

### How to connect to db locally
1. launch SQL Server management Studio
2. In the pop-up window:
    - enter **"localhost"** as the server name;
    - select **"windows authentication"** as authentication mechanism;
3. After the connection has been established, right-click on the server (the first line with the icon), on the left-hand side of the UI
4. In the the appeared window find and click on **"properties"**
5. In the properties section, select **"security"** page
6. Make sure that **"Server authentication"** radio-button is set to **"SQL Server and Windows Authentication mode"**
7. Click "Ok"
8. Then again, on the left-hand side of the UI find folder entitled **"Security"**, and expand it
9. In unrolled list of options find folder "Logins", and expand it
10. At this point, you should have **"sa"** as the last option.
    If for some reason you do not see it, please refer to https://stackoverflow.com/questions/35753254/why-login-without-rights-can-see-sa-login
11. Right-click on the "sa" item, select "properties"
12. Change password to the default system one - **"Admin@1234"**. Don't forget to confirm it afterwards
13. On the left-hand side select **"Status"** page, and set **"Login"** radio-button to **"Enabled"**
14. Click "Ok"

Now you can connect to your localhost instance with login (sa) and password (Admin@1234)!

**_NOTE:_** Here's the full walkthrough: https://www.youtube.com/watch?v=ANFnDqe4JBk&t=211s.


### How to run Docker

1. In the **"build"** project, find the **"Targets"** folder
2. In the appeared list of classes, find and click on **"SetupPublicBuild.cs"**
3. Open the command prompt/PowerShell/linux terminal, go inside of **"/Streetcode"** directory, and start the **"SetupDocker"** Target.
```
cd ./Streetcode
nuke SetupDocker
```
After waiting for target completion, you should find that the image and running containers for back-end, front-end, db and redis have been successfully created.

**_NOTE:_**  If order to delete newly created images/containers/volumes, you can utilize the **"CleanDocker"** Target.
```
cd ./Streetcode
nuke CleanDocker
```
That will delete all unnecessary docker-atoms for you.

---

## Usage
### How to work with swagger UI
Run the Streetcode project than open your browser and enter https://localhost:5001/swagger/index.html url. If you had this page already opened, just reload it.

### How to run API without swagger UI
Run the Streetcode project in any other profile but "Local" and enter http://localhost:5000. Now, you are free to test API-endpoints with <a href="https://www.postman.com/" target="_blank">Postman</a> or any other tool.

### How to run tests
### How to Checkstyle

---

## Contributing

### Gitflow

Gitflow is a lightweight, branch-based workflow.

Gitflow is an alternative Git branching model that involves the use of feature branches and multiple primary branches.

#### Step 1

- First step is checkout to `developer` branch and pull the recent changes.

#### Step 2

- 🍴 Fork this repo from `developer` branch and name it! A short, descriptive branch name enables your collaborators to see ongoing work at a glance. For example, `increase-test-timeout` or `add-code-of-conduct`.

#### Step 3

- 🔨 On your branch, make ANY reasonable & desired changes to the repository.

#### Step 4

- :chart_with_upwards_trend: Commit and push your changes to your branch.
Give each commit a descriptive message to help you and future contributors understand what changes the commit contains.
For example, `fix typo` or `increase rate limit`. Note: you don't need to commit every line of your code in separate commits.

#### Step 5

- Before creating pull request you need to check the `developer` branch state! To avoid conflicts, you should merge `developer` branch to your local branch! And resolve your local conflicts. Mini manual: checkout to your local branch and write in console `git merge developer`.

#### Step 6

- 🔃 Create a new pull request using <a href="https://github.com/ita-social-projects/Streetcode_Client-Admin.git" target="_blank">*this link*</a>.

#### Step 7

- :raising_hand: Assign reviewers! Reviewers should leave questions, comments, and suggestions. After receiving comments, improve the code. Get Approved status on the request and be satisfied with it!

#### Step 8

- :tada: After 3 approved reviews, merge your pull request with `developer` branch! Also, it is important to wait for your scrum master to approve your changes. If there are some conflicts, resolve them, again.

#### Step 9

- :scissors: Delete redundant branch. Done!

### Hotfixes

Oops, some fixed needs to be done immediately? Use this guide for Hotfixes!

Some fixes will be needed due to the nature of Gitflow. You would have to do a 'hotfix' or something outside of the normal process, but it's simply part of our normal process.

#### Step 1

- :fire: To implement an urgent change, a Hotfix branch is created off the `developer` branch to test and implement the fix.

#### Step 2

- :dancer: Once it’s complete, the Hotfix is merged with the `developer` branch.

### Issue flow

---

## Team

<div align="center">

***Project manager***

[![@IrynaZavushchak](https://avatars.githubusercontent.com/u/45690640?s=100&v=4)](https://github.com/IrynaZavushchak)

***Tech expert***

[![@LanchevychMaxym](https://avatars.githubusercontent.com/u/47561209?s=100&v=4)](https://github.com/LanchevychMaxym)

***Business analyst***

[![@vladnvp](https://avatars.githubusercontent.com/u/112704799?s=100&v=4)](https://github.com/vladnvp)

***Dev team***

[![@Kotusyk](https://avatars.githubusercontent.com/u/72945528?s=100&v=4)](https://github.com/Kotusyk)
[![@Kasterov](https://avatars.githubusercontent.com/u/96317477?s=100&v=4)](https://github.com/Kasterov)
[![@Katerix](https://avatars.githubusercontent.com/u/92515141?s=100&v=4)](https://github.com/Katerix)
[![@Tysyatsky](https://avatars.githubusercontent.com/u/77460353?s=100&v=4)](https://github.com/Tysyatsky)
[![@MementoMorj](https://avatars.githubusercontent.com/u/98163405?s=100&v=4)](https://github.com/MementoMorj)
[![@Chynchenko](https://i.ibb.co/LP9n7w3/Svetlana.jpg)](https://github.com/Chynchenko)
[![@NadiaKishchuk](https://i.ibb.co/s3kgMSM/Nadia.jpg)](https://github.com/NadiaKishchuk)

[![@Dobriyr](https://avatars.githubusercontent.com/u/67451349?s=100&v=4)](https://github.com/Dobriyr)
[![@DanyilTerentiev](https://avatars.githubusercontent.com/u/96494594?s=100&v=4)](https://github.com/DanyilTerentiev)
[![@ValDekh](https://avatars.githubusercontent.com/u/61435019?s=100&v=4)](https://github.com/ValDekh)
[![@ormykhalyshyn](https://avatars.githubusercontent.com/u/92263517?s=100&v=4)](https://github.com/ormykhalyshyn)
[![@MaksBrat](https://avatars.githubusercontent.com/u/113379463?s=100&v=4)](https://github.com/MaksBrat)
[![@Lolimkeri](https://avatars.githubusercontent.com/u/57957843?s=100&v=4)](https://github.com/Lolimkeri)

</div>

---

## FAQ

- **Сan't  install .NET Core 6.0.0+ in Visual Studio?**
    - Try to install <a href="https://visualstudio.microsoft.com/ru/free-developer-offers/" target="_blank">Visual Studio 2022</a>

---

## Support

Reach out to us at one of the following places!

- Telegram at <a href="https://t.me/ira_zavushchak" target="_blank">`Iryna Zavushchak`</a>

---

## License
- **[MIT license](http://opensource.org/licenses/mit-license.php)**
- Copyright 2022 © <a href="https://softserve.academy/" target="_blank"> SoftServe IT Academy</a>.
