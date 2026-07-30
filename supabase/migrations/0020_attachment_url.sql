-- ============================================================================
-- Kfar Perach Ticketing — 0020 ready-to-use attachment URL
-- Base44 uses a value directly as a link, so store a ready long-lived signed URL
-- for the private image here; Base44 renders it as an external <img src>/href.
-- Populated by wa-media (on upload) and backfilled for existing rows.
-- down: alter table attachments drop column url;
-- ============================================================================
alter table attachments add column if not exists url text;
