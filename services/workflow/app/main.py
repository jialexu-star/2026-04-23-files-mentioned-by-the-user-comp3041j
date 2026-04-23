import json
import os

import boto3
import requests
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI(title="Workflow Service")

AWS_REGION = os.getenv("AWS_REGION", "ap-northeast-1")
DATA_SERVICE_URL = os.getenv("DATA_SERVICE_URL", "http://localhost:8002/api/data")
SUBMISSION_QUEUE_URL = os.getenv("SUBMISSION_QUEUE_URL", "")
ENABLE_SQS = os.getenv("ENABLE_SQS", "true").lower() == "true"

sqs_client = boto3.client("sqs", region_name=AWS_REGION)


class Submission(BaseModel):
    event_title: str = ""
    description: str = ""
    location: str = ""
    date: str = ""
    organiser_name: str = ""


@app.get("/health")
def health():
    return {"ok": True, "service": "workflow"}


@app.post("/api/workflow/submit")
def submit(payload: Submission):
    if ENABLE_SQS and not SUBMISSION_QUEUE_URL:
        raise HTTPException(status_code=500, detail="SUBMISSION_QUEUE_URL is not configured")

    try:
        create_res = requests.post(
            f"{DATA_SERVICE_URL}/records",
            json=payload.model_dump(),
            timeout=10,
        )
        create_res.raise_for_status()
        submission_id = create_res.json()["submission_id"]
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Data service failure: {exc}") from exc

    if ENABLE_SQS:
        try:
            sqs_client.send_message(
                QueueUrl=SUBMISSION_QUEUE_URL,
                MessageBody=json.dumps({"submission_id": submission_id}),
            )
        except Exception as exc:
            raise HTTPException(status_code=502, detail=f"SQS failure: {exc}") from exc

    return {"submission_id": submission_id, "status": "QUEUED"}
