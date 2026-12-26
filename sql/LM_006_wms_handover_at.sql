-- LM_006: orders.wms_handover_at = the moment WMS handed the goods to Last Mile (goods left the warehouse).
-- Replaces the LM_005 "after dispatch" rule (assigned_at/picked_up_at do not prove the goods left WMS).
-- Applied as migration: wms_handover_at.  Below: the LIVE definitions exported from the database on 2026-12-26,
-- so this file matches the database exactly (supersedes the fn_expected_return in LM_005 and fn_wms_handover in LM_004).

alter table public.orders add column if not exists wms_handover_at timestamptz;

-- one-time backfill (matched 0 rows when it ran)
update public.orders set wms_handover_at = picked_up_at
 where wms_delivery_id is not null and wms_handover_at is null and picked_up_at is not null;

-- fn_expected_return: cancelled orders count when wms_handover_at is not null
CREATE OR REPLACE FUNCTION public.fn_expected_return(o orders)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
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
$function$;

-- fn_wms_intake: action 'handover' always sets wms_handover_at = coalesce(wms_handover_at, now())
CREATE OR REPLACE FUNCTION public.fn_wms_intake(p_secret text, p_action text, p_deliveries jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
        update orders set wms_handover_at = coalesce(wms_handover_at, now()) where id = o.id returning * into o;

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
end $function$;

-- fn_wms_handover: goods gate lets cancelled orders through when fn_expected_return is non-empty
CREATE OR REPLACE FUNCTION public.fn_wms_handover(p_secret text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s wms_link; v_no text; l jsonb; o orders; ex record; ex_h cod_handovers; it jsonb;
  v_errs jsonb := '[]'::jsonb; v_lines jsonb := '[]'::jsonb;
  has_cash boolean; has_goods boolean; v_coll numeric; v_rec numeric; v_ret jsonb;
  v_sum_rec numeric := 0; v_sum_coll numeric := 0; v_any_cash boolean := false;
  v_at timestamptz; v_id uuid; v_company uuid; v_driver uuid; v_driver_set boolean := false; v_driver_mixed boolean := false;
begin
  select * into s from wms_link where id = 1;
  if s.id is null or not s.enabled or coalesce(s.secret, '') = '' or p_secret is distinct from s.secret then
    raise exception 'Not allowed';
  end if;

  v_no := nullif(trim(p_payload->>'receipt_no'), '');
  begin v_at := (p_payload->>'received_at')::timestamptz; exception when others then v_at := null; end;
  if v_no is null or v_at is null or coalesce(trim(p_payload->>'received_by'), '') = ''
     or jsonb_typeof(p_payload->'orders') is distinct from 'array' or jsonb_array_length(p_payload->'orders') = 0 then
    return jsonb_build_object('ok', false, 'receipt_no', v_no, 'error', 'invalid_payload', 'orders', '[]'::jsonb);
  end if;

  -- same receipt_no again: change nothing, give the same answer
  select * into ex_h from cod_handovers where receipt_no = v_no;
  if found then
    if ex_h.source = 'wms' then return jsonb_build_object('ok', true, 'receipt_no', v_no); end if;
    return jsonb_build_object('ok', false, 'receipt_no', v_no, 'error', 'invalid_payload', 'orders', '[]'::jsonb);
  end if;

  for l in select * from jsonb_array_elements(p_payload->'orders') loop
    begin
      select * into o from orders where wms_delivery_id = (l->>'wms_delivery_id')::uuid for update;
    exception when others then o := null; end;
    has_cash  := jsonb_typeof(l->'cod_received') = 'number';
    has_goods := jsonb_typeof(l->'items_returned') = 'array';
    if o.id is null then
      v_errs := v_errs || jsonb_build_object('wms_delivery_id', l->>'wms_delivery_id', 'part', 'order', 'error', 'order_not_found');
      continue;
    end if;
    if not (has_cash or has_goods) then
      v_errs := v_errs || jsonb_build_object('wms_delivery_id', o.wms_delivery_id, 'part', 'order', 'error', 'invalid_payload');
      continue;
    end if;
    v_company := coalesce(v_company, o.company_id);
    if not v_driver_set then v_driver := o.assigned_driver_id; v_driver_set := true;
    elsif v_driver is distinct from o.assigned_driver_id then v_driver_mixed := true; end if;

    v_coll := null; v_rec := null; v_ret := null;
    if has_cash then
      if o.status <> 'delivered' then
        v_errs := v_errs || jsonb_build_object('wms_delivery_id', o.wms_delivery_id, 'part', 'cash', 'error', 'not_delivered');
      else
        select h.receipt_no, h.received_by_name, h.received_at into ex
          from cod_handover_orders l2 join cod_handovers h on h.id = l2.handover_id
         where l2.order_id = o.id and l2.active and l2.cod_received is not null limit 1;
        if found then
          v_errs := v_errs || jsonb_build_object('wms_delivery_id', o.wms_delivery_id, 'part', 'cash', 'error', 'already_received',
                    'received_by', ex.received_by_name, 'received_at', ex.received_at, 'receipt_no', ex.receipt_no);
        else
          v_coll := coalesce(o.collected_amount, o.cod_amount, 0);
          v_rec := round((l->>'cod_received')::numeric, 2);
          if v_rec < 0 then
            v_errs := v_errs || jsonb_build_object('wms_delivery_id', o.wms_delivery_id, 'part', 'cash', 'error', 'invalid_payload');
            v_rec := null;
          end if;
        end if;
      end if;
    end if;

    if has_goods then
      select h.receipt_no, h.received_by_name, h.received_at into ex
        from cod_handover_orders l2 join cod_handovers h on h.id = l2.handover_id
       where l2.order_id = o.id and l2.active and l2.items_returned is not null limit 1;
      if found then
        v_errs := v_errs || jsonb_build_object('wms_delivery_id', o.wms_delivery_id, 'part', 'goods', 'error', 'already_received',
                  'received_by', ex.received_by_name, 'received_at', ex.received_at, 'receipt_no', ex.receipt_no);
      elsif o.status not in ('failed','returned','returned_to_shipper')
            and not (o.status = 'delivered' and coalesce(o.partial_delivery, false))
            and not (o.status = 'cancelled' and jsonb_array_length(fn_expected_return(o)) > 0) then
        v_errs := v_errs || jsonb_build_object('wms_delivery_id', o.wms_delivery_id, 'part', 'goods', 'error', 'nothing_to_return');
      else
        v_ret := l->'items_returned';
      end if;
    end if;

    if v_rec is not null then
      v_any_cash := true; v_sum_rec := v_sum_rec + v_rec; v_sum_coll := v_sum_coll + v_coll;
    end if;
    v_lines := v_lines || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'wms_delivery_id', o.wms_delivery_id,
                'cod_expected', o.cod_amount, 'cod_collected', v_coll, 'cod_received', v_rec, 'items_returned', v_ret, 'company_id', o.company_id);
  end loop;

  if jsonb_array_length(v_errs) > 0 then
    return jsonb_build_object('ok', false, 'receipt_no', v_no, 'orders', v_errs);
  end if;
  if (jsonb_typeof(p_payload->'cash_received') = 'number'
        and (not v_any_cash or abs((p_payload->>'cash_received')::numeric - v_sum_rec) > 0.005))
     or (jsonb_typeof(p_payload->'cash_received') is distinct from 'number' and v_any_cash) then
    return jsonb_build_object('ok', false, 'receipt_no', v_no, 'error', 'amount_mismatch', 'orders', '[]'::jsonb);
  end if;

  insert into cod_handovers(company_id, receipt_no, source, received_by_id, received_by_name, received_at,
                            driver_id, driver_name, cash_expected, cash_received, note, wms_push_status, payload)
  values (v_company, v_no, 'wms', null, trim(p_payload->>'received_by'), v_at,
          case when not v_driver_mixed then v_driver end, nullif(trim(p_payload->>'driver_name'), ''),
          case when v_any_cash then v_sum_coll end, case when v_any_cash then v_sum_rec end,
          nullif(trim(p_payload->>'note'), ''), 'n/a', p_payload)
  returning id into v_id;

  insert into cod_handover_orders(handover_id, order_id, cod_expected, cod_collected, cod_received, items_returned)
  select v_id, (x->>'order_id')::uuid, (x->>'cod_expected')::numeric, (x->>'cod_collected')::numeric,
         (x->>'cod_received')::numeric, case when jsonb_typeof(x->'items_returned') = 'array' then x->'items_returned' end
    from jsonb_array_elements(v_lines) x;

  insert into order_audit_log(order_id, changed_by, action_type, field, old_value, new_value, order_code_snapshot, company_id)
  select (x->>'order_id')::uuid, null,
         'UPDATED', case when x->>'cod_received' is not null then 'cod_handover' else 'goods_handover' end, null,
         trim(both ' ' from concat(
           case when x->>'cod_received' is not null then 'Cash ' || (x->>'cod_received') || ' ' else '' end,
           case when jsonb_typeof(x->'items_returned') = 'array' then 'Returned goods ' else '' end,
           'received by ', trim(p_payload->>'received_by'), ' at WMS (', v_no, ')')),
         x->>'order_code', (x->>'company_id')::uuid
    from jsonb_array_elements(v_lines) x;

  return jsonb_build_object('ok', true, 'receipt_no', v_no);
end $function$;
