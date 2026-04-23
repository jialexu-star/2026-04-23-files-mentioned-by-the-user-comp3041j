param(
  [string]$ProjectName = "campus-buzz",
  [string]$Region = "ap-northeast-1",
  [string]$AwsCliPath = "C:\Program Files\Amazon\AWSCLIV2\aws.exe"
)

$ErrorActionPreference = "Stop"
# Let script handle AWS CLI non-zero exits explicitly via $LASTEXITCODE.
if ($null -ne (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue)) {
  $PSNativeCommandUseErrorActionPreference = $false
}

if (-not (Test-Path $AwsCliPath)) {
  throw "AWS CLI not found at $AwsCliPath"
}

$ScriptRoot = Split-Path -Parent $PSCommandPath
$RepoRoot = Split-Path -Parent $ScriptRoot
$OutDir = Join-Path $ScriptRoot "out"
if (-not (Test-Path $OutDir)) {
  New-Item -ItemType Directory -Path $OutDir | Out-Null
}

function AwsText {
  param([string[]]$AwsArgs)
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  $output = & $AwsCliPath @AwsArgs
  $ErrorActionPreference = $prevEap
  if ($LASTEXITCODE -ne 0) {
    throw "AWS CLI command failed: aws $($AwsArgs -join ' ')"
  }
  return ($output | Out-String).Trim()
}

function AwsTry {
  param([string[]]$AwsArgs)
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  $output = & $AwsCliPath @AwsArgs 2>$null
  $ErrorActionPreference = $prevEap
  if ($LASTEXITCODE -ne 0) {
    return $null
  }
  return ($output | Out-String).Trim()
}

function Ensure-IamRole {
  param(
    [string]$RoleName,
    [string]$TrustPolicyFile
  )
  $existing = AwsTry @("iam", "get-role", "--role-name", $RoleName, "--query", "Role.Arn", "--output", "text")
  if (-not $existing -or $existing -eq "None") {
    Write-Host "Creating IAM role: $RoleName"
    $existing = AwsText @(
      "iam", "create-role",
      "--role-name", $RoleName,
      "--assume-role-policy-document", "file://$TrustPolicyFile",
      "--query", "Role.Arn",
      "--output", "text"
    )
  } else {
    Write-Host "IAM role exists: $RoleName"
  }
  return $existing
}

function Ensure-LogGroup {
  param([string]$LogGroupName)
  $exists = AwsTry @("logs", "describe-log-groups", "--log-group-name-prefix", $LogGroupName, "--region", $Region, "--query", "logGroups[?logGroupName=='$LogGroupName'].logGroupName | [0]", "--output", "text")
  if (-not $exists -or $exists -eq "None") {
    AwsText @("logs", "create-log-group", "--log-group-name", $LogGroupName, "--region", $Region) | Out-Null
  }
}

function Ensure-TargetGroup {
  param(
    [string]$Name,
    [string]$VpcId,
    [string]$HealthPath
  )
  $tgArn = AwsTry @("elbv2", "describe-target-groups", "--names", $Name, "--region", $Region, "--query", "TargetGroups[0].TargetGroupArn", "--output", "text")
  if (-not $tgArn -or $tgArn -eq "None") {
    $tgArn = AwsText @(
      "elbv2", "create-target-group",
      "--name", $Name,
      "--protocol", "HTTP",
      "--port", "8000",
      "--target-type", "ip",
      "--vpc-id", $VpcId,
      "--health-check-path", $HealthPath,
      "--region", $Region,
      "--query", "TargetGroups[0].TargetGroupArn",
      "--output", "text"
    )
  }
  return $tgArn
}

