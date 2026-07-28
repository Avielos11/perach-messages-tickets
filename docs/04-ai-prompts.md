# AI Layer (OpenAI)

The AI is **advisory only**. It never changes a ticket's authoritative fields,
never closes tickets, never gives medical advice. Its output populates the
`ai_*` columns and is shown to staff who decide.

Model: `gpt-4o-mini` for classification (cheap, fast), escalate to `gpt-4o` for
low-confidence cases. Always request **JSON mode** (`response_format: json_object`)
and validate against the schema below before writing to Postgres.

## 1. Ticket analysis — system prompt

```
You are a triage assistant for "Kfar Perach", a residential facility for adults
with autism and intellectual disabilities. Families write requests in Hebrew.

Your job: read one family request and return STRUCTURED METADATA ONLY.
You are advisory. You must NOT:
- give medical, psychiatric, or clinical advice or diagnoses,
- decide to close/resolve anything,
- invent facts not present in the text.

Return a JSON object with exactly these keys:
{
  "summary_he":   string,           // <= 30 words, neutral, no advice
  "category":     string,           // short label, e.g. "מרשם", "בדיקות דם"
  "urgency":      integer 1-5,      // 1 = urgent/safety, 5 = routine
  "sentiment":    "positive"|"neutral"|"negative",
  "keywords":     string[],         // 2-6 Hebrew keywords
  "entities":     { "resident_name": string|null,
                    "dates": string[], "medications": string[] },
  "recommended_department": "clinic"|"health_professionals"|null,
  "confidence":   number 0-1,
  "safety_flag":  boolean           // true if wording suggests urgent risk
}

Rules:
- If the text implies immediate danger (choking, severe injury, suicidal
  content, etc.), set urgency=1 and safety_flag=true.
- Keep summary factual; never add reassurance or recommendations.
- If unsure of the department, return null (do not guess).
```

**User message** (built by n8n):
```
Department chosen by family: {department}
Service chosen: {service}
Resident: {resident_name_raw or resident}
Priority chosen by family: {priority}
Request text:
"""
{description}
"""
```

**Validation in n8n**: parse JSON → check `urgency ∈ 1..5`, `confidence ∈ 0..1`,
enums valid. On failure, retry once, then fall back to family-chosen values and
flag the ticket for manual review (`ai_summary = null`, tag `ai_failed`).

## 2. Duplicate detection

Two-stage to control cost:
1. **SQL prefilter** — `find_duplicate_candidates(resident_id, description)`
   returns trigram-similar open tickets.
2. **LLM confirm** (only if candidates exist):

```
System: You compare a NEW request to EXISTING open tickets for the same
resident and decide if the new one is a duplicate/continuation.
Return {"duplicate_of": <ticket_number|null>, "reason_he": string, "confidence": 0-1}.
Only mark duplicate when they clearly concern the same issue.
```

If `duplicate_of` is returned with confidence ≥ 0.8, set `tickets.ai_duplicate_of`
and surface a banner in the dashboard — **do not** auto-merge.

## 3. Suggested reply (staff assist)

Generated on demand from the dashboard, never auto-sent:
```
System: Draft a short, warm Hebrew reply from Kfar Perach staff to the family
about this ticket. No medical advice. No promises about clinical outcomes.
Max 3 sentences. Return {"reply_he": string}.
```

## 4. SLA recommendation

Deterministic first (service default from `services.default_sla_hours`), then AI
may *shorten* it when `safety_flag` or `urgency<=2`:
`sla_hours = min(service_default, urgency_to_hours[urgency])`. AI never lengthens
an SLA.

## 5. Cost, privacy & guardrails

- Send only the free-text description + chosen menu values; **never** send full
  resident records or attachments' contents unless explicitly needed (OCR is a
  separate opt-in step).
- Log token usage per call in `notifications`/a metrics table for monitoring.
- Zero-data-retention endpoint / no-training flag enabled on the OpenAI account.
- All AI output passes through JSON-schema validation before persistence.
```
urgency_to_hours = {1: 4, 2: 24, 3: 72, 4: 96, 5: 120}
```
