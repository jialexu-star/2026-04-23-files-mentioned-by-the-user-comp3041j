import os
import uuid
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI(title="Data Service")

AWS_REGION = os.getenv("AWS_REGION", "ap-northeast-1")
DDB_TABLE = os.getenv("DDB_TABLE", "campus-buzz-submissions")
DDB_ENDPOINT_URL = os.getenv("DDB_ENDPOINT_URL", "")
AUTO_CREATE_TABLE = os.getenv("AUTO_CREATE_TABLE", "false").lower() == "true"

dynamodb_kwargs = {"region_name": AWS_REGION}
if DDB_ENDPOINT_URL:
    dynamodb_kwargs["endpoint_url"] = DDB_ENDPOINT_URL

dynamodb = boto3.resource("dynamodb", **dynamodb_kwargs)
table = dynamodb.Table(DDB_TABLE)


class Submission(BaseModel):
    event_title: str = ""
    description: str = ""
    location: str = ""
    date: str = ""
    organiser_name: str = ""


@app.get("/health")
def health():
    return {"ok": True, "service": "data"}


@app.on_event("startup")
def startup_check_table():
    try:
        table.load()
    except ClientError as exc:
        error_code = exc.response.get("Error", {}).get("Code")
        if error_code != "ResourceNotFoundException" or not AUTO_CREATE_TABLE:
            raise
        dynamodb.create_table(
            TableName=DDB_TABLE,
            KeySchema=[{"AttributeName": "submission_id", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "submission_id", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        table.wait_until_exists()


@app.post("/api/data/records")
def create_record(payload: Submission):
    now = datetime.now(timezone.utc).isoformat()
    submission_id = str(uuid.uuid4())

    item = {
        "submission_id": submission_id,
        "event_title": payload.event_title,
        "description": payload.description,
        "location": payload.location,
        "date": payload.date,
        "organiser_name": payload.organiser_name,
        "status": "PENDING",
        "category": "GENERAL",
        "priority": "NORMAL",
        "note": "Submission stored, waiting for background processing.",
        "created_at": now,
        "updated_at": now,
    }
    table.put_item(Item=item)
    return {"submission_id": submission_id}


@app.get("/api/data/records/{submission_id}")
def get_record(submission_id: str):
    res = table.get_item(Key={"submission_id": submission_id})
    item = res.get("Item")
    if not item:
        raise HTTPException(status_code=404, detail="Submission not found")
    return item
