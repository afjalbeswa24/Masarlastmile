-- LM_005: goods of WMS orders cancelled in Last Mile AFTER dispatch must come back to the WMS.
-- "After dispatch" = order has a driver and any of assigned_at / sorted_at / picked_up_at / out_for_delivery_at.
-- Cancelled before that: still nothing_to_return.
-- Applied as migration: handover_cancelled_wms_orders

create or replace function public.fn_expected_return(o orders)
 returns jsonb language sql stable set search_path to 'public' as $$
  select case
    when o.wms_delivery_id is null or jsonb_typeof(o.wms_items) is distinct from 'array' then '[]'::jsonb
    when o.status in ('failed','returned','returned_to_shipper')
      or (o.status = 'cancelled' and o.assigned_driver_id is not null
          and coalesce(o.assigned_at, o.sorted_at, o.picked_up_at, o.out_for_delivery_at) is not null) then coalesce((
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

-- fn_wms_handover: in the goods part, the status gate now also lets through cancelled orders
-- whose fn_expected_return is non-empty:
--   elsif o.status not in ('failed','returned','returned_to_shipper')
--         and not (o.status = 'delivered' and coalesce(o.partial_delivery, false))
--         and not (o.status = 'cancelled' and jsonb_array_length(fn_expected_return(o)) > 0) then  -> nothing_to_return
-- (applied by patching the live function definition; see LM_004 for the full function text)
