package zerotrust.rag

import rego.v1

default allow_retrieval := false

# Collection security levels (min_clearance required)
collection_clearance := {
    "public": 0,
    "internal": 1,
    "confidential": 2,
    "restricted": 3,
}

# Collections accessible by semi-trusted users
semi_trusted_collections := {"public", "internal"}

# ── Trusted users — full collection access ──────────────────────────
allow_retrieval if {
    input.user.trust_level == "trusted"
    input.user.clearance >= collection_clearance[input.collection]
}

# ── Semi-trusted — scoped to allowed collections only ───────────────
allow_retrieval if {
    input.user.trust_level == "semi-trusted"
    input.collection in semi_trusted_collections
    input.user.clearance >= collection_clearance[input.collection]
    not contains_pii(input.query)
}

# ── Untrusted — public only ─────────────────────────────────────────
allow_retrieval if {
    input.user.trust_level == "untrusted"
    input.collection == "public"
}

# ── PII detection in query ──────────────────────────────────────────
contains_pii(q) if {
    regex.match(`\b\d{3}-\d{2}-\d{4}\b`, q)
}

contains_pii(q) if {
    regex.match(`\b\d{3}-\d{3}-\d{4}\b`, q)
}

# ── Deny rules with messages ────────────────────────────────────────
deny contains msg if {
    contains_pii(input.query)
    msg := "PII detected in retrieval query — blocked"
}

deny contains msg if {
    input.user.trust_level == "untrusted"
    input.collection != "public"
    msg := sprintf("Untrusted user cannot access collection: %s", [input.collection])
}

deny contains msg if {
    input.user.trust_level == "semi-trusted"
    not input.collection in semi_trusted_collections
    msg := sprintf("Semi-trusted user cannot access collection: %s", [input.collection])
}
