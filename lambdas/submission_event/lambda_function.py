import json
import os

import boto3

AWS_REGION = os.getenv("AWS_REGION", "ap-northeast-1")
PROCESSING_QUEUE_URL = os.getenv("PROCESSING_QUEUE_URL", "")
sqs = boto3.client("sqs", region_name=AWS_REGION)


def lambda_handler(event, context):
    if not PROCESSING_QUEUE_URL:
        raise RuntimeError("PROCESSING_QUEUE_URL is not configured")

    forwarded = 0
    for record in event.get("Records", []):
        body = json.loads(record.get("body", "{}"))
        submission_id = body.get("submission_id")
        if not submission_id:
            continue

        sqs.send_message(
            QueueUrl=PROCESSING_QUEUE_URL,
            MessageBody=json.dumps({"submission_id": submission_id}),
        )
        forwarded += 1

    return {"forwarded": forwarded}

