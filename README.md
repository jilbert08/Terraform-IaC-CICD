# CI/CD Pipeline for Infrastructure as Code (Terraform + GitHub Actions)

## Project Objective
Automate AWS infrastructure changes with a **GitOps workflow**:
every change goes through a **Pull Request**, where GitHub Actions automatically **formats, validates, security-scans and plans** the Terraform code and posts the plan as a PR comment.
Only when the PR is **merged into `main`** does the pipeline run **`terraform apply`**.
Terraform state is stored remotely in **S3** and locked with **DynamoDB**.

## GitOps Workflow

```
 Developer                     GitHub                                   AWS (ap-south-1)
 ─────────                     ──────                                   ────────────────
 git checkout -b feature/x
 edit terraform/*.tf
 git push ───────────────────► Pull Request to main
                                 │ triggers terraform-ci.yml
                                 ▼
                               Job 1: checks-and-plan
                                 1. terraform fmt -check
                                 2. terraform init  ───────────────────► S3 state + DynamoDB lock
                                 3. terraform validate
                                 4. Checkov security scan
                                 5. terraform plan  ───────────────────► reads current state
                                 6. comment with results + plan on the PR
                                 │
 review plan, click Merge ─────► push to main
                                 ▼
                               Job 1 again, then
                               Job 2: apply (main only)
                                 terraform apply ──────────────────────► VPC, subnets, routes, SGs
```

| Event | Jobs that run | Changes AWS? |
|---|---|---|
| Pull request to `main` | checks-and-plan (+ PR comment) | No |
| Push / merge to `main` | checks-and-plan → **apply** | **Yes** |
| Manual "Terraform Destroy" (type `destroy`) | destroy | Deletes everything |

## Pipeline Stages (`.github/workflows/terraform-ci.yml`)

| # | Stage | Command / action | Fails the pipeline when |
|---|---|---|---|
| 1 | Credentials | `aws-actions/configure-aws-credentials@v4` | Secrets missing or wrong |
| 2 | Format | `terraform fmt -check -recursive -diff` | Code is not formatted |
| 3 | Init | `terraform init -backend-config="bucket=…"` | Backend bucket/table unreachable |
| 4 | Validate | `terraform validate` | Syntax or reference errors |
| 5 | Security scan | `bridgecrewio/checkov-action@v12` with `.checkov.yaml` | A security check fails |
| 6 | Plan | `terraform plan -out=tfplan` | Plan error |
| 7 | PR comment | `actions/github-script@v7` | – (always posts results) |
| 8 | Apply (main only) | `terraform apply -auto-approve tfplan` | Apply error |

Stages 2–6 continue even if one fails, so the PR comment always shows **all** results; the job then stops with an error if any stage failed.

## Secret Configuration
GitHub → repository → **Settings → Secrets and variables → Actions → Repository secrets**:

| Secret | Value |
|---|---|
| `AWS_ACCESS_KEY_ID` | Access key ID of IAM user `terraform-user` |
| `AWS_SECRET_ACCESS_KEY` | Secret access key of `terraform-user` |
| `TF_STATE_BUCKET` | Name of the S3 state bucket, e.g. `tfstate-<account-id>-ap-south-1` |

IAM user `terraform-user` policies: `AmazonEC2FullAccess` (VPC resources), `AmazonS3FullAccess` (state file), `AmazonDynamoDBFullAccess` (state lock).
No credentials are stored in the code; secrets are masked in the logs.

## Remote State Backend (`terraform/backend.tf`)

| Part | Setting |
|---|---|
| S3 bucket | `tfstate-<account-id>-ap-south-1` – versioning on, SSE-S3 encryption, public access blocked |
| State key | `iac-cicd/dev/terraform.tfstate` |
| Lock table | DynamoDB `terraform-state-lock`, partition key `LockID` (String), on-demand |
| Encryption | `encrypt = true` |

The bucket name is passed at `init` time from the `TF_STATE_BUCKET` secret (partial backend configuration).
The bucket and table are created **once, outside Terraform** (bootstrap commands below), so the configuration never manages its own state storage.

### Bootstrap commands (PowerShell, run once)
```powershell
$acct = aws sts get-caller-identity --query Account --output text
$bucket = "tfstate-$acct-ap-south-1"
aws s3api create-bucket --bucket $bucket --region ap-south-1 --create-bucket-configuration LocationConstraint=ap-south-1
aws s3api put-bucket-versioning --bucket $bucket --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket $bucket --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
aws dynamodb create-table --table-name terraform-state-lock --attribute-definitions AttributeName=LockID,AttributeType=S --key-schema AttributeName=LockID,KeyType=HASH --billing-mode PAY_PER_REQUEST --region ap-south-1
```

