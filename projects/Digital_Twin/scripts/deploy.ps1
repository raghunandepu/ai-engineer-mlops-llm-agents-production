param(
    [string]$Environment = "dev",   # dev | test | prod
    [string]$ProjectName = "twin"
)
$ErrorActionPreference = "Stop"

Write-Host "Deploying $ProjectName to $Environment ..." -ForegroundColor Green

# Project root = parent of this scripts folder
$ProjectRoot = Split-Path $PSScriptRoot -Parent

# Load backend/.env so the OpenRouter key can be passed to Terraform as a variable
$envFile = Join-Path $ProjectRoot "backend\.env"
Get-Content $envFile | ForEach-Object {
    if ($_ -match '^\s*([^#=]+?)\s*=\s*(.*)$') {
        [System.Environment]::SetEnvironmentVariable($matches[1], $matches[2].Trim('"'), 'Process')
    }
}
if (-not $env:OPENROUTER_API_KEY) { throw "OPENROUTER_API_KEY is not set in backend\.env" }
$env:TF_VAR_openrouter_api_key = $env:OPENROUTER_API_KEY

# Needed because deploy.py prints a unicode check mark
$env:PYTHONIOENCODING = "utf-8"

# 1. Build Lambda package
Write-Host "Building Lambda package..." -ForegroundColor Yellow
Set-Location (Join-Path $ProjectRoot "backend")
uv run deploy.py
Set-Location $ProjectRoot

# 2. Terraform workspace & apply
Set-Location (Join-Path $ProjectRoot "terraform")
# Use the S3 state backend created in Part 3. One fixed key; workspaces keep each environment's state apart.
$awsAccountId = aws sts get-caller-identity --query Account --output text
$awsRegion = if ($env:DEFAULT_AWS_REGION) { $env:DEFAULT_AWS_REGION } else { "us-east-1" }
terraform init -input=false -reconfigure `
  -backend-config="bucket=twin-terraform-state-$awsAccountId" `
  -backend-config="key=terraform.tfstate" `
  -backend-config="region=$awsRegion" `
  -backend-config="dynamodb_table=twin-terraform-locks" `
  -backend-config="encrypt=true"

$workspaces = terraform workspace list
if (-not ($workspaces | Select-String $Environment)) {
    terraform workspace new $Environment
} else {
    terraform workspace select $Environment
}

# prod.tfvars is optional (gitignored, absent in CI); terraform.tfvars is always loaded
if ($Environment -eq "prod" -and (Test-Path "prod.tfvars")) {
    terraform apply -var-file="prod.tfvars" -var="project_name=$ProjectName" -var="environment=$Environment" -auto-approve
} else {
    terraform apply -var="project_name=$ProjectName" -var="environment=$Environment" -auto-approve
}

$ApiUrl         = terraform output -raw api_gateway_url
$FrontendBucket = terraform output -raw s3_frontend_bucket
$CustomUrl      = terraform output -raw custom_domain_url
$CfUrl          = terraform output -raw cloudfront_url

# 3. Build + deploy frontend
Set-Location (Join-Path $ProjectRoot "frontend")

Write-Host "Setting API URL for production..." -ForegroundColor Yellow
"NEXT_PUBLIC_API_URL=$ApiUrl" | Out-File .env.production -Encoding utf8

npm install
npm run build
aws s3 sync .\out "s3://$FrontendBucket/" --delete
Set-Location $ProjectRoot

# 4. Final summary
Write-Host "Deployment complete!" -ForegroundColor Green
Write-Host "CloudFront URL : $CfUrl" -ForegroundColor Cyan
if ($CustomUrl) {
    Write-Host "Custom domain  : $CustomUrl" -ForegroundColor Cyan
}
Write-Host "API Gateway    : $ApiUrl" -ForegroundColor Cyan
