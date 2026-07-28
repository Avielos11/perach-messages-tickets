-- ============================================================================
-- Kfar Perach Ticketing — 0009 real-time dispatch webhook
--
-- Instead of waiting for the daily notify-dispatch run, ping n8n the moment a
-- notification is queued, so families/staff are messaged immediately. Uses
-- pg_net to POST to an n8n Webhook trigger; the call is async (does not block
-- the inserting transaction). n8n then drains the queue via dispatch_prepare().
--
-- The target URL lives in `settings` so it can change without altering code.
-- If the setting is missing/empty the trigger is a harmless no-op.
--
-- down: drop trigger if exists trg_notify_dispatch_webhook on notifications;
--       drop function if exists notify_dispatch_webhook();
--       delete from settings where key = 'n8n_dispatch_webhook';
-- ============================================================================

create extension if not exists pg_net;

insert into settings(key, value)
values ('n8n_dispatch_webhook',
        jsonb_build_object('url', 'https://perach.app.n8n.cloud/webhook/dispatch'))
on conflict (key) do update set value = excluded.value;

create or replace function notify_dispatch_webhook()
returns trigger
language plpgsql security definer set search_path = public, net as $$
declare
  v_url text;
begin
  select value->>'url' into v_url from settings where key = 'n8n_dispatch_webhook';
  if v_url is null or v_url = '' then
    return new;                              -- not configured -> no-op
  end if;

  perform net.http_post(
    url     := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json'),
    body    := jsonb_build_object('notification_id', new.id,
                                  'channel', new.channel,
                                  'template', new.template)
  );
  return new;
end $$;

create trigger trg_notify_dispatch_webhook
  after insert on notifications
  for each row execute function notify_dispatch_webhook();