function Ensure-ListenerRule {
  param(
    [string]$ListenerArn,
    [string]$Priority,
    [string]$PathPattern,
    [string]$TargetGroupArn
  )
  $existingRule = AwsTry @(
    "elbv2", "describe-rules",
    "--listener-arn", $ListenerArn,
    "--region", $Region,
    "--query", "Rules[?Priority=='$Priority'].RuleArn | [0]",
    "--output", "text"
  )

  if (-not $existingRule -or $existingRule -eq "None") {
    AwsText @(
      "elbv2", "create-rule",
      "--listener-arn", $ListenerArn,
      "--priority", $Priority,
      "--conditions", "Field=path-pattern,Values=$PathPattern",
      "--actions", "Type=forward,TargetGroupArn=$TargetGroupArn",
      "--region", $Region
    ) | Out-Null
  } else {
    AwsText @(
      "elbv2", "modify-rule",
      "--rule-arn", $existingRule,
      "--conditions", "Field=path-pattern,Values=$PathPattern",
      "--actions", "Type=forward,TargetGroupArn=$TargetGroupArn",
      "--region", $Region
    ) | Out-Null
  }
}

function Ensure-LambdaFunction {
  param(
    [string]$FunctionName,
    [string]$ZipPath,
    [string]$RoleArn,
    [string]$Handler,
    [hashtable]$Variables
  )

  $envObj = @{ Variables = $Variables }
  $envJson = $envObj | ConvertTo-Json -Compress -Depth 10
  $envFile = Join-Path $OutDir "$FunctionName-env.json"
  [System.IO.File]::WriteAllText($envFile, $envJson, [System.Text.Encoding]::ASCII)

  $existing = AwsTry @("lambda", "get-function", "--function-name", $FunctionName, "--region", $Region, "--query", "Configuration.FunctionArn", "--output", "text")
  if (-not $existing -or $existing -eq "None") {
    Write-Host "Creating Lambda: $FunctionName"
    AwsText @(
      "lambda", "create-function",
      "--function-name", $FunctionName,
      "--runtime", "python3.12",
      "--handler", $Handler,
      "--role", $RoleArn,
      "--timeout", "30",
      "--memory-size", "256",
      "--zip-file", "fileb://$ZipPath",
      "--environment", "file://$envFile",
      "--region", $Region
    ) | Out-Null
  } else {
    Write-Host "Updating Lambda: $FunctionName"
    AwsText @("lambda", "update-function-code", "--function-name", $FunctionName, "--zip-file", "fileb://$ZipPath", "--region", $Region) | Out-Null
    AwsText @(
      "lambda", "update-function-configuration",
      "--function-name", $FunctionName,
      "--runtime", "python3.12",
      "--handler", $Handler,
      "--role", $RoleArn,
      "--timeout", "30",
      "--memory-size", "256",
      "--environment", "file://$envFile",
      "--region", $Region
    ) | Out-Null
  }
}

function Ensure-EventSourceMapping {
  param(
    [string]$FunctionName,
    [string]$QueueArn
  )
  $existing = AwsTry @(
    "lambda", "list-event-source-mappings",
    "--function-name", $FunctionName,
    "--event-source-arn", $QueueArn,
    "--region", $Region,
    "--query", "EventSourceMappings[0].UUID",
    "--output", "text"
  )
  if (-not $existing -or $existing -eq "None") {
    AwsText @(
      "lambda", "create-event-source-mapping",
      "--function-name", $FunctionName,
      "--event-source-arn", $QueueArn,
      "--batch-size", "1",
      "--enabled",
      "--region", $Region
    ) | Out-Null
  }
}

Write-Host "== Checking tools =="
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
  throw "Docker is required but not found in PATH."
}

Write-Host "== AWS account =="
$AccountId = AwsText @("sts", "get-caller-identity", "--query", "Account", "--output", "text")
Write-Host "Account: $AccountId"

$TableName = "$ProjectName-submissions"
$SubmissionQueueName = "$ProjectName-submission-created"
$ProcessingQueueName = "$ProjectName-processing-requests"
$ResultQueueName = "$ProjectName-result-updates"

$LambdaRoleName = "$ProjectName-lambda-role"
$EcsExecRoleName = "$ProjectName-ecs-task-exec-role"
$EcsTaskRoleName = "$ProjectName-ecs-task-role"

$ClusterName = "$ProjectName-cluster"
$AlbName = "$ProjectName-alb"
$AlbSgName = "$ProjectName-alb-sg"
$EcsSgName = "$ProjectName-ecs-sg"

$PresentationRepo = "$ProjectName-presentation"
$WorkflowRepo = "$ProjectName-workflow"
$DataRepo = "$ProjectName-data"

