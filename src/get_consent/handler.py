"""Returns a consent by id for the HTTP API (payload format 2.0)."""

import json
import logging
import os
from decimal import Decimal

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

PUBLIC_FIELDS = (
    "consent_id",
    "user_id",
    "institution_id",
    "permissions",
    "status",
    "created_at",
    "updated_at",
    "expires_at",
    "risk_score",
    "risk_reasons",
)

_table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


def _json_default(value):
    if isinstance(value, Decimal):
        return int(value) if value == value.to_integral_value() else float(value)
    if isinstance(value, set):
        return sorted(value)
    raise TypeError(f"Unserializable type: {type(value)}")


def _response(status_code: int, body: dict) -> dict:
    return {
        "statusCode": status_code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=_json_default),
    }


def handler(event: dict, context) -> dict:
    consent_id = (event.get("pathParameters") or {}).get("consent_id")
    if not consent_id:
        return _response(400, {"message": "consent_id is required"})

    item = _table.get_item(Key={"consent_id": consent_id}).get("Item")
    if item is None:
        return _response(404, {"message": "Consent not found"})

    return _response(200, {key: item[key] for key in PUBLIC_FIELDS if key in item})
