# Deployment Handoff (AWS CLI Agent)

Use this when credentials are available on another agent or machine.

## 1. Required Inputs

- AWS account credentials with permissions for:
  - IAM (role/policy create/update)
  - Lambda
  - SQS
  - DynamoDB
  - ECR
  - ECS
  - ELBv2
  - CloudWatch Logs
  - EC2 describe/create security groups
- Region: `ap-northeast-1` (Tokyo)

## 2. Run Deployment

From repo root:

```powershell
.\deployment\deploy.ps1 -ProjectName campus-buzz -Region ap-northeast-1
```

Expected output includes:

- `ALB URL: http://<dns-name>`

## 3. Post-Deploy Smoke Test

1. Open ALB home page.
2. Submit one invalid sample (missing/invalid data) and one valid sample.
3. Confirm final status changes from `PENDING` to:
   - `INCOMPLETE` or `NEEDS REVISION` for invalid sample
   - `APPROVED` for valid sample

## 4. Demo Checklist

1. Show 3 ECS services running.
2. Show 3 Lambda functions + SQS event source mappings.
3. Show one DynamoDB item before/after status update.
4. Show end-to-end browser workflow.

