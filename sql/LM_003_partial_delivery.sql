-- =====================================================================
-- ESE LAST MILE – LM_003 Partly delivered (orders that came from the WMS)
-- Run in the ESE LAST MILE project. Needs LM_001.
--
--  * orders.partial_delivery / items_delivered: the driver marks "some items
--    not delivered" and types the delivered pcs per item (driver app build
--    with the new delivery screen). The order itself stays "delivered", so
--    all Last Mile reports, COD and driver counts keep working as before.
--  * Both values are sent back to the WMS, which makes a draft return
--    inbound for the pcs that come back.
-- Safe to re-run.
-- =====================================================================

alter table orders add column if not exists partial_delivery boolean not null default false;
alter table orders add column if not exists items_delivered jsonb;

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
                 'full_address', o.full_address, 'district', o.district, 'city', o.city,
                 'partial', o.partial_delivery, 'items_delivered', o.items_delivered))),
    headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', s.wms_anon_key),
    timeout_milliseconds := 15000);
end $$;
revoke execute on function fn_wms_notify_one(uuid) from public, anon, authenticated;

create or replace function fn_wms_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.wms_delivery_id is null then return new; end if;
  if tg_op = 'UPDATE' and
     (new.status, new.order_code, new.assigned_driver_id, new.collected_amount, new.proof_photo_url, new.proof_photo_url_2,
      new.failure_reason, new.driver_comment, new.delivered_at, new.consignee_name, new.phone, new.full_address, new.district, new.city,
      new.partial_delivery, new.items_delivered)
     is not distinct from
     (old.status, old.order_code, old.assigned_driver_id, old.collected_amount, old.proof_photo_url, old.proof_photo_url_2,
      old.failure_reason, old.driver_comment, old.delivered_at, old.consignee_name, old.phone, old.full_address, old.district, old.city,
      old.partial_delivery, old.items_delivered)
  then return new; end if;
  begin
    perform fn_wms_notify_one(new.id);
  exception when others then
    null;                       -- never block Last Mile; the WMS can ask again
  end;
  return new;
end $$;
