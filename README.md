# Day-02 – GitHub Actions OIDC + Terraform + SSH/SSM Deploy

Deploys a Flask app to a **private EC2 instance** on AWS using GitHub Actions with **OIDC** (no AWS keys stored in GitHub). Two deploy paths:

- **02A – Bastion SSH:** GitHub runner → public EC2 (bastion) → private EC2
- **02B – SSM Run Command:** GitHub runner → AWS SSM → private EC2 (no SSH needed)

```
GitHub Actions --OIDC--> AWS (OIDC-role)
  Public subnet : public-ec2 (nginx, bastion) + NAT Gateway
  Private subnet: private-ec2 (Flask :5000, systemd python-app.service)
```

## Repo layout

| Path | Purpose |
|---|---|
| `main.tf`, `variables.tf`, `output.tf`, `backend.tf` | VPC, subnets, NAT, SGs, IAM (SSM), 2 EC2s, S3 remote state |
| `python-app/` | Flask app + `requirements.txt` |
| `scripts/bootstrap.sh` | One-time: S3 state bucket + OIDC provider + `OIDC-role` |
| `iam/trust-policy.json` | Reference trust policy (paste in IAM console if you create the role by hand) |
| `.env.example` | Template for sandbox AWS keys (copy to `.env`, gitignored) |
| `terraform.tfvars.example` | Optional variable overrides |
| `.github/workflows/test.yml` | Verify OIDC works |
| `.github/workflows/ssh-keygen.yml` | Create key pair, store private key in SSM Parameter Store |
| `.github/workflows/infra.yml` | Terraform init/validate/plan/apply |
| `.github/workflows/bastionhost-ssh.yml` | Deploy via bastion SSH (02A) |
| `.github/workflows/oidc-ssm.yml` | Deploy via SSM (02B) |
| `.github/workflows/destroy.yml` | Tear everything down (type `destroy`) |

## Quick start

**No GitHub secrets or variables are needed.**

### A. One-time AWS setup (from VS Code)

1. Copy `.env.example` to `.env` and paste your sandbox keys (never commit it; it is gitignored):
   ```
   AWS_ACCESS_KEY_ID=AKIA...
   AWS_SECRET_ACCESS_KEY=...
   AWS_DEFAULT_REGION=us-east-1
   ```
2. In a **Git Bash** terminal in VS Code (not `sh`):
   ```bash
   bash scripts/bootstrap.sh
   ```
   It creates the S3 state bucket, the GitHub OIDC provider and `OIDC-role`, and writes your account ID into the workflows. Safe to re-run.
3. Check:
   ```bash
   aws iam list-open-id-connect-providers
   aws iam get-role --role-name OIDC-role --query Role.AssumeRolePolicyDocument
   ```
4. Push:
   ```bash
   git add -A && git commit -m "bootstrap" && git push
   ```

### B. Run workflows (GitHub → Actions → Run workflow), in order

1. **Test AWS OIDC** – should print the account ID and `assumed-role/OIDC-role`.
2. **Create & Import SSH Key via OIDC** – keep the default key name `github-bastion-key`. Run once.
3. **01 - Terraform Infra via OIDC** – wait 3–5 min afterwards for `user_data` and the SSM agent.
4. Deploy, choose one:
   - **02B - OIDC + SSM Deploy** (recommended)
   - **02A - OIDC + Bastion SSH Deploy**
5. Verify:
   - Public nginx: `terraform output public_website` → `http://<public-ip>`
   - App on the private instance:
     ```bash
     aws ssm start-session --target <private_instance_id>
     curl http://localhost:5000/health
     ```

### C. Cleanup

Run **03 - Terraform Destroy via OIDC** and type `destroy`. (NAT Gateway + Elastic IP cost money while running.) When the sandbox is deleted/recreated, the account ID changes: run `bootstrap.sh` again and push.

## Trust policy (important)