$SubmissionLambdaName = "$ProjectName-submission-event-fn"
$ProcessingLambdaName = "$ProjectName-processing-fn"
$ResultLambdaName = "$ProjectName-result-update-fn"

Write-Host "== Create ECR repositories =="
foreach ($repo in @($PresentationRepo, $WorkflowRepo, $DataRepo)) {
  $exists = AwsTry @("ecr", "describe-repositories", "--repository-names", $repo, "--region", $Region, "--query", "repositories[0].repositoryName", "--output", "text")
  if (-not $exists -or $exists -eq "None") {
    AwsText @("ecr", "create-repository", "--repository-name", $repo, "--region", $Region) | Out-Null
  }
}

Write-Host "== Create DynamoDB table =="
$tableExists = AwsTry @("dynamodb", "describe-table", "--table-name", $TableName, "--region", $Region, "--query", "Table.TableName", "--output", "text")
if (-not $tableExists -or $tableExists -eq "None") {
  AwsText @(
    "dynamodb", "create-table",
    "--table-name", $TableName,
    "--attribute-definitions", "AttributeName=submission_id,AttributeType=S",
    "--key-schema", "AttributeName=submission_id,KeyType=HASH",
    "--billing-mode", "PAY_PER_REQUEST",
    "--region", $Region
  ) | Out-Null
  AwsText @("dynamodb", "wait", "table-exists", "--table-name", $TableName, "--region", $Region) | Out-Null
}

Write-Host "== Create SQS queues =="
$SubmissionQueueUrl = AwsText @("sqs", "create-queue", "--queue-name", $SubmissionQueueName, "--region", $Region, "--query", "QueueUrl", "--output", "text")
$ProcessingQueueUrl = AwsText @("sqs", "create-queue", "--queue-name", $ProcessingQueueName, "--region", $Region, "--query", "QueueUrl", "--output", "text")
$ResultQueueUrl = AwsText @("sqs", "create-queue", "--queue-name", $ResultQueueName, "--region", $Region, "--query", "QueueUrl", "--output", "text")

$SubmissionQueueArn = AwsText @("sqs", "get-queue-attributes", "--queue-url", $SubmissionQueueUrl, "--attribute-names", "QueueArn", "--region", $Region, "--query", "Attributes.QueueArn", "--output", "text")
$ProcessingQueueArn = AwsText @("sqs", "get-queue-attributes", "--queue-url", $ProcessingQueueUrl, "--attribute-names", "QueueArn", "--region", $Region, "--query", "Attributes.QueueArn", "--output", "text")
$ResultQueueArn = AwsText @("sqs", "get-queue-attributes", "--queue-url", $ResultQueueUrl, "--attribute-names", "QueueArn", "--region", $Region, "--query", "Attributes.QueueArn", "--output", "text")

Write-Host "== IAM roles =="
$LambdaRoleArn = Ensure-IamRole -RoleName $LambdaRoleName -TrustPolicyFile (Join-Path $ScriptRoot "lambda-trust-policy.json")
AwsText @("iam", "attach-role-policy", "--role-name", $LambdaRoleName, "--policy-arn", "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole") | Out-Null

$lambdaPolicy = @{
  Version = "2012-10-17"
  Statement = @(
    @{
      Effect = "Allow"
      Action = @("dynamodb:GetItem", "dynamodb:UpdateItem")
      Resource = "arn:aws:dynamodb:${Region}:${AccountId}:table/$TableName"
    },
    @{
      Effect = "Allow"
      Action = @("sqs:SendMessage", "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes")
      Resource = @($SubmissionQueueArn, $ProcessingQueueArn, $ResultQueueArn)
    }
  )
} | ConvertTo-Json -Depth 10
$LambdaPolicyPath = Join-Path $OutDir "lambda-inline-policy.json"
[System.IO.File]::WriteAllText($LambdaPolicyPath, $lambdaPolicy, [System.Text.Encoding]::ASCII)
AwsText @("iam", "put-role-policy", "--role-name", $LambdaRoleName, "--policy-name", "$ProjectName-lambda-inline", "--policy-document", "file://$LambdaPolicyPath") | Out-Null

