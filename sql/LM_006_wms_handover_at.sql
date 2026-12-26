-- LM_006: orders.wms_handover_at = the moment WMS handed the goods to Last Mile (goods left the warehouse).
-- Replaces the LM_005 "after dispatch" rule (assigned_at/picked_up_at do not prove the goods left WMS).
-- Applied as migration: wms_handover_at

alter table public.orders add column if not exists wms_handover_at timestamptz;

-- fn_wms_intake, action 'handover': after the existing pending -> picked_up block, always:
--   update orders set wms_handover_at = coalesce(wms_handover_at, now()) where id = o.id returning * into o;

-- one-time backfill
update public.orders set wms_handover_at = picked_up_at
 where wms_delivery_id is not null and wms_handover_at is null and picked_up_at is not null;

create or replace function public.fn_expected_return(o orders)
 returns jsonb language sql stable set search_path to 'public' as $$
  select case
    when o.wms_delivery_id is null or jsonb_typeof(o.wms_items) is distinct from 'array' then '[]'::jsonb
    when o.status in ('failed','returned','returned_to_shipper')
      or (o.status = 'cancelled' and o.wms_handover_at is not null) then coalesce((
      select jsonb_agg(jsonb_build_object('product_id', i->>'product_id','sku', i->>'sku','barcode', i->>'barcode',
                                          'name', i->>'name','qty', (i->>'pcs')::numeric))
        from jsonb_array_elements(o.wms_items) i
       where coalesce((i->>'pcs')::numeric, 0) > 0), '[]'::jsonb)
    when o.status = 'delivered' and coalesce(o.partial_delivery, false) and jsonb_typeof(o.items_delivered) = 'array' then coalesce((
      select jsonb_agg(jsonb_build_object('product_id', i->>'product_id','sku', i->>'sku','barcode', i->>'barcode',
                                          'name', i->>'name','qty', (i->>'pcs')::numeric - coalesce((i->>'delivered')::numeric, 0)))
        from jsonb_array_elements(o.items_delivered) i
       where coalesce((i->>'pcs')::numeric, 0) - coalesce((i->>'delivered')::numeric, 0) > 0), '[]'::jsonb)
    else '[]'::jsonb end;
$$;