GitHub can issue the OIDC `sub` claim with **immutable IDs**: `repo:<owner>@<ownerId>/<repo>@<repoId>`. A trust policy that only lists `repo:<owner>/<repo>:*` is rejected and `configure-aws-credentials` keeps retrying "Assuming role with OIDC". The trust policy therefore allows both forms (see `iam/trust-policy.json`):

```
repo:manojkumarsahoo-dev@231850671/Day-02-OIDC-SSM@1465039353:*
repo:manojkumarsahoo-dev/Day-02-OIDC-SSM:*
```

To edit by hand: IAM → Roles → OIDC-role → Trust relationships → Edit trust policy. If you fork/rename the repo, the IDs change; override with `SUB_WITH_IDS=... bash scripts/bootstrap.sh`.

## What was fixed

**Terraform / app**
- Added `python-app/prepare-host.sh` (idempotent host setup run by both deploy workflows) and `user_data_replace_on_change` on the private EC2.
- Added missing `python-app/requirements.txt`; the `python-app.service` systemd unit is now created by `user_data` on the private EC2 (Python + pip installed there too).
- App installs into a **venv** (`pip --break-system-packages` is unsupported on AL2023's pip).
- SSH user `ubuntu` → **`ec2-user`** (Amazon Linux 2023).
- Instances get `key_name`; security groups: bastion SSH (22), private SSH + app (22/5000) only from the bastion SG.
- Private EC2 waits for the NAT route before `user_data` runs.
- Terraform `>= 1.10` (needed for `use_lockfile`); workflows pin 1.10.5.
- Variables moved to `variables.tf`; added `.gitignore`, `terraform.tfvars.example`.

**Workflows**
- `ssh-keygen.yml`: `~` is not expanded inside `file://` / `fileb://` → `$HOME`.
- 02A: SSH config with `ProxyJump`; unneeded Terraform steps removed; health check after restart.
- 02B: parameters passed as a JSON file; packages only `python-app/`; finds the instance by tag (no `PRIVATE_EC2_INSTANCE_ID` secret); prints SSM output even on failure.
- Added `destroy.yml` with a confirmation input.
- Role ARN updated to the current sandbox account.

**Bootstrap**
- `scripts/bootstrap.sh`: runs from any folder, loads `.env`, checks credentials first, passes the trust policy inline (the Windows AWS CLI cannot read Git Bash `/tmp` paths), accepts both `sub` formats, and syncs the role ARN into the workflows.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `InvalidClientTokenId` in `bootstrap.sh` | Missing/expired sandbox keys. Copy fresh keys into `.env`. |
| Workflow loops on "Assuming role with OIDC" | Trust policy `sub` doesn't match (see Trust policy section), or workflows still contain an old account ID. |
| `Unable to load paramfile file:///tmp/trust.json` | You are running an old `bootstrap.sh`; use the one in this repo. |
| `terraform init` fails on backend | State bucket `terraform-state-bkt-manoj` missing: run `bootstrap.sh`. |
| `key pair does not exist` during apply | Run the **ssh-keygen** workflow before Infra (or change `key_name`). |
| ssh-keygen workflow fails "key pair already exists" | Delete the key pair in EC2 → Key pairs, or use another `key_name`. |
| `scp: remote mkdir "/opt/python-app/": Permission denied` | Private EC2 was created before `user_data` existed. Fixed: deploy workflows now run `python-app/prepare-host.sh` first (installs Python, creates `/opt/python-app` + service). |
| 02B fails right after Infra | SSM agent / `user_data` not ready yet; wait a few minutes and re-run. |
| Sandbox blocks IAM actions | Some sandboxes restrict IAM; create the role manually with `iam/trust-policy.json`. |

## Security notes

- Bastion SSH is open to `0.0.0.0/0` by default because GitHub-hosted runner IPs change. Set `ssh_allowed_cidr` to restrict it, or use only the SSM workflow and drop the port 22 rules.
- `OIDC-role` has `AdministratorAccess` for the lab; use least privilege for real projects and scope the trust policy to your repo/branch.
- Never commit `.env` or paste sandbox keys into chats or screenshots.
