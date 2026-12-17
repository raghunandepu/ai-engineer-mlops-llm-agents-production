terraform {
  required_version = ">= 1.0"

  # Bucket, key, region, lock table and encryption are passed by the deploy/destroy scripts
  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  # Uses AWS CLI configuration (aws configure / AWS_PROFILE)
}

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}
