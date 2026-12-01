# ------------------------------------------------------------
# Terraform settings and REMOTE STATE BACKEND
#
# State file : stored in an S3 bucket (versioned, encrypted, private)
# State lock : DynamoDB table "terraform-state-lock" (stops two runs at once)
#
# The bucket name is not written here. The pipeline passes it at init time
# from the GitHub secret TF_STATE_BUCKET:
#   terraform init -backend-config="bucket=<state bucket name>"
# ------------------------------------------------------------
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    key            = "iac-cicd/dev/terraform.tfstate"
    region         = "ap-south-1"
    dynamodb_table = "terraform-state-lock"
    encrypt        = true
  }
}
