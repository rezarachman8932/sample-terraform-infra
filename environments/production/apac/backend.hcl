# Backend configuration for Production APAC
# Usage: terraform init -backend-config=backend.hcl

bucket         = "kc-terraform-state-apac"
key            = "production/apac/terraform.tfstate"
region         = "ap-southeast-1"
dynamodb_table = "kc-terraform-locks-apac"
encrypt        = true

# Access control
acl = "private"

# Enable state locking
skip_metadata_api_check = false
