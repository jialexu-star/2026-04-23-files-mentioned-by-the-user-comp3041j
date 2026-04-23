# Campus Buzz Mini-Project (COMP3041J)

This repository implements the required hybrid architecture:

- 3 container services
- 3 serverless functions
- event-driven workflow

## Required Components Mapping

1. `presentation-service` (container)
2. `workflow-service` (container)
3. `data-service` (container)
4. `submission_event_function` (serverless)
5. `processing_function` (serverless)
6. `result_update_function` (serverless)

## High-Level Flow

1. User submits event through Presentation Service.
2. Presentation calls Workflow Service.
3. Workflow stores initial record via Data Service, then writes to `submission-created` queue.
4. Submission Event Function forwards message to processing queue.
5. Processing Function applies project rules and sends computed result to result queue.
6. Result Update Function updates DynamoDB record.
7. User views final result via Presentation Service -> Data Service.

## Project Structure

```text
services/
  presentation/
  workflow/
  data/
lambdas/
  submission_event/
  processing/
  result_update/
deployment/
  deploy.ps1
  lambda-trust-policy.json
docker-compose.local.yml
```

## Local Dev (Container-Only Sanity Check)

This local mode validates container interactions only.
The full 3 Lambda async chain is intended for AWS deployment.

1. Build and run:

```powershell
docker compose -f .\docker-compose.local.yml up --build
```

2. Open:

```text
http://localhost:8000
```

## AWS Deployment (Recommended for Online Demo)

Use:

```powershell
.\deployment\deploy.ps1 -Region ap-northeast-1 -ProjectName campus-buzz
```

The script will:

1. Create ECR repositories and push 3 container images.
2. Create DynamoDB table.
3. Create 3 SQS queues.
4. Deploy 3 Lambda functions and wire SQS triggers.
5. Deploy ECS Fargate services + ALB routing.

After deployment, it prints the ALB URL for demo access.

## Environment Requirements

- Docker Desktop
- AWS CLI v2
- AWS credentials configured (`aws configure` or env vars)

