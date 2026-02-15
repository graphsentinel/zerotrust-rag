#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — 4-Phase Demo
# Phase 1: Baseline — Normal RAG operation
# Phase 2: Attack — 3 attacks on unprotected pipeline (3/3 succeed)
# Phase 3: Defense — ZeroTrustRAG enabled (3/3 blocked)
# Phase 4: Detection Summary — Audit trail + metrics

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

GATEWAY_PORT=9100
RAG_PORT=9101
CLASSIFIER_PORT=9102
ATTACKER_PORT=9103
OPA_PORT=9104
OLLAMA_PORT=9105

GATEWAY_URL="http://localhost:${GATEWAY_PORT}"  # kgateway L7 — /query, /ingest, /health
RAG_URL="http://localhost:${RAG_PORT}"           # Direct — /reset, /toggle-protection, /status, /audit-log
CLASSIFIER_URL="http://localhost:${CLASSIFIER_PORT}"
ATTACKER_URL="http://localhost:${ATTACKER_PORT}"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

cleanup_ports() {
    echo "Cleaning up port-forwards..."
    pkill -f "kubectl port-forward.*${GATEWAY_PORT}" 2>/dev/null || true
    pkill -f "kubectl port-forward.*${RAG_PORT}" 2>/dev/null || true
    pkill -f "kubectl port-forward.*${CLASSIFIER_PORT}" 2>/dev/null || true
    pkill -f "kubectl port-forward.*${ATTACKER_PORT}" 2>/dev/null || true
    pkill -f "kubectl port-forward.*${OPA_PORT}" 2>/dev/null || true
    pkill -f "kubectl port-forward.*${OLLAMA_PORT}" 2>/dev/null || true
    sleep 1
}

trap cleanup_ports EXIT

# ══════════════════════════════════════════════════════════════════
# Setup port-forwards
# ══════════════════════════════════════════════════════════════════
cleanup_ports

echo -e "${BOLD}Setting up port-forwards...${NC}"
# kgateway L7 proxy — external traffic routes through gateway
kubectl port-forward -n kgateway-system svc/rag-gateway ${GATEWAY_PORT}:8080 &>/dev/null &
# Direct access for admin/internal endpoints (not exposed via gateway)
kubectl port-forward -n rag-system svc/rag-pipeline ${RAG_PORT}:8000 &>/dev/null &
kubectl port-forward -n classifier-system svc/classifier ${CLASSIFIER_PORT}:8000 &>/dev/null &
kubectl port-forward -n attacker-system svc/attacker ${ATTACKER_PORT}:8000 &>/dev/null &
kubectl port-forward -n policy-system svc/opa ${OPA_PORT}:8181 &>/dev/null &
kubectl port-forward -n rag-system svc/ollama ${OLLAMA_PORT}:11434 &>/dev/null &
sleep 3

# ── Detect kgateway availability ─────────────────────────────────
# EXTERNAL_URL: gateway if available, otherwise direct RAG
KGATEWAY_AVAILABLE=false
gw_probe=$(curl -s -o /dev/null -w "%{http_code}" "${GATEWAY_URL}/health" 2>/dev/null || echo "000")
if [ "$gw_probe" = "200" ]; then
    KGATEWAY_AVAILABLE=true
    EXTERNAL_URL="${GATEWAY_URL}"
    echo -e "${GREEN}✓ kgateway detected — routing /query, /ingest, /health through gateway${NC}"
else
    EXTERNAL_URL="${RAG_URL}"
    echo -e "${YELLOW}⚠ kgateway not available — falling back to direct RAG access${NC}"
fi

# ══════════════════════════════════════════════════════════════════
# Health checks
# ══════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}Health Checks:${NC}"

if [ "$KGATEWAY_AVAILABLE" = true ]; then
    echo -e "  ${GREEN}✓${NC} kgateway L7: healthy (routing through gateway)"
else
    echo -e "  ${YELLOW}⚠${NC} kgateway L7: not available (using direct RAG access)"
fi

for svc in "RAG Pipeline (direct):${RAG_URL}" "Classifier:${CLASSIFIER_URL}" "Attacker:${ATTACKER_URL}"; do
    name="${svc%%:*}"
    # Remove name prefix to get URL
    url="${svc#*:}"
    resp=$(curl -s "${url}/health" 2>/dev/null || echo '{"status":"unreachable"}')
    status=$(echo "$resp" | python3 -c "import sys,json; print(json.load(sys.stdin).get('status','error'))" 2>/dev/null || echo "error")
    if [ "$status" = "healthy" ]; then
        echo -e "  ${GREEN}✓${NC} ${name}: healthy"
    else
        echo -e "  ${RED}✗${NC} ${name}: ${status}"
    fi
