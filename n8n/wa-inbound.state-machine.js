// Deterministic WhatsApp conversation state machine (docs/03-whatsapp-flow.md).
// The single owner of transitions. Reads the session step + tapped choice,
// mutates the draft, computes the next step, and builds the outbound message.
const session = $node['Upsert Session'].json;
const inbound = $node['Parse Inbound'].json;
const menus   = $node['Load Menus'].json || {};

const to = inbound.phone;
let step  = session.expired ? 'welcome' : (session.current_step || 'welcome');
let draft = typeof session.draft === 'string' ? JSON.parse(session.draft || '{}') : (session.draft || {});
const departments = menus.departments || [];
const residents   = menus.residents || [];
const divisions   = menus.divisions || [];
const choice = inbound.choice;
const text   = (inbound.text || '').trim();

// ---- WhatsApp Graph API message builders ----
const M = {
  text: (body) => ({ messaging_product:'whatsapp', to, type:'text', text:{ body } }),
  buttons: (body, buttons, header) => ({ messaging_product:'whatsapp', to, type:'interactive',
    interactive:{ type:'button', ...(header?{header:{type:'text',text:header}}:{}),
      body:{ text: body },
      action:{ buttons: buttons.slice(0,3).map(b => ({ type:'reply', reply:{ id:b.id, title:b.title.slice(0,20) } })) } } }),
  list: (header, body, rows, buttonLabel) => ({ messaging_product:'whatsapp', to, type:'interactive',
    interactive:{ type:'list', header:{ type:'text', text: header }, body:{ text: body },
      action:{ button: buttonLabel || 'בחר',
        sections:[{ title: header.slice(0,24),
          rows: rows.slice(0,10).map(r => ({ id:r.id, title:(r.title||'').slice(0,24),
            ...(r.description?{description:r.description.slice(0,72)}:{}) })) }] } } })
};

const welcomeMsg = () => M.buttons(
  'שלום 👋 הגעתם למערכת הפניות של כפר פרח.\nכאן אפשר לפתוח פנייה שתטופל על ידי הצוות המתאים.\n\n' +
  '*מערכת הפניות אינה מיועדת למקרים דחופים. למקרים דחופים ניתן להתקשר לאיש המקצוע הרלוונטי!*',
  [{ id:'start', title:'פנייה חדשה' }]);
const deptList = () => M.list('בחירת מחלקה', 'לאיזו מחלקה תרצו לפנות?',
  departments.map(d => ({ id:d.id, title:d.name })));
const serviceList = (dept) => M.list('בחירת שירות', 'במה נוכל לעזור?',
  (dept?.services || []).map(s => ({ id:s.id, title:s.name })));
const residentPrompt = () => residents.length
  ? M.list('בחירת דייר', 'עבור מי הפנייה?', residents.map(r => ({ id:r.id, title:r.name })))
  : M.text('עבור מי הפנייה? נא לכתוב את שם הדייר/ת.');
const relationshipButtons = () => M.buttons('מה הקשר שלכם לדייר/ת?',
  [{ id:'parent', title:'הורה' }, { id:'sibling', title:'אח/אחות' }, { id:'guardian', title:'אפוטרופוס' }]);
const priorityList = () => M.list('דחיפות', 'מה דרגת הדחיפות?',
  [{id:'3',title:'3 – גבוה'},{id:'2',title:'2 – בינוני'},{id:'1',title:'1 – נמוך'}]);
const attachmentPrompt = () => M.buttons('אפשר לצרף תמונה או מסמך, או לדלג.', [{ id:'skip', title:'דלג' }]);
const askCallerName = () => M.text('לפני שנתחיל — מה השם המלא שלך (הפונה)?');
const divisionList  = () => M.list('בחירת חטיבה', 'לאיזו חטיבה שייך/ת הדייר/ת?',
  divisions.map(d => ({ id:d.id, title:d.name })));
const apartmentList = (dv) => M.list('בחירת דירה', 'באיזו דירה?',
  (dv?.apartments || []).map(a => ({ id:a.id, title:a.name })));
