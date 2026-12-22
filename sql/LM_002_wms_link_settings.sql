-- ESE LAST MILE – link settings. Run in the ESE LAST MILE project AFTER LM_001.
-- Fill in the 2 values of the WMS project (WMS Supabase -> Project Settings -> API):
--   WMS URL      e.g. https://abcdefgh.supabase.co
--   WMS anon key (legacy "anon public" key, or the "publishable" key)
-- The secret below is already filled in – it must be the same in both projects. Keep it private.
insert into wms_link (id, wms_url, wms_anon_key, secret, enabled)
values (1, 'PASTE_WMS_URL_HERE', 'PASTE_WMS_ANON_KEY_HERE', 'cd9bacacaa3c1597b0673c05f79d352bc63a3bf4683b51b8', true)
on conflict (id) do update set wms_url = excluded.wms_url, wms_anon_key = excluded.wms_anon_key,
                               secret = excluded.secret, enabled = true, updated_at = now();
select id, wms_url, enabled from wms_link;
