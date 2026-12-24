# Open Finance API (Serverless)

Serverless Open Finance API built on AWS and provisioned with Terraform. It implements a consent-based flow for sharing financial data, orchestrated with AWS Step Functions.

> Status: work in progress. Phase 0 (repository and Terraform foundation).

## Architecture (target)

- **API Gateway (HTTP API)**: public entry point, JWT authorization.
- **AWS Step Functions**: orchestrates the consent lifecycle (validation, risk rules, approval, notification).
- **AWS Lambda (Python)**: business logic for each step.
- **Amazon DynamoDB**: consents, accounts, transactions.
- **Amazon EventBridge, SQS (DLQ), SNS**: events, failure handling, notifications.
- **Amazon Cognito**: OAuth2 / JWT authentication.
- **CloudWatch and X-Ray**: logs, metrics, tracing.
- **Terraform**: all infrastructure as code, remote state in S3.
- **GitHub Actions**: CI and deployment through OIDC.

## Repository layout

```
bootstrap/   Terraform for the remote state bucket (applied once, local state)
infra/       Terraform root module for the application
src/         Lambda source code (Python)
tests/       Unit tests
docs/        Architecture documentation
```

## Getting started

Prerequisites: Terraform >= 1.10, AWS CLI v2, Python 3.12, valid AWS credentials.

```bash
# 1. Create the remote state bucket (once)
cd bootstrap
terraform init
terraform apply

# 2. Initialize the application stack
cd ../infra
cp backend.hcl.example backend.hcl   # set the bucket name
terraform init -backend-config=backend.hcl
terraform plan
```

## Roadmap

- [x] Phase 0: repository and Terraform foundation
- [ ] Phase 1: consent flow (DynamoDB, Lambda, Step Functions, API Gateway)
- [ ] Phase 2: multi-institution data aggregation (Map state, partial failures)
- [ ] CI/CD with GitHub Actions