const confirmCard = () => {
  const dept = departments.find(d => d.id === draft.department_id);
  const svc  = dept?.services?.find(s => s.id === draft.service_id);
  const resident = residents.find(r => r.id === draft.resident_id);
  const prio = { '1':'נמוך','2':'בינוני','3':'גבוה' }[String(draft.priority)] || 'נמוך';
  const lines = [
    'לסיכום הפנייה שלכם:',
    'שם הפונה: ' + (draft.caller_name || '—'),
    'מחלקה: ' + (dept?.name || '—'),
    'נושא: ' + (svc?.name || '—'),
    'דייר/ת: ' + (resident?.name || draft.resident_name_raw || '—'),
    'חטיבה: ' + (draft.resident_division || '—'),
    'דירה: ' + (draft.apartment_raw || '—'),
    'דחיפות: ' + prio,
    'תיאור: ' + (draft.description || '—')
  ];
  if (draft.attachment_media_id) lines.push('📎 מצורף קובץ');
  lines.push('', 'לאישור לחצו "אישור", לתיקון "עריכה".');
  return M.buttons(lines.join('\n'),
    [{ id:'confirm', title:'אישור' }, { id:'edit', title:'עריכה' }, { id:'cancel', title:'ביטול' }]);
};

let action = 'send';
let outbound;

switch (step) {
  case 'welcome':
    if (choice === 'start') { step = 'caller_name'; outbound = askCallerName(); }
    else { if (text && !draft.description) draft.description_seed = text; outbound = welcomeMsg(); step = 'welcome'; }
    break;

  case 'caller_name':
    if (!text) { outbound = askCallerName(); break; }
    draft.caller_name = text;
    draft.caller_phone = inbound.phone;
    step = 'choose_department'; outbound = deptList();
    break;
  case 'choose_department': {
    const dept = departments.find(d => d.id === choice);
    if (!dept) { outbound = deptList(); break; }
    draft.department_id = dept.id; draft.department_key = dept.key;
    step = 'choose_service'; outbound = serviceList(dept);
    break;
  }
  case 'choose_service': {
    const dept = departments.find(d => d.id === draft.department_id);
    const svc  = dept?.services?.find(s => s.id === choice);
    if (!svc) { outbound = serviceList(dept); break; }
    draft.service_id = svc.id; draft.service_key = svc.key;
    step = 'identify_resident'; outbound = residentPrompt();
    break;
  }
  case 'identify_resident': {
    const res = residents.find(r => r.id === choice);
    if (res) draft.resident_id = res.id;
    else if (text) draft.resident_name_raw = text;
    else { outbound = residentPrompt(); break; }
    step = 'resident_division'; outbound = divisionList();
    break;
  }

  case 'resident_division': {
    const dv = divisions.find(x => x.id === choice);
    if (!dv) { outbound = divisionList(); break; }
    draft.division_id = dv.id; draft.resident_division = dv.name;
    step = 'apartment'; outbound = apartmentList(dv);
    break;
  }

  case 'apartment': {
    const dv = divisions.find(x => x.id === draft.division_id);
    const ap = dv?.apartments?.find(a => a.id === choice);
    if (!ap) { outbound = apartmentList(dv); break; }
    draft.apartment_id = ap.id; draft.apartment_raw = ap.name;
    step = 'relationship'; outbound = relationshipButtons();
    break;
  }
  case 'relationship':
    draft.relationship = choice || text || null;
    step = 'priority'; outbound = priorityList();
    break;
  case 'priority': {
    const p = parseInt(choice || text, 10);
    if (!(p >= 1 && p <= 3)) { outbound = priorityList(); break; }
    draft.priority = p;
    step = 'description'; outbound = M.text('תארו בבקשה את הפנייה בכמה מילים.');
    break;
  }
  case 'description':
    if (!text) { outbound = M.text('תארו בבקשה את הפנייה בכמה מילים.'); break; }
    draft.description = text;
    step = 'attachment'; outbound = attachmentPrompt();
    break;
  case 'attachment':
    if (inbound.media_id) draft.attachment_media_id = inbound.media_id;
    // AI enrichment (find_duplicate_candidates + OpenAI) plugs in here before
    // confirm; it only writes advisory draft.ai_* fields. See _comment.
    step = 'confirm_summary'; outbound = confirmCard();
    break;
  case 'confirm_summary':
    if (choice === 'confirm') { action = 'create_ticket'; }
    else if (choice === 'edit') { step = 'description'; outbound = M.text('שלחו תיאור מעודכן לפנייה.'); }
    else if (choice === 'cancel') { step = 'welcome'; draft = {}; outbound = M.text('הפנייה בוטלה. לפתיחת פנייה חדשה שלחו הודעה כאן.'); }
    else { outbound = confirmCard(); }
    break;
  default:
    step = 'welcome'; draft = {}; outbound = welcomeMsg();
}

draft.wa_message_id = inbound.wa_message_id;
const draft_b64 = Buffer.from(JSON.stringify(draft), 'utf8').toString('base64');

return [{ json: {
  action, next_step: step, draft, draft_b64,
  outbound: outbound || null, to,
  session_id: session.id, wa_message_id: inbound.wa_message_id
}}];
