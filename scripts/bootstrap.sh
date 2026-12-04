#!/usr/bin/env bash
# One-time bootstrap: S3 state bucket + GitHub OIDC provider + IAM role "OIDC-role".
# Run locally with admin AWS credentials:
#   ./scripts/bootstrap.sh            (uses the default repo below)
#   GITHUB_REPO=<user>/<repo> ./scripts/bootstrap.sh   (override)
set -euo pipefail

# Always run from the repo root (works from scripts/ or anywhere)
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Load AWS sandbox keys from .env (gitignored) if present
if [ -f .env ]; then
  set -a; . ./.env; set +a
  echo "Loaded credentials from .env"
fi

# Fail early with a clear message if credentials are missing/invalid
if ! ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text 2>/dev/null); then
  echo "ERROR: AWS credentials are missing or invalid."
  echo "Copy FRESH keys from the Pluralsight sandbox page into the .env file"
  echo "(copy .env.example to .env and fill it in), then run this script again."
  exit 1
fi

GITHUB_REPO="${GITHUB_REPO:-manojkumarsahoo-dev/Day-02-OIDC-SSM}"
# GitHub may issue the OIDC "sub" claim with immutable IDs: repo:<owner>@<ownerId>/<repo>@<repoId>
# Both formats are allowed in the trust policy so either works.
SUB_PLAIN="repo:${GITHUB_REPO}:*"
SUB_WITH_IDS="${SUB_WITH_IDS:-repo:manojkumarsahoo-dev@231850671/Day-02-OIDC-SSM@1465039353:*}"
REGION="${REGION:-us-east-1}"
BUCKET="${BUCKET:-terraform-state-bkt-manoj}"
ROLE_NAME="${ROLE_NAME:-OIDC-role}"
PROVIDER_ARN="arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"

echo "==> S3 state bucket: $BUCKET"
if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  aws s3api create-bucket --bucket "$BUCKET" --region "$REGION"   # us-east-1 needs no LocationConstraint
fi
aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

echo "==> GitHub OIDC provider"
if ! aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER_ARN" >/dev/null 2>&1; then
  aws iam create-open-id-connect-provider \
    --url https://token.actions.githubusercontent.com \
    --client-id-list sts.amazonaws.com \
    --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1
fi

echo "==> IAM role: $ROLE_NAME"
TRUST=$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Federated": "${PROVIDER_ARN}"},
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {"token.actions.githubusercontent.com:aud": "sts.amazonaws.com"},
      "StringLike":   {"token.actions.githubusercontent.com:sub": ["${SUB_PLAIN}", "${SUB_WITH_IDS}"]}
    }
  }]
}
JSON
)
if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  aws iam update-assume-role-policy --role-name "$ROLE_NAME" --policy-document "$TRUST"
else
  aws iam create-role --role-name "$ROLE_NAME" --assume-role-policy-document "$TRUST"
fi
# Lab-grade permissions. Replace with a least-privilege policy for real use.
aws iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AdministratorAccess

echo "Done. Role ARN: arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}"

# Keep workflows in sync with the account this script ran against
if [ -d .github/workflows ]; then
  sed -i -E "s#arn:aws:iam::[0-9]{12}:role/${ROLE_NAME}#arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}#g" .github/workflows/*.yml
  echo "Updated role-to-assume in .github/workflows/*.yml"
fi
echo
echo "NEXT: git add -A && git commit -m 'bootstrap' && git push"
echo "Then GitHub -> Actions: Test AWS OIDC -> ssh-keygen -> Infra -> Deploy"