## Static Security Analysis (`.checkov.yaml`)
Checkov scans the Terraform code on every run. Fixed findings and documented exceptions:

| Check | Topic | Handling |
|---|---|---|
| CKV2_AWS_12 | Default security group must block all traffic | **Fixed** – `aws_default_security_group` with no rules |
| CKV_AWS_24 | No SSH from 0.0.0.0/0 | **Fixed** – SSH only from inside the VPC (`10.0.0.0/16`) |
| CKV2_AWS_11 | VPC flow logs | Skipped – would add paid CloudWatch storage in a lab |
| CKV_AWS_130 | Subnets assign public IPs | Skipped – intended for public subnets |
| CKV_AWS_260 | HTTP 80 from the internet | Skipped – required for a web tier |
| CKV_AWS_382 | Egress to anywhere | Skipped – needed for updates |
| CKV2_AWS_5 | Security group not attached | Skipped – prepared for future web servers |
| CKV_AWS_394 | Availability-zone data source not pinned | Skipped – subnets take the first AZs by index, so a new AZ does not move them |
## Infrastructure Deployed
VPC `10.0.0.0/16`, Internet Gateway, public and private subnets in two Availability Zones, public and private route tables with associations, web security group, locked-down default security group – all free AWS resources.

## Repository Structure
```
├── README.md
├── .gitignore
├── .checkov.yaml                         # security scan configuration
├── .github/workflows/
│   ├── terraform-ci.yml                  # PR: checks + plan comment; main: apply
│   └── terraform-destroy.yml             # manual clean-up
├── terraform/
│   ├── backend.tf                        # S3 backend + DynamoDB lock, provider versions
│   ├── main.tf                           # provider and network resources
│   ├── variables.tf
│   ├── outputs.tf
│   └── terraform.tfvars
└── docs/
    ├── screenshots/                      # | # | Screenshot | Shows |
|---|---|---|
| 1a | ![](docs/screenshots/01a-state-bucket.png) | terraform.tfstate stored in the S3 bucket |
| 1b | ![](docs/screenshots/01b-dynamodb-lock.png) | DynamoDB lock table with LockID key |
| 2 | ![](docs/screenshots/02-github-secrets.png) | The three repository secrets (values hidden) |
| 3 | ![](docs/screenshots/03-first-apply.png) | First pipeline run on main creating the infrastructure |
| 4 | ![](docs/screenshots/04-pr-checks.png) | Pull Request with passing checks |
| 4b | ![](docs/screenshots/04b-pr-fmt-fail.png) | Pipeline catching a formatting error and blocking the merge |
| 5 | ![](docs/screenshots/05-pr-plan-comment.png) | Automated plan comment on the PR |
| 6 | ![](docs/screenshots/06-merge-apply.png) | Apply job after merge |
| 7 | ![](docs/screenshots/07-aws-subnets.png) | New subnet visible in AWS |
    └── pipeline-logs/                    # downloaded workflow logs
```

## How to Make a Change (GitOps)
```powershell
git checkout main
git pull
git checkout -b feature/my-change
# edit files in terraform/
terraform fmt -recursive
git add .
git commit -m "Describe the change"
git push -u origin feature/my-change
```
Open a Pull Request on GitHub → wait for the checks and the plan comment → review → **Merge** → the apply job deploys the change.
`main` is protected: changes only arrive through Pull Requests with passing checks.

## Evidence
| # | Screenshot | Shows |
|---|---|---|
| 1 | ![](docs/screenshots/01-state-backend.png) | S3 state bucket and DynamoDB lock table |
| 2 | ![](docs/screenshots/02-github-secrets.png) | The three repository secrets (values hidden) |
| 3 | ![](docs/screenshots/03-first-apply.png) | First pipeline run on `main` creating the infrastructure |
| 4 | ![](docs/screenshots/04-pr-checks.png) | Pull Request with passing checks |
| 5 | ![](docs/screenshots/05-pr-plan-comment.png) | Automated plan comment on the PR |
| 6 | ![](docs/screenshots/06-merge-apply.png) | Apply job after merge |
| 7 | ![](docs/screenshots/07-aws-subnets.png) | New subnet visible in AWS |

Workflow logs: [`docs/pipeline-logs/`](docs/pipeline-logs/).

## Clean-up
Actions → **Terraform Destroy (manual)** → **Run workflow** → type `destroy`.
The state bucket and lock table cost practically nothing and can stay for later projects.

## Author
**Jilbert Ekka** – RHCSA Certified | Linux & DevOps