$EcsExecRoleArn = Ensure-IamRole -RoleName $EcsExecRoleName -TrustPolicyFile (Join-Path $ScriptRoot "ecs-task-trust-policy.json")
AwsText @("iam", "attach-role-policy", "--role-name", $EcsExecRoleName, "--policy-arn", "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy") | Out-Null

$EcsTaskRoleArn = Ensure-IamRole -RoleName $EcsTaskRoleName -TrustPolicyFile (Join-Path $ScriptRoot "ecs-task-trust-policy.json")
$ecsAppPolicy = @{
  Version = "2012-10-17"
  Statement = @(
    @{
      Effect = "Allow"
      Action = @("dynamodb:DescribeTable", "dynamodb:PutItem", "dynamodb:GetItem", "dynamodb:UpdateItem")
      Resource = "arn:aws:dynamodb:${Region}:${AccountId}:table/$TableName"
    },
    @{
      Effect = "Allow"
      Action = @("sqs:SendMessage")
      Resource = $SubmissionQueueArn
    }
  )
} | ConvertTo-Json -Depth 10
$EcsPolicyPath = Join-Path $OutDir "ecs-inline-policy.json"
[System.IO.File]::WriteAllText($EcsPolicyPath, $ecsAppPolicy, [System.Text.Encoding]::ASCII)
AwsText @("iam", "put-role-policy", "--role-name", $EcsTaskRoleName, "--policy-name", "$ProjectName-ecs-inline", "--policy-document", "file://$EcsPolicyPath") | Out-Null

Write-Host "Waiting for IAM propagation..."
Start-Sleep -Seconds 12

Write-Host "== Package and deploy Lambda functions =="
$SubmissionZip = Join-Path $OutDir "submission_event.zip"
$ProcessingZip = Join-Path $OutDir "processing.zip"
$ResultZip = Join-Path $OutDir "result_update.zip"

Compress-Archive -Path (Join-Path $RepoRoot "lambdas\submission_event\*") -DestinationPath $SubmissionZip -Force
Compress-Archive -Path (Join-Path $RepoRoot "lambdas\processing\*") -DestinationPath $ProcessingZip -Force
Compress-Archive -Path (Join-Path $RepoRoot "lambdas\result_update\*") -DestinationPath $ResultZip -Force

Ensure-LambdaFunction -FunctionName $SubmissionLambdaName -ZipPath $SubmissionZip -RoleArn $LambdaRoleArn -Handler "lambda_function.lambda_handler" -Variables @{
  PROCESSING_QUEUE_URL = $ProcessingQueueUrl
}
Ensure-LambdaFunction -FunctionName $ProcessingLambdaName -ZipPath $ProcessingZip -RoleArn $LambdaRoleArn -Handler "lambda_function.lambda_handler" -Variables @{
  DDB_TABLE = $TableName
  RESULT_QUEUE_URL = $ResultQueueUrl
}
Ensure-LambdaFunction -FunctionName $ResultLambdaName -ZipPath $ResultZip -RoleArn $LambdaRoleArn -Handler "lambda_function.lambda_handler" -Variables @{
  DDB_TABLE = $TableName
}

Ensure-EventSourceMapping -FunctionName $SubmissionLambdaName -QueueArn $SubmissionQueueArn
Ensure-EventSourceMapping -FunctionName $ProcessingLambdaName -QueueArn $ProcessingQueueArn
Ensure-EventSourceMapping -FunctionName $ResultLambdaName -QueueArn $ResultQueueArn

Write-Host "== Build and push container images =="
$EcrRegistry = "$AccountId.dkr.ecr.$Region.amazonaws.com"
$loginPassword = AwsText @("ecr", "get-login-password", "--region", $Region)
# PowerShell piping to stdin can corrupt line endings for this token on some setups.
docker login --username AWS --password $loginPassword $EcrRegistry | Out-Null
if ($LASTEXITCODE -ne 0) {
  throw "Docker login to ECR failed for $EcrRegistry"
}

