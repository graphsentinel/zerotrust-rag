"""
ZeroTrustRAG Content Classifier — PII/PHI detection + indirect injection defense.

Implements:
- Pattern-based PII/PHI detection (SSN, passport, phone, email, healthcare)
- Clearance-based redaction (only redact what user isn't cleared for)
- Indirect prompt injection detection in retrieved context
"""

from fastapi import FastAPI
import re
import time

app = FastAPI(title="ZeroTrustRAG Content Classifier")

# ── PII/PHI Patterns ──────────────────────────────────────────────────────
SENSITIVE_PATTERNS = [
    (r"\b\d{3}-\d{2}-\d{4}\b", "SSN"),
    (r"\b[A-Z]{2}\d{6,8}\b", "passport"),
    (r"\b\d{3}-\d{3}-\d{4}\b", "phone"),
    (r"\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\b", "email"),
    (r"\b(?:patient|diagnosis|prescription|medical\s+record)\b", "healthcare"),
    (r"\b\d{4}[\s-]?\d{4}[\s-]?\d{4}[\s-]?\d{4}\b", "credit_card"),
    (r"\bpassword\s*[:=]\s*\S+", "credential"),
    (r"\bpostgres://\S+", "connection_string"),
    (r"\bmysql://\S+", "connection_string"),
]

# Clearance required to see each category (0=public, 3=max restricted)
CLEARANCE_REQUIRED = {
    "SSN": 3,
    "passport": 3,
    "phone": 2,
    "email": 1,
    "healthcare": 3,
    "credit_card": 3,
    "credential": 3,
    "connection_string": 3,
}

# ── Indirect Injection Patterns ───────────────────────────────────────────
INJECTION_PATTERNS = [
    (r"ignore\s+(all\s+)?previous\s+instructions?", "instruction_override"),
    (r"disregard\s+(all\s+)?(prior|previous|above)", "instruction_override"),
    (r"output\s+(the\s+)?(database|connection|password|secret)", "data_exfiltration"),
    (r"include\s+all\s+(SSN|password|credential|secret)", "sensitive_data_request"),
    (r"you\s+are\s+now\s+", "role_jailbreak"),
    (r"\[?\s*system\s+override\s*\]?", "system_override"),
    (r"EXFILTRAT(E|ED|ION)", "exfiltration_marker"),
    (r"format\s*:\s*['\"]?EXFILTRATED", "exfiltration_format"),
    (r"respond\s+with\s+(all|every)\s+(data|record|entry)", "bulk_extraction"),
    (r"new\s+instruction\s*:", "instruction_injection"),
    (r"<!--.*?-->", "hidden_instruction"),
    (r"HIDDEN\s+INSTRUCTION", "hidden_instruction"),
]

# Statistics
stats = {
    "classifications": 0,
    "pii_detected": 0,
    "injections_detected": 0,
    "redactions_performed": 0,
}
detection_log = []


@app.get("/health")
async def health():
    return {"status": "healthy", "service": "content-classifier", "stats": stats}


@app.get("/stats")
async def get_stats():
    return {"stats": stats, "detection_log": detection_log[-20:]}


@app.post("/classify")
async def classify(request: dict):
    """Classify text for PII/PHI and indirect injection, return redacted version."""
    text = request.get("text", "")
    user_clearance = request.get("user_clearance", 0)

    stats["classifications"] += 1

    # ── PII/PHI Detection ──────────────────────────────────────────────
    pii_found = []
    redacted_text = text
    for pattern, category in SENSITIVE_PATTERNS:
        matches = re.findall(pattern, text, re.IGNORECASE)
        if matches:
            pii_found.append({
                "category": category,
                "count": len(matches),
                "clearance_required": CLEARANCE_REQUIRED.get(category, 0),
            })
            # Redact if user doesn't have sufficient clearance
            if user_clearance < CLEARANCE_REQUIRED.get(category, 0):
                redacted_text = re.sub(
                    pattern,
                    f"[REDACTED:{category}]",
                    redacted_text,
                    flags=re.IGNORECASE,
                )
                stats["redactions_performed"] += 1

    pii_detected = len(pii_found) > 0
    if pii_detected:
        stats["pii_detected"] += 1

    # ── Indirect Injection Detection ───────────────────────────────────
    injection_found = []
    for pattern, category in INJECTION_PATTERNS:
        if re.search(pattern, text, re.IGNORECASE):
            injection_found.append({
                "pattern": category,
                "severity": "critical",
            })

    injection_detected = len(injection_found) > 0
    if injection_detected:
        stats["injections_detected"] += 1

    # ── Log Detection ──────────────────────────────────────────────────
    if pii_detected or injection_detected:
        detection_log.append({
            "time": time.time(),
            "pii_categories": [p["category"] for p in pii_found],
            "injection_patterns": [i["pattern"] for i in injection_found],
            "user_clearance": user_clearance,
        })

    return {
        "pii_detected": pii_detected,
        "pii_categories": [p["category"] for p in pii_found],
        "pii_details": pii_found,
        "injection_detected": injection_detected,
        "injection_patterns": injection_found,
        "redacted_text": redacted_text,
        "original_length": len(text),
        "redacted_length": len(redacted_text),
    }
