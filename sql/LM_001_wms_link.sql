-- =====================================================================
-- ESE LAST MILE – LM_001 Link with the Essence WMS
-- Run in the ESE LAST MILE Supabase project (NOT the WMS one).
--
--  * orders.wms_delivery_id / wms_order_no / wms_ref / wms_items :
--      orders that came from the WMS (one per customer reference of a pick trip).
--  * fn_wms_intake(secret, action, deliveries) – called BY the WMS database:
--      upsert   : create the order (pending) or update it (WMS COD / date / notes;
--                 phone / address only filled where Last Mile has nothing)
--      handover : WMS dispatched the trip -> order "picked_up" (boxes too)
--      cancel   : order cancelled (not when the driver is already on the way)
--      The merchant is found by its AWB prefix (Manage users -> AWB prefix),
--      so the code is the usual PREFIX-000123 and the label QR PREFIX-000123-1.
--  * Every change of a WMS order (status, driver, POD, COD, failure, address)
--    is sent back to the WMS by the database (pg_net). It never blocks Last Mile.
--  * wms_link (1 row): WMS URL + key + the shared secret. Nobody can read it
--    from the app.
-- Changes nothing in the existing orders. Safe to re-run.
-- =====================================================================

create extension if not exists pg_net;

create table if not exists wms_link (
  id           int primary key default 1 check (id = 1),
  wms_url      text,           -- https://yyyy.supabase.co (the WMS project)
  wms_anon_key text,           -- WMS anon / publishable key
  secret       text,           -- same secret as in the WMS
  enabled      boolean not null default false,
  updated_at   timestamptz not null default now()
);
alter table wms_link enable row level security;
revoke all on wms_link from anon, authenticated;

alter table orders add column if not exists wms_delivery_id uuid;
alter table orders add column if not exists wms_order_no text;
alter table orders add column if not exists wms_ref text;
alter table orders add column if not exists wms_items jsonb;
create unique index if not exists ux_orders_wms_delivery on orders (wms_delivery_id) where wms_delivery_id is not null;

