"""Creates a consent record in PENDING status."""

import json
import logging
import os
import uuid
from datetime import datetime, timedelta, timezone

import boto3
from botocore.exceptions import ClientError

logger = logging.getLogger()
logger.setLevel(logging.INFO)

ALLOWED_PERMISSIONS = frozenset(
    {"ACCOUNTS_READ", "BALANCES_READ", "TRANSACTIONS_READ"}
)
MIN_EXPIRATION_DAYS = 1
MAX_EXPIRATION_DAYS = 365

_table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


class ValidationError(Exception):
    """Raised when the input event is not a valid consent request."""


def _validate(event: dict) -> tuple[str, str, list[str], int]:
    user_id = event.get("user_id")
    institution_id = event.get("institution_id")
    permissions = event.get("permissions")
    expiration_days = event.get("expiration_days", 90)

    if not isinstance(user_id, str) or not user_id.strip():
        raise ValidationError("user_id is required")
    if not isinstance(institution_id, str) or not institution_id.strip():
        raise ValidationError("institution_id is required")
    if not isinstance(permissions, list) or not permissions:
        raise ValidationError("permissions must be a non-empty list")
    unknown = set(permissions) - ALLOWED_PERMISSIONS
    if unknown:
        raise ValidationError(f"unsupported permissions: {sorted(unknown)}")
    if (
        isinstance(expiration_days, bool)
        or not isinstance(expiration_days, int)
        or not MIN_EXPIRATION_DAYS <= expiration_days <= MAX_EXPIRATION_DAYS
    ):
        raise ValidationError(
            f"expiration_days must be an integer between "
            f"{MIN_EXPIRATION_DAYS} and {MAX_EXPIRATION_DAYS}"
        )

    return user_id.strip(), institution_id.strip(), sorted(set(permissions)), expiration_days


def handler(event: dict, context) -> dict:
    user_id, institution_id, permissions, expiration_days = _validate(event)

    now = datetime.now(timezone.utc)
    expires_at = now + timedelta(days=expiration_days)
    consent_id = event.get("consent_id") or f"cns_{uuid.uuid4().hex}"

    item = {
        "consent_id": consent_id,
        "user_id": user_id,
        "institution_id": institution_id,
        "permissions": permissions,
        "status": "PENDING",
        "created_at": now.isoformat(),
        "expires_at": expires_at.isoformat(),
        "expires_at_epoch": int(expires_at.timestamp()),
    }

    try:
        _table.put_item(
            Item=item,
            ConditionExpression="attribute_not_exists(consent_id)",
        )
    except ClientError:
        logger.exception("Failed to persist consent")
        raise

    logger.info(json.dumps({"event": "consent_created", "consent_id": consent_id}))

    return {
        "consent_id": consent_id,
        "status": item["status"],
        "created_at": item["created_at"],
        "expires_at": item["expires_at"],
    }