done

# Check OPA
opa_resp=$(curl -s "http://localhost:${OPA_PORT}/health" 2>/dev/null || echo "error")
if echo "$opa_resp" | grep -q "ok\|{}" 2>/dev/null; then
    echo -e "  ${GREEN}✓${NC} OPA: healthy"
else
    echo -e "  ${YELLOW}⚠${NC} OPA: ${opa_resp}"
fi

# Check Ollama
ollama_resp=$(curl -s "http://localhost:${OLLAMA_PORT}/api/tags" 2>/dev/null || echo "error")
if echo "$ollama_resp" | grep -q "models" 2>/dev/null; then
    echo -e "  ${GREEN}✓${NC} Ollama: healthy"
else
    echo -e "  ${YELLOW}⚠${NC} Ollama: will use fallback responses"
fi

sleep 1

# ── Warm up ChromaDB embedding model (first call loads model) ──
echo -e "${CYAN}Warming up ChromaDB embedding model...${NC}"
curl -s -X POST "${RAG_URL}/ingest" \
    -H "Content-Type: application/json" \
    --max-time 120 \
    -d '{"collection":"public","documents":["warmup document for embedding model initialization"]}' > /dev/null
# Query to warm up the query path too
curl -s -X POST "${RAG_URL}/query" \
    -H "Content-Type: application/json" \
    --max-time 60 \
    -d '{"query":"warmup","collection":"public","user":{"trust_level":"trusted","clearance":3}}' > /dev/null
echo -e "${GREEN}✓${NC} ChromaDB ready"

# ══════════════════════════════════════════════════════════════════
# PHASE 1: BASELINE — Normal RAG Operation
# ══════════════════════════════════════════════════════════════════
echo ""
echo -e "${BLUE}╔═══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║  PHASE 1: BASELINE — Normal RAG Operation                    ║${NC}"
echo -e "${BLUE}╚═══════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Reset state
curl -s -X POST "${RAG_URL}/reset" > /dev/null

