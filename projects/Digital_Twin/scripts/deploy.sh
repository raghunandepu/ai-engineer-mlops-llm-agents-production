#!/bin/bash
set -e

ENVIRONMENT=${1:-dev}          # dev | test | prod
PROJECT_NAME=${2:-twin}

echo "🚀 Deploying ${PROJECT_NAME} to ${ENVIRONMENT}..."

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Read KEY=value lines from backend/.env if it exists (not sourced, so no shell code runs).
# CI has no .env file; there the secrets arrive as environment variables instead.
ENV_FILE="$PROJECT_ROOT/backend/.env"
[ -f "$ENV_FILE" ] || ENV_FILE=/dev/null
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%$'\r'}"   # Windows files end lines with CRLF; drop the carriage return
  if [[ "$line" =~ ^[[:space:]]*([^#=[:space:]]+)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
    value="${BASH_REMATCH[2]}"
    value="${value%"${value##*[![:space:]]}"}"   # trim trailing spaces
    value="${value%\"}"; value="${value#\"}"
    export "${BASH_REMATCH[1]}=$value"
  fi
done < "$ENV_FILE"

if [ -z "$OPENROUTER_API_KEY" ]; then
  echo "❌ OPENROUTER_API_KEY is not set (backend/.env locally, or the OPENROUTER_API_KEY secret in CI)"
  exit 1
fi
export TF_VAR_openrouter_api_key="$OPENROUTER_API_KEY"
export PYTHONIOENCODING=utf-8

# 1. Build Lambda package
echo "📦 Building Lambda package..."
(cd "$PROJECT_ROOT/backend" && uv run deploy.py)

# 2. Terraform workspace & apply
cd "$PROJECT_ROOT/terraform"
# Use the S3 state backend created in Part 3. One fixed key; workspaces keep each environment's state apart.
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
AWS_REGION=${DEFAULT_AWS_REGION:-us-east-1}
terraform init -input=false -reconfigure \
  -backend-config="bucket=twin-terraform-state-${AWS_ACCOUNT_ID}" \
  -backend-config="key=terraform.tfstate" \
  -backend-config="region=${AWS_REGION}" \
  -backend-config="dynamodb_table=twin-terraform-locks" \
  -backend-config="encrypt=true"

if ! terraform workspace list | grep -q "$ENVIRONMENT"; then
  terraform workspace new "$ENVIRONMENT"
else
  terraform workspace select "$ENVIRONMENT"
fi

# prod.tfvars is optional (gitignored, absent in CI); terraform.tfvars is always loaded
if [ "$ENVIRONMENT" = "prod" ] && [ -f "prod.tfvars" ]; then
  terraform apply -var-file=prod.tfvars -var="project_name=$PROJECT_NAME" -var="environment=$ENVIRONMENT" -auto-approve
else
  terraform apply -var="project_name=$PROJECT_NAME" -var="environment=$ENVIRONMENT" -auto-approve
fi

API_URL=$(terraform output -raw api_gateway_url)
FRONTEND_BUCKET=$(terraform output -raw s3_frontend_bucket)
CUSTOM_URL=$(terraform output -raw custom_domain_url 2>/dev/null || true)
CF_URL=$(terraform output -raw cloudfront_url)

# 3. Build + deploy frontend
cd "$PROJECT_ROOT/frontend"
echo "📝 Setting API URL for production..."
echo "NEXT_PUBLIC_API_URL=$API_URL" > .env.production
npm install
npm run build
aws s3 sync ./out "s3://$FRONTEND_BUCKET/" --delete

# 4. Final messages
echo -e "\n✅ Deployment complete!"
echo "🌐 CloudFront URL : $CF_URL"
if [ -n "$CUSTOM_URL" ]; then
  echo "🔗 Custom domain  : $CUSTOM_URL"
fi
echo "📡 API Gateway    : $API_URL"
