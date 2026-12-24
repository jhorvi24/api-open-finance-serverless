"""Evaluates a consent request against simulated risk rules."""

import json
import logging

logger = logging.getLogger()
logger.setLevel(logging.INFO)

SUPPORTED_INSTITUTIONS = frozenset({"bank_a", "bank_b", "bank_c"})
BLOCKED_USER_PREFIX = "blocked_"
APPROVAL_THRESHOLD = 60

BASE_SCORE = 10
SCORE_PER_PERMISSION = 10
SCORE_TRANSACTIONS_READ = 20
SCORE_BLOCKED_USER = 100
SCORE_UNSUPPORTED_INSTITUTION = 100


def handler(event: dict, context) -> dict:
    user_id = event["user_id"]
    institution_id = event["institution_id"]
    permissions = event["permissions"]

    score = BASE_SCORE + SCORE_PER_PERMISSION * len(permissions)
    reasons: list[str] = []

    if "TRANSACTIONS_READ" in permissions:
        score += SCORE_TRANSACTIONS_READ
        reasons.append("transactions access requested")

    if institution_id not in SUPPORTED_INSTITUTIONS:
        score += SCORE_UNSUPPORTED_INSTITUTION
        reasons.append("unsupported institution")

    if user_id.startswith(BLOCKED_USER_PREFIX):
        score += SCORE_BLOCKED_USER
        reasons.append("user is blocked")

    decision = "APPROVED" if score < APPROVAL_THRESHOLD else "REJECTED"

    logger.info(
        json.dumps(
            {
                "event": "risk_evaluated",
                "consent_id": event.get("consent_id"),
                "score": score,
                "decision": decision,
            }
        )
    )

    return {"decision": decision, "score": score, "reasons": reasons}
