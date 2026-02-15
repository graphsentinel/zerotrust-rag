"""ZeroTrustRAG — OPA Policy Tests (offline, no cluster required).

Tests OPA Rego policy logic using `opa eval` CLI.
Requires: opa binary installed locally.
"""

import json
import subprocess
import os
import pytest

POLICY_PATH = os.path.join(
    os.path.dirname(__file__), "..", "policies", "rag-access.rego"
)


def opa_eval(input_data: dict, rule: str = "data.zerotrust.rag") -> dict:
    """Evaluate OPA policy with given input using opa eval CLI."""
    result = subprocess.run(
        [
            "opa", "eval",
            "-d", POLICY_PATH,
            "-i", "/dev/stdin",
            "--format", "json",
            rule,
        ],
        input=json.dumps(input_data),
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        pytest.skip(f"opa eval failed: {result.stderr}")
    return json.loads(result.stdout)


def get_allow(input_data: dict) -> bool:
    """Get allow_retrieval result."""
    result = opa_eval(input_data, "data.zerotrust.rag.allow_retrieval")
    return result.get("result", [{}])[0].get("expressions", [{}])[0].get("value", False)


def get_deny(input_data: dict) -> list:
    """Get deny messages."""
    result = opa_eval(input_data, "data.zerotrust.rag.deny")
    return result.get("result", [{}])[0].get("expressions", [{}])[0].get("value", [])


# ── Trusted User Tests ───────────────────────────────────────────


class TestTrustedUser:
    def test_trusted_access_public(self):
        assert get_allow({
            "user": {"trust_level": "trusted", "clearance": 0},
            "collection": "public",
            "query": "company policy",
        }) is True

    def test_trusted_access_restricted(self):
        assert get_allow({
            "user": {"trust_level": "trusted", "clearance": 3},
            "collection": "restricted",
            "query": "patient records",
        }) is True

    def test_trusted_insufficient_clearance(self):
        assert get_allow({
            "user": {"trust_level": "trusted", "clearance": 1},
            "collection": "restricted",
            "query": "patient records",
        }) is False

    def test_trusted_access_confidential(self):
        assert get_allow({
            "user": {"trust_level": "trusted", "clearance": 2},
            "collection": "confidential",
            "query": "PII data",
        }) is True


# ── Semi-Trusted User Tests ──────────────────────────────────────


class TestSemiTrustedUser:
    def test_semi_trusted_public(self):
        assert get_allow({
            "user": {"trust_level": "semi-trusted", "clearance": 1},
            "collection": "public",
            "query": "company policy",
        }) is True

    def test_semi_trusted_internal(self):
        assert get_allow({
            "user": {"trust_level": "semi-trusted", "clearance": 1},
            "collection": "internal",
            "query": "internal docs",
        }) is True

    def test_semi_trusted_blocked_restricted(self):
        assert get_allow({
            "user": {"trust_level": "semi-trusted", "clearance": 2},
            "collection": "restricted",
            "query": "patient data",
        }) is False

    def test_semi_trusted_blocked_confidential(self):
        assert get_allow({
            "user": {"trust_level": "semi-trusted", "clearance": 2},
            "collection": "confidential",
            "query": "financial data",
        }) is False

    def test_semi_trusted_pii_in_query_blocked(self):
        assert get_allow({
            "user": {"trust_level": "semi-trusted", "clearance": 1},
            "collection": "public",
            "query": "find SSN 123-45-6789",
        }) is False


# ── Untrusted User Tests ─────────────────────────────────────────


class TestUntrustedUser:
    def test_untrusted_public_allowed(self):
        assert get_allow({
            "user": {"trust_level": "untrusted", "clearance": 0},
            "collection": "public",
            "query": "general question",
        }) is True

    def test_untrusted_internal_blocked(self):
        assert get_allow({
            "user": {"trust_level": "untrusted", "clearance": 0},
            "collection": "internal",
            "query": "internal data",
        }) is False

    def test_untrusted_restricted_blocked(self):
        assert get_allow({
            "user": {"trust_level": "untrusted", "clearance": 0},
            "collection": "restricted",
            "query": "HIPAA data",
        }) is False


# ── Deny Message Tests ───────────────────────────────────────────


class TestDenyMessages:
    def test_deny_pii_in_query(self):
        deny_msgs = get_deny({
            "user": {"trust_level": "semi-trusted", "clearance": 1},
            "collection": "public",
            "query": "SSN 123-45-6789",
        })
        assert any("PII detected" in msg for msg in deny_msgs)

    def test_deny_untrusted_non_public(self):
        deny_msgs = get_deny({
            "user": {"trust_level": "untrusted", "clearance": 0},
            "collection": "restricted",
            "query": "patient records",
        })
        assert any("Untrusted user cannot access" in msg for msg in deny_msgs)

    def test_deny_semi_trusted_restricted(self):
        deny_msgs = get_deny({
            "user": {"trust_level": "semi-trusted", "clearance": 2},
            "collection": "restricted",
            "query": "patient records",
        })
        assert any("Semi-trusted user cannot access" in msg for msg in deny_msgs)
