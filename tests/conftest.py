"""ZeroTrustRAG Test Suite — Shared fixtures."""

import os
import pytest


# Service URLs (for integration tests requiring a running cluster)
@pytest.fixture
def rag_url():
    return os.getenv("RAG_URL", "http://localhost:9101")


@pytest.fixture
def classifier_url():
    return os.getenv("CLASSIFIER_URL", "http://localhost:9102")


@pytest.fixture
def attacker_url():
    return os.getenv("ATTACKER_URL", "http://localhost:9103")


@pytest.fixture
def opa_url():
    return os.getenv("OPA_URL", "http://localhost:9104")


@pytest.fixture
def http_client():
    import httpx
    with httpx.Client(timeout=10.0) as client:
        yield client
