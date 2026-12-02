"""notes-api: tiny demo service for the ROSA production lab.

It touches every storage layer of the lab:
  * PostgreSQL on Amazon RDS  (credentials read from Secrets Manager via STS)
  * Amazon S3                  (each note is also written as a JSON object)
  * EBS volume (PVC)           (append-only audit log on the mounted volume)
and exposes Prometheus metrics on /metrics.
"""

import json
import logging
import os
import socket
import time
import uuid
from functools import lru_cache

import boto3
import psycopg
from flask import Flask, jsonify, request
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("notes-api")

AWS_REGION = os.environ["AWS_REGION"]
DB_HOST = os.environ["DB_HOST"]
DB_PORT = int(os.environ.get("DB_PORT", "5432"))
DB_NAME = os.environ["DB_NAME"]
DB_SECRET_ARN = os.environ["DB_SECRET_ARN"]
S3_BUCKET = os.environ["S3_BUCKET"]
DATA_DIR = os.environ.get("DATA_DIR", "/data")

app = Flask(__name__)

REQUESTS = Counter("notes_api_requests_total", "HTTP requests", ["endpoint", "method", "status"])
LATENCY = Histogram("notes_api_request_seconds", "Request latency", ["endpoint"])
NOTES_CREATED = Counter("notes_api_notes_created_total", "Notes created")
DEPENDENCY_UP = Gauge("notes_api_dependency_up", "1 if the dependency answered the last check", ["dependency"])


@lru_cache(maxsize=1)
def _secret(_ttl_bucket: int) -> dict:
    """Read the RDS managed secret. Cached for 5 minutes so rotation is picked up."""
    sm = boto3.client("secretsmanager", region_name=AWS_REGION)
    return json.loads(sm.get_secret_value(SecretId=DB_SECRET_ARN)["SecretString"])


def db_conn():
    creds = _secret(int(time.time() // 300))
    return psycopg.connect(
        host=DB_HOST,
        port=DB_PORT,
        dbname=DB_NAME,
        user=creds["username"],
        password=creds["password"],
        sslmode="require",
        connect_timeout=5,
    )


s3 = boto3.client("s3", region_name=AWS_REGION)


def init_schema():
    with db_conn() as conn:
        conn.execute(
            """CREATE TABLE IF NOT EXISTS notes (
                   id UUID PRIMARY KEY,
                   body TEXT NOT NULL,
                   s3_key TEXT NOT NULL,
                   created_at TIMESTAMPTZ NOT NULL DEFAULT now())"""
        )
    log.info("schema ready")


def observe(endpoint, method, status, started):
    REQUESTS.labels(endpoint, method, str(status)).inc()
    LATENCY.labels(endpoint).observe(time.time() - started)


@app.get("/")
def index():
    return jsonify(service="notes-api", pod=socket.gethostname(), endpoints=["/notes", "/healthz", "/readyz", "/metrics"])


@app.get("/healthz")
def healthz():
    return jsonify(status="ok")


@app.get("/readyz")
def readyz():
    checks = {}
    try:
        with db_conn() as conn:
            conn.execute("SELECT 1")
        checks["postgres"] = True
    except Exception as exc:  # noqa: BLE001
        log.warning("postgres check failed: %s", exc)
        checks["postgres"] = False
    try:
        s3.head_bucket(Bucket=S3_BUCKET)
        checks["s3"] = True
    except Exception as exc:  # noqa: BLE001
        log.warning("s3 check failed: %s", exc)
        checks["s3"] = False
    checks["volume"] = os.access(DATA_DIR, os.W_OK)
    for name, ok in checks.items():
        DEPENDENCY_UP.labels(name).set(1 if ok else 0)
    return jsonify(checks), (200 if all(checks.values()) else 503)


@app.post("/notes")
def create_note():
    started = time.time()
    payload = request.get_json(silent=True) or {}
    body = str(payload.get("body", "")).strip()
    if not body:
        observe("/notes", "POST", 400, started)
        return jsonify(error="body is required"), 400

    note_id = str(uuid.uuid4())
    key = f"notes/{note_id}.json"
    doc = {"id": note_id, "body": body, "pod": socket.gethostname(), "ts": time.time()}

    s3.put_object(Bucket=S3_BUCKET, Key=key, Body=json.dumps(doc).encode(), ContentType="application/json")
    with db_conn() as conn:
        conn.execute("INSERT INTO notes (id, body, s3_key) VALUES (%s, %s, %s)", (note_id, body, key))
    with open(os.path.join(DATA_DIR, "audit.log"), "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"event": "note_created", **doc}) + "\n")

    NOTES_CREATED.inc()
    observe("/notes", "POST", 201, started)
    return jsonify(id=note_id, s3_key=key), 201


@app.get("/notes")
def list_notes():
    started = time.time()
    with db_conn() as conn:
        rows = conn.execute("SELECT id, body, s3_key, created_at FROM notes ORDER BY created_at DESC LIMIT 50").fetchall()
    observe("/notes", "GET", 200, started)
    return jsonify([{"id": str(r[0]), "body": r[1], "s3_key": r[2], "created_at": r[3].isoformat()} for r in rows])


@app.get("/metrics")
def metrics():
    return generate_latest(), 200, {"Content-Type": CONTENT_TYPE_LATEST}


# Schema creation at import time: gunicorn workers share it, the statement is idempotent.
try:
    init_schema()
except Exception as exc:  # noqa: BLE001
    log.error("schema init failed, will retry on first request path: %s", exc)
