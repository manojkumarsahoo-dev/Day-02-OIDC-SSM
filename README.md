# Day-02-OIDC-SSM: Deploy a Python Flask App on AWS with Terraform + GitHub Actions (OIDC)

Provision AWS infrastructure with **Terraform** and deploy a Python Flask app to a **private EC2 instance**, all from **GitHub Actions** using **OIDC** (no long-lived AWS keys stored in GitHub). The app can be deployed in two ways:

- **02A: Bastion + SSH:** the workflow copies the app through the public bastion host to the private instance.
- **02B: SSM Run Command:** the workflow deploys with AWS Systems Manager, so no SSH and no open port 22 are needed.

---

## Architecture

```
GitHub Actions (OIDC -> sts:AssumeRoleWithWebIdentity)
        |
        v
+---------------------------- AWS VPC (us-east-1) ----------------------------+
|                                                                              |
|  Public subnet                          Private subnet                       |
|  +--------------------+  SSH tunnel   +--------------------------------+     |
|  | EC2 (Bastion host) | ------------> | Private EC2 app server         |     |
|  +--------------------+               | Python Flask app, port 5000    |     |
|        |                              | No port 22 exposed             |     |
|  Internet Gateway                     +--------------------------------+     |
|                                          ^ outbound via NAT Gateway          |
|                                          ^ SSM Session Manager / Run Command |
+------------------------------------------------------------------------------+
```

**Terraform creates 17 resources:** VPC, public and private subnets, Internet Gateway, NAT Gateway + Elastic IP, route tables and associations, security groups, IAM role and instance profile for SSM, a public EC2 (bastion) and a private EC2 (app server).

**State backend:** S3 bucket `terraform-state-bkt-manoj` (encrypted, with S3 native state locking via `use_lockfile`).

---

## Repository Structure

```
Day-02-OIDC-SSM/
├── .github/workflows/     # GitHub Actions workflows
├── python-app/            # Flask application
├── scripts/
│   └── bootstrap.sh       # One-time setup: S3 state bucket + GitHub OIDC provider + IAM role
├── .env.example           # Copy to .env and fill in AWS credentials (bootstrap only)
├── backend.tf             # Terraform S3 backend
├── main.tf
├── variables.tf
├── output.tf
├── terraform.tfvars.example
└── README.md
```

## GitHub Actions Workflows

| Workflow | Purpose |
|---|---|
| **Test AWS OIDC** | Verifies GitHub can assume the AWS role via OIDC |
| **Create & Import SSH Key via OIDC** | Generates an ED25519 key pair, imports the public key into EC2, and stores the private key in SSM Parameter Store (SecureString) |
| **01 - Terraform Infra via OIDC** | Creates the VPC, EC2 instances and the rest of the infra |
| **02A - OIDC + Bastion SSH Deploy** | Deploys the Python app to the private EC2 through the bastion (scp/ssh) |
| **02B - OIDC + SSM Deploy** | Deploys the Python app using SSM Run Command |
| **03 - Terraform Destroy via OIDC** | Destroys all Terraform-managed infra (type `destroy` to confirm) |
| **Destroy SSH Key via OIDC** | Deletes the EC2 key pair and the SSM parameter (type `DELETE` to confirm) |

---

## Prerequisites

- An AWS account (or sandbox) with credentials that can create S3 buckets, IAM roles and OIDC providers
- AWS CLI, Git and a Bash shell (Git Bash on Windows works)
- A GitHub repository (this one, cloned or forked)

> **Security:** never commit AWS access keys or write them in shared notes or screenshots. Bootstrap uses short-lived or sandbox credentials from `.env`, which is git-ignored. Everything after bootstrap uses OIDC.

---

## Setup and Usage

### 1. Clone and configure AWS locally (one time)

```bash
git clone https://github.com/manojkumarsahoo-dev/Day-02-OIDC-SSM.git
cd Day-02-OIDC-SSM

cp .env.example .env      # fill in your AWS credentials
aws configure             # region: us-east-1
```

### 2. Run bootstrap (one time)

```bash
cd scripts/
sh bootstrap.sh
```

This creates:

- S3 state bucket `terraform-state-bkt-manoj`
- GitHub OIDC provider
- IAM role `OIDC-role` (and updates the `role-to-assume` value in `.github/workflows/*.yml`)

Then **push the changes** so the workflows in the repo use the new role:

```bash
git add -A && git commit -m "bootstrap" && git push
```

### 3. Update the IAM role trust policy

