import os
from datetime import datetime

import requests
from fastapi import FastAPI, Form, HTTPException
from fastapi.responses import HTMLResponse, RedirectResponse

app = FastAPI(title="Presentation Service")

WORKFLOW_SERVICE_URL = os.getenv("WORKFLOW_SERVICE_URL", "http://localhost:8001/api/workflow")
DATA_SERVICE_URL = os.getenv("DATA_SERVICE_URL", "http://localhost:8002/api/data")


def render_page(content: str) -> str:
    return f"""
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Campus Buzz</title>
  <style>
    :root {{
      --bg1: #fefcf8;
      --bg2: #f4f8ff;
      --ink: #1d2939;
      --brand: #0b6cff;
      --ok: #0f7b6c;
      --warn: #b54708;
      --err: #b42318;
      --card: #ffffff;
    }}
    body {{
      margin: 0;
      font-family: "Segoe UI", "Microsoft YaHei UI", sans-serif;
      color: var(--ink);
      background: radial-gradient(1200px 600px at 15% 10%, var(--bg2), var(--bg1));
      min-height: 100vh;
      padding: 20px;
    }}
    .wrap {{
      max-width: 900px;
      margin: 0 auto;
      background: var(--card);
      border: 1px solid #e4e7ec;
      border-radius: 14px;
      box-shadow: 0 12px 32px rgba(16, 24, 40, 0.06);
      padding: 24px;
    }}
    h1 {{
      margin-top: 0;
      margin-bottom: 4px;
      color: #101828;
    }}
    .sub {{
      margin-top: 0;
      margin-bottom: 16px;
      color: #475467;
    }}
    label {{
      display: block;
      font-weight: 600;
      margin-top: 12px;
      margin-bottom: 4px;
    }}
    input, textarea {{
      width: 100%;
      padding: 10px;
      border: 1px solid #d0d5dd;
      border-radius: 8px;
      font-size: 14px;
      box-sizing: border-box;
      background: #fff;
    }}
    textarea {{
      min-height: 110px;
      resize: vertical;
    }}
    .btn {{
      margin-top: 16px;
      background: var(--brand);
      color: #fff;
      border: none;
      border-radius: 8px;
      padding: 10px 14px;
      font-weight: 600;
      cursor: pointer;
    }}
    .badge {{
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 12px;
      font-weight: 700;
      letter-spacing: 0.02em;
    }}
    .APPROVED {{ background: #ecfdf3; color: var(--ok); }}
    .NEEDSREVISION {{ background: #fff4ed; color: var(--warn); }}
    .INCOMPLETE {{ background: #fef3f2; color: var(--err); }}
    .PENDING {{ background: #eff8ff; color: #175cd3; }}
    .meta {{
      line-height: 1.7;
      margin-top: 8px;
      color: #344054;
    }}
    code {{
      background: #f2f4f7;
      padding: 2px 6px;
      border-radius: 6px;
    }}
    a {{ color: var(--brand); }}
  </style>
</head>
<body>
  <div class="wrap">
    <h1>Campus Buzz</h1>
    <p class="sub">Cloud Execution Models (Containers + Serverless)</p>
    {content}
  </div>
</body>
</html>
"""


@app.get("/health")
def health():
    return {"ok": True, "service": "presentation"}


@app.get("/", response_class=HTMLResponse)
def home():
    content = """
<form method="post" action="/submit">
  <label>Event Title</label>
  <input name="event_title" placeholder="Career Fair 2026" required />

  <label>Description</label>
  <textarea name="description" placeholder="Write at least 40 chars for approval..." required></textarea>

  <label>Location</label>
  <input name="location" placeholder="Main Hall A" required />

  <label>Date (YYYY-MM-DD)</label>
  <input name="date" placeholder="2026-05-08" required />

  <label>Organiser Name</label>
  <input name="organiser_name" placeholder="Student Union" required />

  <button class="btn" type="submit">Submit Event</button>
</form>
"""
    return HTMLResponse(render_page(content))


@app.post("/submit")
def submit(
    event_title: str = Form(...),
    description: str = Form(...),
    location: str = Form(...),
    date: str = Form(...),
    organiser_name: str = Form(...),
):
    payload = {
        "event_title": event_title,
        "description": description,
        "location": location,
        "date": date,
        "organiser_name": organiser_name,
    }
    try:
        res = requests.post(f"{WORKFLOW_SERVICE_URL}/submit", json=payload, timeout=10)
        res.raise_for_status()
        submission_id = res.json()["submission_id"]
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Workflow service error: {exc}") from exc

    return RedirectResponse(url=f"/result/{submission_id}", status_code=303)


@app.get("/result/{submission_id}", response_class=HTMLResponse)
def result_page(submission_id: str):
    try:
        res = requests.get(f"{DATA_SERVICE_URL}/records/{submission_id}", timeout=10)
        res.raise_for_status()
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Data service error: {exc}") from exc

    record = res.json()
    status = str(record.get("status", "PENDING"))
    badge_class = status.replace(" ", "").upper()
    note = record.get("note", "Processing in background...")
    category = record.get("category", "GENERAL")
    priority = record.get("priority", "NORMAL")
    created_at = record.get("created_at", "")
    updated_at = record.get("updated_at", "")
    refresh_hint = ""

    if status == "PENDING":
        refresh_hint = '<meta http-equiv="refresh" content="2">'

    content = f"""
{refresh_hint}
<p><a href="/">← Submit another event</a></p>
<h2>Submission Result</h2>
<p><code>ID: {submission_id}</code></p>
<p><span class="badge {badge_class}">{status}</span></p>
<div class="meta">
  <div><b>Category:</b> {category}</div>
  <div><b>Priority:</b> {priority}</div>
  <div><b>Note:</b> {note}</div>
  <div><b>Created:</b> {created_at}</div>
  <div><b>Updated:</b> {updated_at}</div>
  <div><b>Viewed At:</b> {datetime.utcnow().isoformat()}Z</div>
</div>
"""
    return HTMLResponse(render_page(content))

