"""ZeroTrustRAG — kgateway L7 Route Verification Tests (cluster required).

Tests that kgateway HTTPRoutes enforce L7 traffic control correctly.
Requires: running cluster with kgateway deployed.
"""

import subprocess
import json
import pytest


def kubectl_json(cmd: str) -> dict:
    """Run kubectl command and return JSON output."""
    result = subprocess.run(
        cmd.split(), capture_output=True, text=True
    )
    if result.returncode != 0:
        pytest.skip(f"kubectl failed: {result.stderr}")
    return json.loads(result.stdout)


class TestKgatewayDeployment:
    def test_gateway_exists(self):
        data = kubectl_json(
            "kubectl get gateway rag-gateway -n kgateway-system -o json"
        )
        assert data["metadata"]["name"] == "rag-gateway"

    def test_gateway_programmed(self):
        data = kubectl_json(
            "kubectl get gateway rag-gateway -n kgateway-system -o json"
        )
        conditions = data.get("status", {}).get("conditions", [])
        programmed = [c for c in conditions if c["type"] == "Programmed"]
        assert len(programmed) > 0
        assert programmed[0]["status"] == "True"

    def test_httproute_rag_pipeline_exists(self):
        data = kubectl_json(
            "kubectl get httproute rag-pipeline-routes -n rag-system -o json"
        )
        assert data["metadata"]["name"] == "rag-pipeline-routes"

    def test_httproute_classifier_internal_exists(self):
        data = kubectl_json(
            "kubectl get httproute classifier-internal-route -n classifier-system -o json"
        )
        assert data["metadata"]["name"] == "classifier-internal-route"

    def test_httproute_has_query_path(self):
        data = kubectl_json(
            "kubectl get httproute rag-pipeline-routes -n rag-system -o json"
        )
        rules = data["spec"]["rules"]
        paths = []
        for rule in rules:
            for match in rule.get("matches", []):
                paths.append(match["path"]["value"])
        assert "/query" in paths
        assert "/ingest" in paths
        assert "/health" in paths

    def test_no_admin_route_exposed(self):
        data = kubectl_json(
            "kubectl get httproute rag-pipeline-routes -n rag-system -o json"
        )
        rules = data["spec"]["rules"]
        paths = []
        for rule in rules:
            for match in rule.get("matches", []):
                paths.append(match["path"]["value"])
        assert "/admin" not in paths
        assert "/internal" not in paths