Bootstrap creates the trust policy with a placeholder, so update it with your repo.

1. Get your subject claim prefix: GitHub repo → **Settings → Actions → OIDC** → copy the **Default subject claim prefix**. It looks like `repo:<owner>@<owner-id>/<repo>@<repo-id>`.
2. AWS Console → **IAM → Roles → `OIDC-role` → Trust relationships → Edit trust policy**:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
        },
        "StringLike": {
          "token.actions.githubusercontent.com:sub": [
            "repo:<owner>@<owner-id>/Day-02-OIDC-SSM@<repo-id>:*",
            "repo:<owner>/Day-02-OIDC-SSM:*"
          ]
        }
      }
    }
  ]
}
```

Replace `<ACCOUNT_ID>`, `<owner>`, `<owner-id>` and `<repo-id>` with your values. Repos created or renamed after July 15, 2026 use immutable subject claims (the `@id` form), so the policy lists both forms.

### 4. Run the GitHub Actions part

Open the repo on GitHub → **Actions** and run these in order:

1. **Test AWS OIDC** → Run workflow. Expected: the connection is verified and `sts get-caller-identity` shows the assumed `OIDC-role`.
2. **Create & Import SSH Key via OIDC** → enter a key pair name (e.g. `github-bastion-keypair`) → Run workflow.
3. **01 - Terraform Infra via OIDC** → Run workflow. Before running, check that `backend.tf` uses the same bucket name as the bootstrap bucket. Expected: `Apply complete! Resources: 17 added`.

### 5. `backend.tf`

```hcl
terraform {
  backend "s3" {
    bucket       = "terraform-state-bkt-manoj" # same as the bootstrap bucket
    key          = "aws-python-app/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
```

### 6. Deploy the Python app (pick one)

**Option A: Bastion + SSH**

1. Run **02A - OIDC + Bastion SSH Deploy**. It copies `python-app/` to `/opt/python-app/` on the private instance with `scp` and installs it with `ssh`.

**Option B: SSM**

1. Run **02B - OIDC + SSM Deploy**. It finds the private instance and deploys through SSM Run Command.

### 7. Verify the deployment

Connect to the private instance with **EC2 → Connect → Session Manager** (SSM), then:

```bash
sudo su -
curl http://localhost:5000/health
# {"application":"Python Flask App","status":"healthy"}

curl http://localhost:5000
# <h1>Hello from AWS EC2!</h1>
# <h2>Terraform + GitHub Actions Deployment</h2>
# <p>My sample Python application is running successfully.</p>

sudo systemctl status python-app.service
# Active: active (running)
```

The app runs as the `python-app.service` systemd unit from `/opt/python-app/venv`.

---

## Cleanup

1. Run **03 - Terraform Destroy via OIDC** and type `destroy` to confirm. Expected: `Destroy complete! Resources: 17 destroyed`.
2. Run **Destroy SSH Key via OIDC**, enter the key pair name and type `DELETE` to confirm. This removes the EC2 key pair and the SSM parameter.
3. Bootstrap resources are **not** removed by the workflows, so delete these manually:
   - S3 state bucket `terraform-state-bkt-manoj` (empty it first)
   - IAM role `OIDC-role` (and the GitHub OIDC provider if you no longer need it)

---

## Key Concepts

- **OIDC federation:** GitHub issues a short-lived token per workflow run, and AWS exchanges it for temporary credentials. No access keys are stored as secrets.
- **Private app server:** the app instance has no public IP and no port 22. It is reachable only through the bastion (SSH tunnel) or SSM.
- **Remote state:** Terraform state lives in S3 with encryption and lock-file support.
- **Secure key handling:** the generated private key is stored in SSM Parameter Store as a SecureString, not in the repo.

## Troubleshooting

| Problem | Likely cause / fix |
|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | Trust policy `sub` doesn't match the repo. Re-copy the subject claim prefix from Settings → Actions → OIDC. |
| Workflows use the wrong role | Run `git push` after `bootstrap.sh` so the updated `role-to-assume` is in the repo. |
| Terraform can't find or lock state | `bucket` in `backend.tf` must exactly match the bootstrap bucket. |
| Bootstrap fails with missing or invalid credentials | Refresh the keys in `.env` and run `bootstrap.sh` again. |
| Can't connect to the private instance | Use SSM Session Manager. The instance needs the SSM instance profile and outbound access through the NAT Gateway. |

## Author

**Manoj Kumar Sahoo**: [GitHub](https://github.com/manojkumarsahoo-dev)
