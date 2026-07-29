// Kfar Perach — dashboard types. Matches migrations 0001–0006.
// Regenerate from live schema with:
//   supabase gen types typescript --project-id prtuelodedeghyxgqkvr > base44/types.ts

// ---- Enums ----
export type AppRole =
  | 'administrator' | 'manager' | 'clinic' | 'health_professional' | 'family' | 'viewer';

// Canonical list + Hebrew labels live in the `ticket_statuses` table.
export type TicketStatus =
  | 'new' | 'in_progress' | 'waiting_supplier' | 'completed' | 'cancelled';

export interface TicketStatusRow {
  key: TicketStatus; name_he: string; sort_order: number;
  is_open: boolean; requires_staff: boolean;
}

export interface Division { id: string; name_he: string; sort_order: number; active: boolean; }

export interface PerachStaff {
  id: string; full_name: string; role_title: string | null;
  phone_e164: string | null; active: boolean; sort_order: number;
}

export type TicketChannel = 'whatsapp' | 'dashboard' | 'email' | 'phone';
export type SenderType = 'family' | 'staff' | 'system' | 'ai';
export type NotificationStatus = 'pending' | 'sent' | 'failed';

// ---- Core tables ----
export interface Ticket {
  id: string;
  ticket_number: string | null;          // KP-YYYY-NNNNNN, DB-generated
  status: TicketStatus;
  priority: number;                      // 1..3 (3 = highest urgency, 1 = lowest; default 1)
  channel: TicketChannel;
  resident_id: string | null;
  resident_name_raw: string | null;
  caller_name: string | null;          // contact opening the request (שם הפונה)
  caller_phone: string | null;         // caller's WhatsApp number
  resident_division: string | null;    // resident's division / חטיבה
  apartment_raw: string | null;        // apartment name/number as typed
  family_id: string | null;
  relationship: string | null;
  apartment_id: string | null;
  department_id: string;
  service_id: string | null;
  subject: string | null;
  description: string;
  ai_summary: string | null;
  ai_category: string | null;
  ai_urgency: number | null;             // 1..5
  ai_tags: string[];
  ai_recommended_dept_id: string | null;
  ai_sentiment: string | null;
  ai_duplicate_of: string | null;
  sla_hours: number | null;
  sla_due_at: string | null;             // ISO timestamptz
  assigned_to: string | null;          // -> profiles (login user); legacy
  assigned_staff_id: string | null;    // -> perach_staff (the "אחראי" field)
  whatsapp_reply_message: string | null; // set it => reply added to thread + sent to family on WhatsApp
  created_at: string;
  updated_at: string;
  first_response_at: string | null;
  resolved_at: string | null;
  closed_at: string | null;
}

export interface Resident {
  id: string; full_name: string; apartment_id: string | null;
  date_of_birth: string | null; notes: string | null; active: boolean;
  created_at: string; updated_at: string;
}

export interface Apartment {
  id: string; name: string; division: string | null; division_id: string | null;
  capacity: number | null; active: boolean; created_at: string;
}

export interface Family {
  id: string; full_name: string | null; phone_e164: string;
  email: string | null; preferred_lang: string; active: boolean;
  created_at: string; updated_at: string;
}

export interface FamilyResident {
  family_id: string; resident_id: string;
  relationship: string | null; is_primary: boolean;
}

export interface Department {
  id: string; key: string; name_he: string; name_en: string | null;
  active: boolean; sort_order: number;
}

export interface Service {
  id: string; department_id: string; key: string; name_he: string;
  name_en: string | null; default_sla_hours: number; active: boolean; sort_order: number;
}

export interface Profile {
  id: string; role: AppRole; full_name: string | null; email: string | null;
  phone_e164: string | null; department_id: string | null; active: boolean;
  created_at: string; updated_at: string;
}

export interface Message {
  id: string; ticket_id: string | null; sender_type: SenderType;
  sender_id: string | null; channel: TicketChannel; body: string | null;
  wa_message_id: string | null; created_at: string;
}

export interface Attachment {
  id: string; ticket_id: string | null; message_id: string | null;
  storage_path: string; file_name: string | null; mime_type: string | null;
  size_bytes: number | null; uploaded_by: SenderType; created_at: string;
}

export interface Notification {
  id: string; ticket_id: string | null; recipient_type: SenderType;
  recipient_ref: string | null; channel: TicketChannel; template: string | null;
  payload: Record<string, unknown>; status: NotificationStatus;
  error: string | null; created_at: string; sent_at: string | null;
}

// ---- Report views (read-only) ----
export interface ReportStatusCount { status: TicketStatus; ticket_count: number; }
export interface ReportPriorityDistribution { priority: number; ticket_count: number; }
export interface ReportTicketsByMonth { month: string; opened: number; resolved: number; }
export interface ReportByDepartment {
  department_id: string; department_key: string; department_name: string;
  total: number; open_count: number; overdue_count: number;
}
export interface ReportByResident {
  resident_id: string; resident_name: string; apartment_id: string | null;
  total: number; open_count: number;
}
export interface ReportByApartment {
  apartment_id: string; apartment_name: string; division: string | null;
  total: number; open_count: number;
}
export interface ReportResolutionTime {
  department_id: string; department_name: string;
  resolved_count: number; avg_resolution_hours: number | null;
}
export interface ReportFirstResponse {
  department_id: string; department_name: string;
  responded_count: number; avg_first_response_hours: number | null;
}
export interface ReportWorkload {
  profile_id: string; staff_name: string | null; department_id: string | null;
  open_count: number; overdue_count: number;
}
export interface ReportSlaBreach { with_sla: number; breached: number; breach_rate_pct: number | null; }

// ---- RPC ----
export interface DuplicateCandidate {
  id: string; ticket_number: string; similarity: number; status: TicketStatus;
}