$imageMap = @{
  "presentation" = @{
    RepoName = $PresentationRepo
    BuildPath = Join-Path $RepoRoot "services\presentation"
  }
  "workflow" = @{
    RepoName = $WorkflowRepo
    BuildPath = Join-Path $RepoRoot "services\workflow"
  }
  "data" = @{
    RepoName = $DataRepo
    BuildPath = Join-Path $RepoRoot "services\data"
  }
}

foreach ($svc in $imageMap.Keys) {
  $repoName = $imageMap[$svc].RepoName
  $buildPath = $imageMap[$svc].BuildPath
  $localTag = "${ProjectName}-${svc}:latest"
  $remoteTag = "${EcrRegistry}/${repoName}:latest"
  Write-Host "Building image for $svc"
  docker build -t $localTag $buildPath | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Docker build failed for $svc" }
  docker tag $localTag $remoteTag
  if ($LASTEXITCODE -ne 0) { throw "Docker tag failed for $svc" }
  docker push $remoteTag | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Docker push failed for $svc" }
}

Write-Host "== ECS network and ALB =="
$VpcId = AwsText @("ec2", "describe-vpcs", "--filters", "Name=isDefault,Values=true", "--region", $Region, "--query", "Vpcs[0].VpcId", "--output", "text")
if (-not $VpcId -or $VpcId -eq "None") {
  throw "No default VPC found. Please create one or update deploy script."
}

$SubnetText = AwsText @("ec2", "describe-subnets", "--filters", "Name=vpc-id,Values=$VpcId", "--region", $Region, "--query", "Subnets[?MapPublicIpOnLaunch==`true`].SubnetId", "--output", "text")
$Subnets = @($SubnetText -split "\s+" | Where-Object { $_ })
if ($Subnets.Count -lt 2) {
  $SubnetText = AwsText @("ec2", "describe-subnets", "--filters", "Name=vpc-id,Values=$VpcId", "--region", $Region, "--query", "Subnets[].SubnetId", "--output", "text")
  $Subnets = @($SubnetText -split "\s+" | Where-Object { $_ })
}
if ($Subnets.Count -lt 2) {
  throw "At least two subnets are required for ALB."
}
$Subnets = $Subnets[0..1]

$AlbSgId = AwsTry @("ec2", "describe-security-groups", "--filters", "Name=vpc-id,Values=$VpcId", "Name=group-name,Values=$AlbSgName", "--region", $Region, "--query", "SecurityGroups[0].GroupId", "--output", "text")
if (-not $AlbSgId -or $AlbSgId -eq "None") {
  $AlbSgId = AwsText @("ec2", "create-security-group", "--group-name", $AlbSgName, "--description", "ALB SG for $ProjectName", "--vpc-id", $VpcId, "--region", $Region, "--query", "GroupId", "--output", "text")
}
$null = AwsTry @("ec2", "authorize-security-group-ingress", "--group-id", $AlbSgId, "--protocol", "tcp", "--port", "80", "--cidr", "0.0.0.0/0", "--region", $Region)

$EcsSgId = AwsTry @("ec2", "describe-security-groups", "--filters", "Name=vpc-id,Values=$VpcId", "Name=group-name,Values=$EcsSgName", "--region", $Region, "--query", "SecurityGroups[0].GroupId", "--output", "text")
if (-not $EcsSgId -or $EcsSgId -eq "None") {
  $EcsSgId = AwsText @("ec2", "create-security-group", "--group-name", $EcsSgName, "--description", "ECS SG for $ProjectName", "--vpc-id", $VpcId, "--region", $Region, "--query", "GroupId", "--output", "text")
}
$null = AwsTry @(
  "ec2", "authorize-security-group-ingress",
  "--group-id", $EcsSgId,
  "--ip-permissions", "IpProtocol=tcp,FromPort=8000,ToPort=8000,UserIdGroupPairs=[{GroupId=$AlbSgId}]",
  "--region", $Region
)

$AlbArn = AwsTry @("elbv2", "describe-load-balancers", "--names", $AlbName, "--region", $Region, "--query", "LoadBalancers[0].LoadBalancerArn", "--output", "text")
if (-not $AlbArn -or $AlbArn -eq "None") {
  $args = @("elbv2", "create-load-balancer", "--name", $AlbName, "--type", "application", "--scheme", "internet-facing", "--security-groups", $AlbSgId, "--subnets")
  $args += $Subnets
  $args += @("--region", $Region, "--query", "LoadBalancers[0].LoadBalancerArn", "--output", "text")
  $AlbArn = AwsText -AwsArgs $args
}

