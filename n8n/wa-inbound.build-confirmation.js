// Build the family confirmation from create_ticket_from_draft()'s result row.
const r  = $json;
const to = $node['State Machine'].json.to;
const body = [
  '✅ הפנייה נקלטה!',
  'מספר פנייה: ' + r.ticket_number,
  'המחלקה האחראית: ' + (r.department_name || ''),
  r.sla_hours ? ('זמן טיפול צפוי: עד ' + Math.round(r.sla_hours/24) + (Math.round(r.sla_hours/24)===1?' יום.':' ימים.')) : '',
  'נעדכן אתכם בהתקדמות. תודה 🙏'
].filter(Boolean).join('\n');
return [{ json: { to, outbound: { messaging_product:'whatsapp', to, type:'text', text:{ body } } } }];
