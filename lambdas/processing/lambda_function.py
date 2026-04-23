import json
import os
from datetime import datetime

import boto3

AWS_REGION = os.getenv("AWS_REGION", "ap-northeast-1")
DDB_TABLE = os.getenv("DDB_TABLE", "campus-buzz-submissions")
RESULT_QUEUE_URL = os.getenv("RESULT_QUEUE_URL", "")

dynamodb = boto3.resource("dynamodb", region_name=AWS_REGION)
table = dynamodb.Table(DDB_TABLE)
sqs = boto3.client("sqs", region_name=AWS_REGION)

REQUIRED_FIELDS = ["event_title", "description", "location", "date", "organiser_name"]

OPPORTUNITY_KW = ["career", "internship", "recruitment"]
ACADEMIC_KW = ["workshop", "seminar", "lecture"]
SOCIAL_KW = ["club", "society", "social"]


def has_missing_required_fields(item: dict) -> bool:
    for field in REQUIRED_FIELDS:
        value = str(item.get(field, "")).strip()
        if not value:
            return True
    return False


def is_valid_date_yyyy_mm_dd(text: str) -> bool:
    try:
        datetime.strptime(text, "%Y-%m-%d")
        return True
    except Exception:
        return False


def assign_category(text: str) -> str:
    lower_text = text.lower()
    if any(k in lower_text for k in OPPORTUNITY_KW):
        return "OPPORTUNITY"
    if any(k in lower_text for k in ACADEMIC_KW):
        return "ACADEMIC"
    if any(k in lower_text for k in SOCIAL_KW):
        return "SOCIAL"
    return "GENERAL"


def priority_for(category: str) -> str:
    if category == "OPPORTUNITY":
        return "HIGH"
    if category == "ACADEMIC":
        return "MEDIUM"
    return "NORMAL"


def compute_result(item: dict) -> dict:
    if has_missing_required_fields(item):
        return {
            "status": "INCOMPLETE",
            "category": "GENERAL",
            "priority": "NORMAL",
            "note": "Required field(s) missing.",
        }

    text_for_category = f"{item.get('event_title', '')} {item.get('description', '')}"
    category = assign_category(text_for_category)
    priority = priority_for(category)

    date_value = str(item.get("date", ""))
    description = str(item.get("description", ""))
    invalid_date = not is_valid_date_yyyy_mm_dd(date_value)
    short_desc = len(description) < 40

    if invalid_date or short_desc:
        reasons = []
        if invalid_date:
            reasons.append("date format must be YYYY-MM-DD")
        if short_desc:
            reasons.append("description must be at least 40 chars")
        return {
            "status": "NEEDS REVISION",
            "category": category,
            "priority": priority,
            "note": "; ".join(reasons),
        }

    return {
        "status": "APPROVED",
        "category": category,
        "priority": priority,
        "note": "Submission passes required checks.",
    }


def lambda_handler(event, context):
    if not RESULT_QUEUE_URL:
        raise RuntimeError("RESULT_QUEUE_URL is not configured")

    processed = 0
    for record in event.get("Records", []):
        body = json.loads(record.get("body", "{}"))
        submission_id = body.get("submission_id")
        if not submission_id:
            continue

        ddb_res = table.get_item(Key={"submission_id": submission_id})
        item = ddb_res.get("Item")
        if not item:
            continue

        result = compute_result(item)
        sqs.send_message(
            QueueUrl=RESULT_QUEUE_URL,
            MessageBody=json.dumps({"submission_id": submission_id, **result}),
        )
        processed += 1

    return {"processed": processed}