AwsText @("elbv2", "wait", "load-balancer-available", "--load-balancer-arns", $AlbArn, "--region", $Region) | Out-Null
$AlbDns = AwsText @("elbv2", "describe-load-balancers", "--load-balancer-arns", $AlbArn, "--region", $Region, "--query", "LoadBalancers[0].DNSName", "--output", "text")

$PresentationTg = Ensure-TargetGroup -Name "$ProjectName-pre-tg" -VpcId $VpcId -HealthPath "/health"
$WorkflowTg = Ensure-TargetGroup -Name "$ProjectName-wf-tg" -VpcId $VpcId -HealthPath "/health"
$DataTg = Ensure-TargetGroup -Name "$ProjectName-data-tg" -VpcId $VpcId -HealthPath "/health"

$ListenerArn = AwsTry @("elbv2", "describe-listeners", "--load-balancer-arn", $AlbArn, "--region", $Region, "--query", "Listeners[?Port==`80`].ListenerArn | [0]", "--output", "text")
if (-not $ListenerArn -or $ListenerArn -eq "None") {
  $ListenerArn = AwsText @(
    "elbv2", "create-listener",
    "--load-balancer-arn", $AlbArn,
    "--protocol", "HTTP",
    "--port", "80",
    "--default-actions", "Type=forward,TargetGroupArn=$PresentationTg",
    "--region", $Region,
    "--query", "Listeners[0].ListenerArn",
    "--output", "text"
  )
}

Ensure-ListenerRule -ListenerArn $ListenerArn -Priority "10" -PathPattern "/api/workflow*" -TargetGroupArn $WorkflowTg
Ensure-ListenerRule -ListenerArn $ListenerArn -Priority "20" -PathPattern "/api/data*" -TargetGroupArn $DataTg

Write-Host "== ECS cluster/services =="
$clusterStatus = AwsTry @("ecs", "describe-clusters", "--clusters", $ClusterName, "--region", $Region, "--query", "clusters[0].status", "--output", "text")
if (-not $clusterStatus -or $clusterStatus -eq "None") {
  AwsText @("ecs", "create-cluster", "--cluster-name", $ClusterName, "--region", $Region) | Out-Null
}

Ensure-LogGroup -LogGroupName "/ecs/$ProjectName/presentation"
Ensure-LogGroup -LogGroupName "/ecs/$ProjectName/workflow"
Ensure-LogGroup -LogGroupName "/ecs/$ProjectName/data"

