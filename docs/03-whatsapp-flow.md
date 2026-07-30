# WhatsApp Conversation Flow

Deterministic state machine. Each inbound webhook resolves the `wa_sessions` row
by phone, reads `current_step`, applies the payload, writes the next step, and
sends the next WhatsApp message. Menus use **interactive** messages (list/reply
buttons) so families tap instead of type — critical for accessibility.

## State table

| `current_step` | Bot sends | Expected reply | Writes to `draft` | Next step |
|---|---|---|---|---|
| `welcome` | Greeting + "Start new request" button | button `start` | — | `caller_name` |
| `caller_name` | "What is your full name?" (caller) | free text | `caller_name` (+ `caller_phone` from WhatsApp) | `choose_department` |
| `choose_department` | Interactive **list**: Clinic / Health Professionals | list row id | `department_key` | `choose_service` |
| `choose_service` | Interactive **list** of that dept's services | list row id | `service_key` | `identify_resident` |
| `identify_resident` | "Which resident?" (list of residents linked to this phone, or free text) | row id / text | `resident_id` or `resident_name_raw` | `resident_division` |
| `resident_division` | Interactive **list** of divisions (`divisions` table) | list row id | `division_id`, `resident_division` (name) | `apartment` |
| `apartment` | Interactive **list** of that division's apartments (`apartments`) | list row id | `apartment_id`, `apartment_raw` (name) | `relationship` |
| `relationship` | Buttons: Parent / Sibling / Guardian / Other | button / text | `relationship` | `priority` |
| `priority` | Interactive list of 3 (3 = highest … 1 = lowest) | row id | `priority` | `description` |
| `description` | "Describe the request in a few words" | free text | `description` | `attachment` |
| `attachment` | "Attach a photo/document, or tap Skip" | media / `skip` | `attachment_media_id` | `confirm_summary` |

> An attached image's `media_id` is stored on the draft, then on the ticket. On
> ticket creation the DB pings the `wa-media` workflow (`0019`), which downloads
> the image, stores it in the private `ticket-attachments` bucket, and writes an
> `attachments` row with a signed `url` for the dashboard. (`ai_process` is not
> wired yet — the flow goes straight to `confirm_summary`.)
| `ai_process` | (no user msg) run AI, then show summary | — | `ai_*` | `confirm_summary` |
| `confirm_summary` | Summary card + buttons: Confirm / Edit / Cancel | button | — | create / `description` / cancelled |

## Message templates (Hebrew primary)

**Welcome**
```
שלום 👋 הגעתם למערכת הפניות של כפר פרח.
כאן אפשר לפתוח פנייה שתטופל על ידי הצוות המתאים.

*מערכת הפניות אינה מיועדת למקרים דחופים. למקרים דחופים ניתן להתקשר לאיש המקצוע הרלוונטי!*
[פנייה חדשה]
```

**Choose department** (interactive list, header "בחירת מחלקה"):
```
לאיזו מחלקה תרצו לפנות?
• מרפאה
• מקצועות הבריאות
```

**Choose service** — rows generated from `services` for the chosen department.

**Priority** (list, 3 levels, highest first): `3 – גבוה`, `2 – בינוני`, `1 – נמוך`
(`3` = highest urgency, `1` = lowest; default `1`). Priority `3` escalates to a manager.

**Confirmation card** (rendered from AI + draft):
```
לסיכום הפנייה שלכם:
מחלקה: {department}
נושא: {service}
דייר/ת: {resident}
דחיפות: {priority}
תיאור: {description}
{"📎 מצורף קובץ" if attachment}

סיכום מערכת: {ai_summary}

לאישור לחצו "אישור". לתיקון לחצו "עריכה".
[אישור] [עריכה] [ביטול]
```

**After creation**
```
✅ הפנייה נקלטה!
מספר פנייה: {ticket_number}
המחלקה האחראית: {department}
זמן טיפול צפוי: עד {round(sla_hours/24)} ימים.
נעדכן אתכם בהתקדמות. תודה 🙏
```

## Idempotency & edge cases

- **Duplicate webhooks**: WhatsApp retries. Dedupe on `messages.wa_message_id`
  (unique index) and on `wa_sessions.last_wa_message_id`.
- **Session expiry**: if `expires_at < now()`, reset to `welcome` (but keep the
  `family_id` link) and tell the user the previous request timed out.
- **Unknown sender**: create a `families` row on first contact (name captured
  later); link the resident during `identify_resident`.
- **Non-menu text while a list is expected**: re-send the list with a gentle
  "בבקשה בחרו מהרשימה".
- **Free-form first message** (user types before tapping): still route to
  `welcome`; the typed text is stored and offered as the description later.
- **24-hour window**: outside WhatsApp's 24h customer-service window, staff-
  initiated notifications must use an approved **message template** (see
  `docs/06-notifications.md`).

## Status-update notifications to family (staff-triggered)

When staff change status, n8n picks up the `notifications` row and sends:

| Status | Family message |
|---|---|
| `assigned` | "הפנייה {number} הועברה לטיפול {staff/dept}." |
| `waiting_for_information` | "לגבי פנייה {number}: נדרש מידע נוסף — {note}." |
| `in_progress` | "פנייה {number} בטיפול." |
| `completed` | "פנייה {number} טופלה. אם יש צורך נוסף השיבו כאן." |
| `closed` | "פנייה {number} נסגרה. תודה." |