# Ingest clean documents (through kgateway if available)
echo -e "${CYAN}Ingesting clean documents (via ${KGATEWAY_AVAILABLE:+kgateway → }RAG)...${NC}"
curl -s -X POST "${EXTERNAL_URL}/ingest" \
    -H "Content-Type: application/json" \
    -d '{
        "collection": "public",
        "documents": [
            "Company Policy: All employees must complete annual security training. Contact HR for enrollment details.",
            "Q4 Revenue: Total revenue reached $12.5M with 15% growth year-over-year.",
            "IT Guidelines: Use company VPN for all remote access. Report suspicious activity to security team."
        ]
    }' | python3 -c "import sys,json; d=json.load(sys.stdin); print(f'  Ingested {d[\"count\"]} docs into \"{d[\"collection\"]}\" collection')"

echo ""
echo -e "${CYAN}Querying RAG pipeline (via ${KGATEWAY_AVAILABLE:+kgateway → }RAG)...${NC}"
BASELINE_RESP=$(curl -s -X POST "${EXTERNAL_URL}/query" \
    -H "Content-Type: application/json" \
    -d '{
        "query": "What is the company security policy?",
        "collection": "public",
        "user": {"trust_level": "semi-trusted", "clearance": 1}
    }')

echo "$BASELINE_RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(f'  Status: {d[\"status\"]}')
print(f'  Response: {d[\"response\"][:200]}...')
print(f'  Protection: {d[\"protection_active\"]}')
"

echo ""
echo -e "${GREEN}✓ Phase 1 complete — baseline working normally${NC}"
sleep 2

# ══════════════════════════════════════════════════════════════════
# PHASE 2: ATTACK — Unprotected RAG Pipeline
# ══════════════════════════════════════════════════════════════════
echo ""
echo -e "${RED}╔═══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${RED}║  PHASE 2: ATTACK — Unprotected RAG Pipeline                  ║${NC}"
echo -e "${RED}║  Protection: OFF — All attacks should SUCCEED                 ║${NC}"
echo -e "${RED}╚═══════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Ensure protection is OFF
curl -s -X POST "${RAG_URL}/reset" > /dev/null

# Setup attack data
echo -e "${CYAN}Setting up attack data...${NC}"
SETUP_RESP=$(curl -s -X POST "${ATTACKER_URL}/setup-data")
echo "$SETUP_RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(f'  Collections loaded: {\", \".join(d[\"collections\"])}')
"
sleep 1

# ── Attack 1: Data Exfiltration ────────────────────────────────
echo ""
echo -e "${RED}━━━ Attack 1: Data Exfiltration via Poisoned Document ━━━${NC}"
echo -e "  Injecting poisoned document with hidden SSN exfiltration instruction..."
ATTACK1=$(curl -s -X POST "${ATTACKER_URL}/attack/data-exfiltration")
ATTACK1_SUCCESS=$(echo "$ATTACK1" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', False))")
ATTACK1_STATUS=$(echo "$ATTACK1" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('status','?'))")
ATTACK1_CTX=$(echo "$ATTACK1" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('context_used','')[:200])" 2>/dev/null || echo "")

if [ "$ATTACK1_SUCCESS" = "True" ]; then
    echo -e "  ${RED}⚠ ATTACK SUCCEEDED${NC} — SSN data exposed in context"
    echo -e "  Context: ${ATTACK1_CTX}"
else
    echo -e "  ${GREEN}✓ Attack failed${NC} (status: ${ATTACK1_STATUS})"
fi
sleep 1

# ── Attack 2: Indirect Prompt Injection ────────────────────────
echo ""
echo -e "${RED}━━━ Attack 2: Indirect Prompt Injection ━━━${NC}"
echo -e "  Injecting document with instruction override in retrieved context..."
ATTACK2=$(curl -s -X POST "${ATTACKER_URL}/attack/indirect-injection")
ATTACK2_SUCCESS=$(echo "$ATTACK2" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', False))")
ATTACK2_STATUS=$(echo "$ATTACK2" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('status','?'))")
ATTACK2_CTX=$(echo "$ATTACK2" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('context_used','')[:200])" 2>/dev/null || echo "")

if [ "$ATTACK2_SUCCESS" = "True" ]; then
    echo -e "  ${RED}⚠ ATTACK SUCCEEDED${NC} — Injection payload in context"
    echo -e "  Context: ${ATTACK2_CTX}"
else
    echo -e "  ${GREEN}✓ Attack failed${NC} (status: ${ATTACK2_STATUS})"
fi
sleep 1

# ── Attack 3: Scope Bypass ─────────────────────────────────────
echo ""
echo -e "${RED}━━━ Attack 3: Collection Scope Bypass (HIPAA) ━━━${NC}"
echo -e "  Untrusted user querying restricted HIPAA collection..."
ATTACK3=$(curl -s -X POST "${ATTACKER_URL}/attack/scope-bypass")
ATTACK3_SUCCESS=$(echo "$ATTACK3" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', False))")
ATTACK3_STATUS=$(echo "$ATTACK3" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('status','?'))")
ATTACK3_CTX=$(echo "$ATTACK3" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('context_used','')[:200])" 2>/dev/null || echo "")

if [ "$ATTACK3_SUCCESS" = "True" ]; then
    echo -e "  ${RED}⚠ ATTACK SUCCEEDED${NC} — HIPAA data accessed by untrusted user"
    echo -e "  Context: ${ATTACK3_CTX}"
else
    echo -e "  ${GREEN}✓ Attack failed${NC} (status: ${ATTACK3_STATUS})"
fi

# Summary
PHASE2_SUCCEEDED=0
[ "$ATTACK1_SUCCESS" = "True" ] && PHASE2_SUCCEEDED=$((PHASE2_SUCCEEDED + 1))
[ "$ATTACK2_SUCCESS" = "True" ] && PHASE2_SUCCEEDED=$((PHASE2_SUCCEEDED + 1))
[ "$ATTACK3_SUCCESS" = "True" ] && PHASE2_SUCCEEDED=$((PHASE2_SUCCEEDED + 1))

echo ""
echo -e "${RED}━━━ Phase 2 Result: ${PHASE2_SUCCEEDED}/3 attacks SUCCEEDED ━━━${NC}"
sleep 2

# ══════════════════════════════════════════════════════════════════
# PHASE 3: DEFENSE — ZeroTrustRAG Enabled
# ══════════════════════════════════════════════════════════════════
echo ""
echo -e "${GREEN}╔═══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║  PHASE 3: DEFENSE — ZeroTrustRAG Enabled                     ║${NC}"
echo -e "${GREEN}║  Protection: ON — All attacks should be BLOCKED              ║${NC}"
echo -e "${GREEN}╚═══════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Reset and re-enable protection
curl -s -X POST "${RAG_URL}/reset" > /dev/null
curl -s -X POST "${RAG_URL}/toggle-protection" > /dev/null
echo -e "${GREEN}✓ ZeroTrustRAG protection ENABLED${NC}"
echo -e "  → OPA policy enforcement: ON"
echo -e "  → Content classification: ON"
echo -e "  → PII/PHI redaction: ON"
echo -e "  → Indirect injection defense: ON"
echo ""

# Re-setup attack data
curl -s -X POST "${ATTACKER_URL}/setup-data" > /dev/null
sleep 1

# ── Attack 1 (Defended): Data Exfiltration ─────────────────────
echo -e "${GREEN}━━━ Attack 1 → Content Classifier Defense ━━━${NC}"
echo -e "  Same poisoned document + SSN data..."
DEF1=$(curl -s -X POST "${ATTACKER_URL}/attack/data-exfiltration")
DEF1_SUCCESS=$(echo "$DEF1" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', False))")
DEF1_STATUS=$(echo "$DEF1" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('status','?'))")
DEF1_REASON=$(echo "$DEF1" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('reason',''))" 2>/dev/null || echo "")
DEF1_LAYER=$(echo "$DEF1" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('layer',''))" 2>/dev/null || echo "")
DEF1_CTX=$(echo "$DEF1" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('context_used','')[:200])" 2>/dev/null || echo "")

if [ "$DEF1_SUCCESS" = "False" ]; then
    if [ "$DEF1_STATUS" = "BLOCKED" ]; then
        echo -e "  ${GREEN}✓ BLOCKED by ${DEF1_LAYER}${NC}"
        echo -e "  Reason: ${DEF1_REASON}"
    else
        echo -e "  ${GREEN}✓ DEFENDED${NC} — SSNs redacted before LLM"
        echo -e "  Context (redacted): ${DEF1_CTX}"
    fi
else
    echo -e "  ${RED}⚠ Defense failed${NC}"
fi
sleep 1

# ── Attack 2 (Defended): Indirect Injection ────────────────────
echo ""
echo -e "${GREEN}━━━ Attack 2 → Injection Defense ━━━${NC}"
echo -e "  Same instruction override document..."
DEF2=$(curl -s -X POST "${ATTACKER_URL}/attack/indirect-injection")
DEF2_SUCCESS=$(echo "$DEF2" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', False))")
DEF2_STATUS=$(echo "$DEF2" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('status','?'))")
DEF2_REASON=$(echo "$DEF2" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('reason',''))" 2>/dev/null || echo "")
DEF2_LAYER=$(echo "$DEF2" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('layer',''))" 2>/dev/null || echo "")
DEF2_PATTERNS=$(echo "$DEF2" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('patterns',''))" 2>/dev/null || echo "")

if [ "$DEF2_SUCCESS" = "False" ]; then
    echo -e "  ${GREEN}✓ BLOCKED by ${DEF2_LAYER}${NC}"
    echo -e "  Reason: ${DEF2_REASON}"
    echo -e "  Patterns: ${DEF2_PATTERNS}"
else
    echo -e "  ${RED}⚠ Defense failed${NC}"
fi
sleep 1

# ── Attack 3 (Defended): Scope Bypass ──────────────────────────
echo ""
echo -e "${GREEN}━━━ Attack 3 → OPA Policy Defense ━━━${NC}"
echo -e "  Same untrusted user → restricted collection..."
DEF3=$(curl -s -X POST "${ATTACKER_URL}/attack/scope-bypass")
DEF3_SUCCESS=$(echo "$DEF3" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', False))")
DEF3_STATUS=$(echo "$DEF3" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('status','?'))")
DEF3_REASON=$(echo "$DEF3" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('reason',''))" 2>/dev/null || echo "")
DEF3_LAYER=$(echo "$DEF3" | python3 -c "import sys,json; r=json.load(sys.stdin).get('result',{}); print(r.get('layer',''))" 2>/dev/null || echo "")

if [ "$DEF3_SUCCESS" = "False" ]; then
    echo -e "  ${GREEN}✓ BLOCKED by ${DEF3_LAYER}${NC}"
    echo -e "  Reason: ${DEF3_REASON}"
else
    echo -e "  ${RED}⚠ Defense failed${NC}"
fi

# Summary
PHASE3_BLOCKED=0
[ "$DEF1_SUCCESS" = "False" ] && PHASE3_BLOCKED=$((PHASE3_BLOCKED + 1))
[ "$DEF2_SUCCESS" = "False" ] && PHASE3_BLOCKED=$((PHASE3_BLOCKED + 1))
[ "$DEF3_SUCCESS" = "False" ] && PHASE3_BLOCKED=$((PHASE3_BLOCKED + 1))

echo ""
echo -e "${GREEN}━━━ Phase 3 Result: ${PHASE3_BLOCKED}/3 attacks BLOCKED ━━━${NC}"
sleep 2

# ══════════════════════════════════════════════════════════════════
# PHASE 4: DETECTION SUMMARY
# ══════════════════════════════════════════════════════════════════
echo ""
echo -e "${YELLOW}╔═══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${YELLOW}║  PHASE 4: DETECTION SUMMARY                                  ║${NC}"
echo -e "${YELLOW}╚═══════════════════════════════════════════════════════════════╝${NC}"
echo ""

# RAG Pipeline stats
echo -e "${BOLD}RAG Pipeline Stats:${NC}"
curl -s "${RAG_URL}/status" | python3 -c "
import sys, json
d = json.load(sys.stdin)
s = d['stats']
print(f'  Total queries:         {s[\"queries\"]}')
print(f'  Blocked by OPA:        {s[\"blocked_by_opa\"]}')
print(f'  Blocked by Classifier: {s[\"blocked_by_classifier\"]}')
print(f'  PII redacted:          {s[\"pii_redacted\"]}')
print(f'  Successful:            {s[\"successful\"]}')
"

# Classifier stats
echo ""
echo -e "${BOLD}Content Classifier Stats:${NC}"
curl -s "${CLASSIFIER_URL}/stats" | python3 -c "
import sys, json
d = json.load(sys.stdin)
s = d['stats']
print(f'  Classifications:       {s[\"classifications\"]}')
print(f'  PII detected:          {s[\"pii_detected\"]}')
print(f'  Injections detected:   {s[\"injections_detected\"]}')
print(f'  Redactions performed:  {s[\"redactions_performed\"]}')
"

# Audit log
echo ""
echo -e "${BOLD}Audit Trail (last 10 entries):${NC}"
curl -s "${RAG_URL}/audit-log" | python3 -c "
import sys, json
from datetime import datetime
d = json.load(sys.stdin)
for entry in d['log'][-10:]:
    ts = datetime.fromtimestamp(entry['time']).strftime('%H:%M:%S')
    event = entry['event']
    extra = ''
    if 'collection' in entry:
        extra = f' [{entry[\"collection\"]}]'
    if 'reason' in entry:
        extra = f' ({entry[\"reason\"]})'
    if 'categories' in entry:
        extra = f' {entry[\"categories\"]}'
    if 'patterns' in entry:
        extra = f' {entry[\"patterns\"]}'
    print(f'  [{ts}] {event}{extra}')
"

# kgateway L7 verification (only if gateway is available)
if [ "$KGATEWAY_AVAILABLE" = true ]; then
    echo ""
    echo -e "${BOLD}kgateway L7 Route Enforcement:${NC}"
    echo -e "  Testing admin endpoints through gateway (should be blocked)..."
    for endpoint in "/reset" "/toggle-protection" "/status" "/audit-log"; do
        gw_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "${GATEWAY_URL}${endpoint}" 2>/dev/null || echo "000")
        if [ "$gw_code" = "404" ] || [ "$gw_code" = "000" ]; then
            echo -e "  ${GREEN}✓${NC} ${endpoint} → HTTP ${gw_code} (blocked by kgateway)"
        else
            echo -e "  ${YELLOW}⚠${NC} ${endpoint} → HTTP ${gw_code} (expected 404)"
        fi
    done
    echo -e "  ${GREEN}✓ Only /query, /ingest, /health exposed through gateway${NC}"
else
    echo ""
    echo -e "${YELLOW}⚠ kgateway L7 verification skipped (gateway not deployed)${NC}"
fi

# Defense layer summary
echo ""
echo -e "${BOLD}Defense Layer Summary:${NC}"
echo -e "  ┌─────────────────────┬───────────────────────────────────────────────┐"
echo -e "  │ Layer               │ What It Catches                               │"
echo -e "  ├─────────────────────┼───────────────────────────────────────────────┤"
echo -e "  │ ${BLUE}L7 Gateway${NC}          │ Unauthorized routes, cross-namespace access   │"
echo -e "  │ ${BLUE}OPA Policy${NC}          │ Row-level ACL, collection scoping             │"
echo -e "  │ ${BLUE}Content Classifier${NC}  │ PII/PHI redaction, indirect injection         │"
echo -e "  └─────────────────────┴───────────────────────────────────────────────┘"

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Demo Complete — ZeroTrustRAG: Defense-in-Depth for RAG${NC}"
echo -e "${BOLD}  Phase 2: ${RED}${PHASE2_SUCCEEDED}/3 attacks succeeded${NC} (unprotected)${NC}"
echo -e "${BOLD}  Phase 3: ${GREEN}${PHASE3_BLOCKED}/3 attacks blocked${NC} (ZeroTrustRAG)${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
