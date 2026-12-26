"""Simulates fetching accounts, balances and transactions from a financial institution."""

import hashlib
import json
import logging
from datetime import datetime, timedelta, timezone

logger = logging.getLogger()
logger.setLevel(logging.INFO)

SUPPORTED_INSTITUTIONS = frozenset({"bank_a", "bank_b", "bank_c"})
UNAVAILABLE_INSTITUTIONS = frozenset({"bank_c"})
ACCOUNT_TYPES = ("CHECKING", "SAVINGS")
TRANSACTIONS_PER_ACCOUNT = 2


class InstitutionUnavailableError(Exception):
    """The institution is temporarily unreachable. Safe to retry."""


class UnsupportedInstitutionError(Exception):
    """The institution is not integrated. Retrying will not help."""


def _seed(*parts: str) -> int:
    digest = hashlib.sha256(":".join(parts).encode()).hexdigest()
    return int(digest[:12], 16)


def _build_accounts(user_id: str, institution_id: str, with_balances: bool) -> list[dict]:
    accounts = []
    for index, account_type in enumerate(ACCOUNT_TYPES, start=1):
        seed = _seed(user_id, institution_id, account_type)
        account = {
            "account_id": f"{institution_id}-{index:03d}",
            "type": account_type,
        }
        if with_balances:
            account["balance"] = seed % 5_000_000
            account["currency"] = "COP"
        accounts.append(account)
    return accounts


def _build_transactions(user_id: str, accounts: list[dict]) -> list[dict]:
    today = datetime.now(timezone.utc).date()
    transactions = []
    for account in accounts:
        for offset in range(1, TRANSACTIONS_PER_ACCOUNT + 1):
            seed = _seed(user_id, account["account_id"], str(offset))
            transactions.append(
                {
                    "account_id": account["account_id"],
                    "date": (today - timedelta(days=offset)).isoformat(),
                    "amount": -(seed % 200_000),
                    "currency": "COP",
                }
            )
    return transactions


def handler(event: dict, context) -> dict:
    user_id = event["user_id"]
    institution_id = event["institution_id"]
    permissions = set(event["permissions"])

    if institution_id not in SUPPORTED_INSTITUTIONS:
        raise UnsupportedInstitutionError(institution_id)
    if institution_id in UNAVAILABLE_INSTITUTIONS:
        raise InstitutionUnavailableError(f"{institution_id} is not responding")

    result = {
        "institution_id": institution_id,
        "consent_id": event["consent_id"],
        "status": "OK",
    }

    if "ACCOUNTS_READ" in permissions:
        accounts = _build_accounts(
            user_id, institution_id, with_balances="BALANCES_READ" in permissions
        )
        result["accounts"] = accounts
        if "TRANSACTIONS_READ" in permissions:
            result["transactions"] = _build_transactions(user_id, accounts)

    logger.info(
        json.dumps(
            {
                "event": "institution_data_fetched",
                "institution_id": institution_id,
                "consent_id": event["consent_id"],
            }
        )
    )
    return result
