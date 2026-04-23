import json
import os
from datetime import datetime, timezone

import boto3

AWS_REGION = os.getenv("AWS_REGION", "ap-northeast-1")
DDB_TABLE = os.getenv("DDB_TABLE", "campus-buzz-submissions")

dynamodb = boto3.resource("dynamodb", region_name=AWS_REGION)
table = dynamodb.Table(DDB_TABLE)


def lambda_handler(event, context):
    updated = 0
    now = datetime.now(timezone.utc).isoformat()

    for record in event.get("Records", []):
        body = json.loads(record.get("body", "{}"))
        submission_id = body.get("submission_id")
        if not submission_id:
            continue

        table.update_item(
            Key={"submission_id": submission_id},
            UpdateExpression=(
                "SET #s = :s, category = :c, priority = :p, note = :n, "
                "updated_at = :u, processed_at = :u"
            ),
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":s": body.get("status", "NEEDS REVISION"),
                ":c": body.get("category", "GENERAL"),
                ":p": body.get("priority", "NORMAL"),
                ":n": body.get("note", ""),
                ":u": now,
            },
        )
        updated += 1

    return {"updated": updated}