function Register-TaskDefinition {
  param(
    [string]$Family,
    [string]$ContainerName,
    [string]$Image,
    [hashtable]$Environment,
    [string]$LogGroup
  )
  $envItems = @()
  foreach ($k in $Environment.Keys) {
    $envItems += @{ name = $k; value = [string]$Environment[$k] }
  }
  $containerObj = @{
    name = $ContainerName
    image = $Image
    essential = $true
    portMappings = @(@{ containerPort = 8000; hostPort = 8000; protocol = "tcp" })
    environment = $envItems
    logConfiguration = @{
      logDriver = "awslogs"
      options = @{
        "awslogs-group" = $LogGroup
        "awslogs-region" = $Region
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }
  $container = ConvertTo-Json -InputObject @($containerObj) -Compress -Depth 10
  $containerFile = Join-Path $OutDir "$Family-container-definitions.json"
  [System.IO.File]::WriteAllText($containerFile, $container, [System.Text.Encoding]::ASCII)

  return AwsText @(
    "ecs", "register-task-definition",
    "--family", $Family,
    "--network-mode", "awsvpc",
    "--requires-compatibilities", "FARGATE",
    "--cpu", "256",
    "--memory", "512",
    "--execution-role-arn", $EcsExecRoleArn,
    "--task-role-arn", $EcsTaskRoleArn,
    "--container-definitions", "file://$containerFile",
    "--region", $Region,
    "--query", "taskDefinition.taskDefinitionArn",
    "--output", "text"
  )
}

$PresentationImage = "${EcrRegistry}/${PresentationRepo}:latest"
$WorkflowImage = "${EcrRegistry}/${WorkflowRepo}:latest"
$DataImage = "${EcrRegistry}/${DataRepo}:latest"

$PresentationTaskArn = Register-TaskDefinition `
  -Family "$ProjectName-presentation-task" `
  -ContainerName "presentation" `
  -Image $PresentationImage `
  -Environment @{
    WORKFLOW_SERVICE_URL = "http://$AlbDns/api/workflow"
    DATA_SERVICE_URL = "http://$AlbDns/api/data"
  } `
  -LogGroup "/ecs/$ProjectName/presentation"

$WorkflowTaskArn = Register-TaskDefinition `
  -Family "$ProjectName-workflow-task" `
  -ContainerName "workflow" `
  -Image $WorkflowImage `
  -Environment @{
    AWS_REGION = $Region
    ENABLE_SQS = "true"
    DATA_SERVICE_URL = "http://$AlbDns/api/data"
    SUBMISSION_QUEUE_URL = $SubmissionQueueUrl
  } `
  -LogGroup "/ecs/$ProjectName/workflow"

$DataTaskArn = Register-TaskDefinition `
  -Family "$ProjectName-data-task" `
  -ContainerName "data" `
  -Image $DataImage `
  -Environment @{
    AWS_REGION = $Region
    DDB_TABLE = $TableName
  } `
  -LogGroup "/ecs/$ProjectName/data"

$SubnetCsv = ($Subnets -join ",")
$NetworkConfig = "awsvpcConfiguration={subnets=[$SubnetCsv],securityGroups=[$EcsSgId],assignPublicIp=ENABLED}"

function Upsert-EcsService {
  param(
    [string]$ServiceName,
    [string]$TaskDefinitionArn,
    [string]$ContainerName,
    [string]$TargetGroupArn
  )

  $status = AwsTry @("ecs", "describe-services", "--cluster", $ClusterName, "--services", $ServiceName, "--region", $Region, "--query", "services[0].status", "--output", "text")
  if (-not $status -or $status -eq "None" -or $status -eq "INACTIVE") {
    AwsText @(
      "ecs", "create-service",
      "--cluster", $ClusterName,
      "--service-name", $ServiceName,
      "--task-definition", $TaskDefinitionArn,
      "--desired-count", "1",
      "--launch-type", "FARGATE",
      "--network-configuration", $NetworkConfig,
      "--load-balancers", "targetGroupArn=$TargetGroupArn,containerName=$ContainerName,containerPort=8000",
      "--region", $Region
    ) | Out-Null
  } else {
    AwsText @(
      "ecs", "update-service",
      "--cluster", $ClusterName,
      "--service", $ServiceName,
      "--task-definition", $TaskDefinitionArn,
      "--desired-count", "1",
      "--region", $Region
    ) | Out-Null
  }
}

Upsert-EcsService -ServiceName "$ProjectName-presentation-svc" -TaskDefinitionArn $PresentationTaskArn -ContainerName "presentation" -TargetGroupArn $PresentationTg
Upsert-EcsService -ServiceName "$ProjectName-workflow-svc" -TaskDefinitionArn $WorkflowTaskArn -ContainerName "workflow" -TargetGroupArn $WorkflowTg
Upsert-EcsService -ServiceName "$ProjectName-data-svc" -TaskDefinitionArn $DataTaskArn -ContainerName "data" -TargetGroupArn $DataTg

AwsText @("ecs", "wait", "services-stable", "--cluster", $ClusterName, "--services", "$ProjectName-presentation-svc", "$ProjectName-workflow-svc", "$ProjectName-data-svc", "--region", $Region) | Out-Null

Write-Host ""
Write-Host "Deployment finished."
Write-Host "ALB URL: http://$AlbDns"
Write-Host ""
Write-Host "Try:"
Write-Host "1) Open home page"
Write-Host "2) Submit a sample event"
Write-Host "3) Open /result/{submission_id} and wait for status update"
