# Day-02 – GitHub Actions OIDC + Terraform + SSH/SSM Deploy

Deploys a Flask app to a **private EC2 instance** on AWS using GitHub Actions with **OIDC** (no stored AWS keys). Two deploy paths are provided:

- **02A – Bastion SSH:** GitHub runner → public EC2 (bastion) → private EC2
- **02B – SSM Run Command:** GitHub runner → AWS SSM → private EC2 (no SSH needed)

```
GitHub Actions --OIDC--> AWS
  Public subnet : public-ec2 (nginx, bastion)  + NAT Gateway
  Private subnet: private-ec2 (Flask :5000, systemd python-app.service)
```

## Repo layout

| Path | Purpose |
|---|---|
| `main.tf`, `variables.tf`, `output.tf`, `backend.tf` | VPC, subnets, NAT, SGs, IAM (SSM), 2 EC2s, S3 remote state |
| `python-app/` | Flask app + `requirements.txt` |
| `.github/workflows/test.yml` | Verify OIDC works |
| `.github/workflows/ssh-keygen.yml` | Create key pair, store private key in SSM Parameter Store |
| `.github/workflows/infra.yml` | Terraform init/plan/apply |
| `.github/workflows/bastionhost-ssh.yml` | Deploy via bastion SSH (02A) |
| `.github/workflows/oidc-ssm.yml` | Deploy via SSM (02B) |
| `.github/workflows/destroy.yml` | Tear everything down (type `destroy` to confirm) |
| `scripts/bootstrap.sh` | One-time: S3 state bucket + OIDC provider + `OIDC-role` |
| `terraform.tfvars.example` | Optional variable overrides |
| `.gitignore` | Ignores state, plans, venvs |

## What was fixed

- Added missing `python-app/requirements.txt` (deploys were failing on it).
- Private EC2 now has `user_data` that installs Python and creates/enables `python-app.service` (it did not exist before).
- Deploy now uses a **venv** (`pip --break-system-packages` is not supported by AL2023's pip).
- SSH user changed `ubuntu` → **`ec2-user`** (AMI is Amazon Linux 2023).
- Instances now have `key_name`; SG rules added: bastion SSH (22), private SSH + app (22/5000) **only from the bastion SG**.
- Terraform `required_version` raised to `>= 1.10` (`use_lockfile` needs it); workflow pins 1.10.5.
- `ssh-keygen.yml`: `~` inside `fileb://` / `file://` isn't expanded by the shell → replaced with `$HOME`.
- 02A: uses an SSH config with `ProxyJump`, cleaner and reliable; removed the unneeded Terraform steps.
- 02B: parameters passed as JSON file (shell quoting was fragile); packages only `python-app/` (previously extracted the whole repo into `/opt/python-app`); finds the instance by tag, so **no `PRIVATE_EC2_INSTANCE_ID` secret needed**; prints SSM output even on failure.

## Quick start (VS Code + GitHub Actions)

1. Open the repo in VS Code. Copy `.env.example` to `.env` and paste your sandbox keys into it (`.env` is gitignored).
2. Open a **Git Bash** terminal in VS Code and run: `bash scripts/bootstrap.sh`
   (creates the S3 state bucket, GitHub OIDC provider and `OIDC-role`, and updates the role ARN in the workflows).
3. Push: `git add -A && git commit -m "bootstrap" && git push`
4. GitHub → Actions, run in order: **Test AWS OIDC** → **Create & Import SSH Key via OIDC** → **01 - Terraform Infra via OIDC** → **02B - OIDC + SSM Deploy** (or 02A).

No GitHub secrets or variables are needed.

## Prerequisites (one-time)

**Quick way:** with admin credentials locally run
`./scripts/bootstrap.sh` (defaults to `manojkumarsahoo-dev/Day-02-OIDC-SSM`; override with `GITHUB_REPO=<user>/<repo>`) – it creates items 1–3 below. Manual details:

1. **S3 state bucket** `terraform-state-bkt-manoj` in `us-east-1` must exist (see `backend.tf`).
2. **GitHub OIDC provider** in IAM (`token.actions.githubusercontent.com`, audience `sts.amazonaws.com`).
3. **IAM role `OIDC-role`** (account `216731772854`) whose trust policy allows your repo, e.g.:
   ```json
   {
     "Effect": "Allow",
     "Principal": {"Federated": "arn:aws:iam::216731772854:oidc-provider/token.actions.githubusercontent.com"},
     "Action": "sts:AssumeRoleWithWebIdentity",
     "Condition": {
       "StringEquals": {"token.actions.githubusercontent.com:aud": "sts.amazonaws.com"},
       "StringLike":   {"token.actions.githubusercontent.com:sub": "repo:<GITHUB_USER>/<REPO>:*"}
     }
   }
   ```
   Permissions needed: EC2, VPC, IAM (role/instance profile), SSM (`SendCommand`, `GetCommandInvocation`, `PutParameter`, `GetParameter`), S3 on the state bucket.
4. Replace the account ID / role ARN in the workflows if yours differs.

## Steps to run

Run from GitHub → **Actions** → select workflow → **Run workflow**.

1. **Test AWS OIDC** (`test.yml`) – must print your caller identity.
2. **Create & Import SSH Key via OIDC** (`ssh-keygen.yml`) – keep the default `github-bastion-key`. Skip only if you use SSM-only *and* set `key_name` accordingly. Run once (re-running fails if the key pair already exists – delete it first).
3. **01 - Terraform Infra via OIDC** (`infra.yml`) – creates VPC, NAT, EC2s. Wait ~3–5 min after it finishes for `user_data` to complete and SSM agent to register.
4. Deploy – choose one:
   - **02B - OIDC + SSM Deploy** (`oidc-ssm.yml`) – recommended, no open SSH needed.
   - **02A - OIDC + Bastion SSH Deploy** (`bastionhost-ssh.yml`).
5. Verify:
   - Public nginx: `terraform output public_website` → `http://<public-ip>`
   - App (from the private instance via SSM Session Manager):
     ```bash
     aws ssm start-session --target <private_instance_id>
     curl http://localhost:5000/health   # {"status":"healthy",...}
     ```

## Cleanup

Run workflow **03 - Terraform Destroy via OIDC** and type `destroy`. The NAT Gateway and Elastic IP cost money while running.

## Security notes

- Bastion SSH is open to `0.0.0.0/0` by default because GitHub-hosted runner IPs change. Set `ssh_allowed_cidr` to restrict it, or just use the SSM workflow and remove the port 22 rule.
- Scope the OIDC role trust policy to your exact repo/branch and use least-privilege permissions.