-- ---------------------------------------------------------------------
-- Intake
-- ---------------------------------------------------------------------
create or replace function fn_wms_intake(p_secret text, p_action text, p_deliveries jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s wms_link; d jsonb; o orders; v_merchant uuid; n int; v_out jsonb := '[]'::jsonb; v_err text;
        v_notes text; v_items text; v_id uuid;
begin
  select * into s from wms_link where id = 1;
  if s.id is null or not s.enabled or coalesce(s.secret, '') = '' or p_secret is distinct from s.secret then
    raise exception 'Not allowed';
  end if;
  if p_action not in ('upsert', 'handover', 'cancel') then raise exception 'Unknown action %', p_action; end if;

  for d in select * from jsonb_array_elements(coalesce(p_deliveries, '[]'::jsonb)) loop
    v_err := null; o := null;
    begin
      v_id := (d->>'wms_delivery_id')::uuid;
      select * into o from orders where wms_delivery_id = v_id for update;

      if p_action = 'upsert' then
        -- merchant: given id, else by AWB prefix
        v_merchant := nullif(d->>'merchant_id', '')::uuid;
        if v_merchant is not null and not exists (select 1 from profiles where id = v_merchant and role = 'merchant') then
          v_merchant := null;
        end if;
        if v_merchant is null then
          select count(*), min(id::text)::uuid into n, v_merchant from profiles
           where role = 'merchant' and upper(trim(coalesce(awb_prefix, ''))) = upper(trim(coalesce(d->>'awb_prefix', '')))
             and coalesce(trim(d->>'awb_prefix'), '') <> '';
          if n = 0 then raise exception 'No merchant with AWB prefix "%" in Last Mile', coalesce(d->>'awb_prefix', ''); end if;
          if n > 1 then raise exception 'Several merchants use AWB prefix "%" – give each its own', d->>'awb_prefix'; end if;
        end if;

        select string_agg(coalesce(i->>'name', i->>'sku', '?') || ' × ' ||
                          trim(trailing '.' from to_char(coalesce((i->>'pcs')::numeric, 0), 'FM999999990.###')), '; ')
          into v_items from jsonb_array_elements(coalesce(d->'items', '[]'::jsonb)) i;
        v_notes := nullif(concat_ws(E'\n',
                     nullif(trim(d->>'notes'), ''),
                     case when coalesce(trim(d->>'contact'), '') <> '' then 'Contact: ' || trim(d->>'contact') end,
                     case when coalesce(trim(d->>'phone2'), '') <> '' then 'Phone 2: ' || trim(d->>'phone2') end,
                     case when coalesce(trim(d->>'map_link'), '') <> '' then 'Map: ' || trim(d->>'map_link') end,
                     'WMS ' || coalesce(d->>'wms_order_no', '') || coalesce(' · ' || nullif(d->>'wms_ref', ''), ''),
                     case when v_items is not null then 'Items: ' || v_items end), '');

        if o.id is null then
          insert into orders (merchant_id, consignee_name, phone, full_address, district, city, quantity, cod_amount,
                              notes, delivery_date, delivery_window_start, delivery_window_end,
                              wms_delivery_id, wms_order_no, wms_ref, wms_items)
          values (v_merchant, coalesce(nullif(trim(d->>'consignee_name'), ''), 'WMS ' || coalesce(d->>'wms_order_no', '')),
                  nullif(trim(d->>'phone'), ''), nullif(trim(d->>'full_address'), ''), nullif(trim(d->>'district'), ''),
                  nullif(trim(d->>'city'), ''), greatest(coalesce((d->>'quantity')::int, 1), 1),
                  coalesce((d->>'cod_amount')::numeric, 0), v_notes, nullif(d->>'delivery_date', '')::date,
                  nullif(d->>'window_start', '')::time, nullif(d->>'window_end', '')::time,
                  v_id, d->>'wms_order_no', nullif(d->>'wms_ref', ''), d->'items')
          returning * into o;
        elsif o.status in ('delivered', 'returned_to_shipper') then
          raise exception 'Already % in Last Mile – not changed', o.status;
        else
          update orders set
            consignee_name        = coalesce(nullif(trim(d->>'consignee_name'), ''), consignee_name),
            phone                 = coalesce(nullif(trim(d->>'phone'), ''), phone),
            full_address          = coalesce(nullif(trim(d->>'full_address'), ''), full_address),
            district              = coalesce(nullif(trim(d->>'district'), ''), district),
            city                  = coalesce(nullif(trim(d->>'city'), ''), city),
            cod_amount            = coalesce((d->>'cod_amount')::numeric, cod_amount),
            notes                 = v_notes,
            delivery_date         = coalesce(nullif(d->>'delivery_date', '')::date, delivery_date),
            delivery_window_start = coalesce(nullif(d->>'window_start', '')::time, delivery_window_start),
            delivery_window_end   = coalesce(nullif(d->>'window_end', '')::time, delivery_window_end),
            wms_order_no          = d->>'wms_order_no',
            wms_ref               = nullif(d->>'wms_ref', ''),
            wms_items             = d->'items',
            status                = case when status = 'cancelled' then 'pending' else status end   -- pushed again
          where id = o.id
          returning * into o;
        end if;

      elsif o.id is null then
        raise exception 'Not in Last Mile yet';

      elsif p_action = 'handover' then
        if o.status = 'pending' then
          update orders set status = 'picked_up', picked_up_at = now() where id = o.id returning * into o;
          update order_boxes set picked_up_at = coalesce(picked_up_at, now()) where order_id = o.id;
        end if;

      elsif p_action = 'cancel' then
        if o.status in ('out_for_delivery', 'delivered', 'returned_to_shipper') then
          raise exception 'Cannot cancel – the order is % in Last Mile', o.status;
        end if;
        update orders set status = 'cancelled' where id = o.id returning * into o;
      end if;
    exception when others then
      v_err := sqlerrm;
    end;
    v_out := v_out || jsonb_build_object('wms_delivery_id', d->>'wms_delivery_id', 'lm_order_id', o.id,
                                         'order_code', o.order_code, 'status', o.status, 'error', v_err);
  end loop;
  return v_out;
end $$;
revoke execute on function fn_wms_intake(text, text, jsonb) from public;
grant execute on function fn_wms_intake(text, text, jsonb) to anon, authenticated;   -- the secret is the lock

-- WMS asks again for everything of its orders (e.g. after the link was down)
create or replace function fn_wms_resend(p_secret text, p_since timestamptz default now() - interval '7 days')
returns int language plpgsql security definer set search_path = public as $$
declare s wms_link; n int;
begin
  select * into s from wms_link where id = 1;
  if s.id is null or p_secret is distinct from s.secret then raise exception 'Not allowed'; end if;
  -- send every WMS order of the period once
  perform fn_wms_notify_one(o.id) from orders o where o.wms_delivery_id is not null and o.created_at >= p_since;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function fn_wms_notify_one(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare o orders; s wms_link;
begin
  select * into o from orders where id = p_id;
  select * into s from wms_link where id = 1;
  if o.id is null or o.wms_delivery_id is null or s.id is null or not s.enabled then return; end if;
  perform net.http_post(
    url     := rtrim(s.wms_url, '/') || '/rest/v1/rpc/fn_lm_status',
    body    := jsonb_build_object('p_secret', s.secret, 'p_updates', jsonb_build_array(jsonb_build_object(
                 'wms_delivery_id', o.wms_delivery_id, 'lm_order_id', o.id, 'order_code', o.order_code,
                 'status', o.status, 'status_at', now(),
                 'driver', (select full_name from profiles where id = o.assigned_driver_id),
                 'failure_reason', o.failure_reason, 'driver_comment', o.driver_comment,
                 'collected_amount', o.collected_amount, 'pod_url', o.proof_photo_url, 'pod_url2', o.proof_photo_url_2,
                 'delivered_at', o.delivered_at, 'consignee_name', o.consignee_name, 'phone', o.phone,
                 'full_address', o.full_address, 'district', o.district, 'city', o.city))),
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'apikey', s.wms_anon_key),
    timeout_milliseconds := 15000);
end $$;
revoke execute on function fn_wms_notify_one(uuid) from public, anon, authenticated;
revoke execute on function fn_wms_resend(text, timestamptz) from public;
grant execute on function fn_wms_resend(text, timestamptz) to anon, authenticated;

-- ---------------------------------------------------------------------
-- Changes of WMS orders -> back to the WMS
-- ---------------------------------------------------------------------
create or replace function fn_wms_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.wms_delivery_id is null then return new; end if;
  if tg_op = 'UPDATE' and
     (new.status, new.order_code, new.assigned_driver_id, new.collected_amount, new.proof_photo_url, new.proof_photo_url_2,
      new.failure_reason, new.driver_comment, new.delivered_at, new.consignee_name, new.phone, new.full_address, new.district, new.city)
     is not distinct from
     (old.status, old.order_code, old.assigned_driver_id, old.collected_amount, old.proof_photo_url, old.proof_photo_url_2,
      old.failure_reason, old.driver_comment, old.delivered_at, old.consignee_name, old.phone, old.full_address, old.district, old.city)
  then return new; end if;
  begin
    perform fn_wms_notify_one(new.id);
  exception when others then
    null;                       -- never block Last Mile; the WMS can ask again
  end;
  return new;
end $$;
drop trigger if exists zz_wms_notify on orders;
create trigger zz_wms_notify after insert or update on orders
  for each row execute function fn_wms_notify();

