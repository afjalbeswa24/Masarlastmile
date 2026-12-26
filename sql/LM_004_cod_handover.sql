-- LM_004: COD + returned-goods handover ("Back to station") shared with the WMS
-- Applied to project qqdxvzitanlwgvngcbld on 2026-12-26 (migrations cod_handover_tables,
-- cod_handover_functions, cod_handover_audit_fix). Last Mile is the master record; the WMS
-- mirrors it through fn_wms_handover (WMS -> Masar) and fn_lm_handover (Masar -> WMS).
-- Function bodies below are the live definitions exported from the database.

create table if not exists public.cod_handovers (
  id uuid primary key default gen_random_uuid(),
  company_id uuid,
  receipt_no text not null unique,
  source text not null check (source in ('lastmile','wms')),
  received_by_id uuid references public.profiles(id),
  received_by_name text not null,
  received_at timestamptz not null default now(),
  driver_id uuid references public.profiles(id),
  driver_name text,
  cash_expected numeric(12,2),
  cash_received numeric(12,2),
  note text,
  status text not null default 'confirmed' check (status in ('confirmed','voided')),
  driver_confirmed_at timestamptz,
  wms_push_status text not null default 'n/a' check (wms_push_status in ('n/a','sent','confirmed','rejected','failed')),
  wms_push_request_id bigint,
  wms_pushed_at timestamptz,
  wms_push_error text,
  payload jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.cod_handover_orders (
  id uuid primary key default gen_random_uuid(),
  handover_id uuid not null references public.cod_handovers(id) on delete cascade,
  order_id uuid not null references public.orders(id),
  cod_expected numeric(12,2),
  cod_collected numeric(12,2),
  cod_received numeric(12,2),      -- null = cash is not part of this receipt line
  items_returned jsonb,            -- null = goods not part of this line; [] = checked, nothing returned
  active boolean not null default true
);

-- cash once and goods once per order
create unique index if not exists cod_ho_cash_once  on public.cod_handover_orders(order_id) where cod_received is not null and active;
create unique index if not exists cod_ho_goods_once on public.cod_handover_orders(order_id) where items_returned is not null and active;
create index if not exists cod_ho_handover_idx on public.cod_handover_orders(handover_id);
create index if not exists cod_handovers_driver_idx on public.cod_handovers(driver_id, received_at desc);
create index if not exists cod_handovers_push_idx on public.cod_handovers(wms_push_status) where wms_push_status in ('sent','failed');

create table if not exists public.handover_counters (day date primary key, last int not null default 0);

alter table public.cod_handovers enable row level security;
alter table public.cod_handover_orders enable row level security;
alter table public.handover_counters enable row level security;

-- ---------- functions ----------
-- _handover_staff
CREATE OR REPLACE FUNCTION public._handover_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from profiles where id = auth.uid()
                 and role in ('master_dispatcher','dispatcher','warehouse','super_admin'));
$function$;

-- fn_expected_return
CREATE OR REPLACE FUNCTION public.fn_expected_return(o orders)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select case
    when o.wms_delivery_id is null or jsonb_typeof(o.wms_items) is distinct from 'array' then '[]'::jsonb
    when o.status in ('failed','returned','returned_to_shipper') then coalesce((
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

-- fn_handover_outstanding
CREATE OR REPLACE FUNCTION public.fn_handover_outstanding(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v jsonb;
begin
  if not _handover_staff() then raise exception 'Not allowed'; end if;
  select coalesce(jsonb_agg(t.r order by t.r->>'driver_name'), '[]'::jsonb) into v from (
    select jsonb_build_object(
             'driver_id', d.id, 'driver_name', d.full_name,
             'cash_orders', count(*) filter (where x.cash_due),
             'cash_total', coalesce(sum(coalesce(o.collected_amount, o.cod_amount)) filter (where x.cash_due), 0),
             'goods_orders', count(*) filter (where x.goods_due)) as r
      from orders o
      join profiles d on d.id = o.assigned_driver_id
      cross join lateral (select
          (o.status = 'delivered' and coalesce(o.cod_amount, 0) > 0
             and not exists (select 1 from cod_handover_orders h where h.order_id = o.id and h.active and h.cod_received is not null)) as cash_due,
          (o.wms_delivery_id is not null and jsonb_array_length(fn_expected_return(o)) > 0
             and not exists (select 1 from cod_handover_orders h where h.order_id = o.id and h.active and h.items_returned is not null)) as goods_due) x
     where o.delivery_date between p_from and p_to
       and (is_super_admin() or o.company_id = current_company_id())
     group by d.id, d.full_name
    having count(*) filter (where x.cash_due or x.goods_due) > 0) t;
  return v;
end $function$;

-- fn_handover_candidates
CREATE OR REPLACE FUNCTION public.fn_handover_candidates(p_driver_id uuid, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_cash jsonb; v_goods jsonb;
begin
  if not _handover_staff() then raise exception 'Not allowed'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'order_id', o.id, 'order_code', o.order_code, 'consignee_name', o.consignee_name,
           'merchant', (select full_name from profiles where id = o.merchant_id),
           'delivery_date', o.delivery_date, 'delivered_at', o.delivered_at,
           'cod_expected', o.cod_amount, 'cod_collected', coalesce(o.collected_amount, o.cod_amount),
           'partial_delivery', coalesce(o.partial_delivery, false)) order by o.delivery_date, o.delivered_at), '[]'::jsonb)
    into v_cash
    from orders o
   where o.assigned_driver_id = p_driver_id and o.delivery_date between p_from and p_to
     and (is_super_admin() or o.company_id = current_company_id())
     and o.status = 'delivered' and coalesce(o.cod_amount, 0) > 0
     and not exists (select 1 from cod_handover_orders h where h.order_id = o.id and h.active and h.cod_received is not null);

  select coalesce(jsonb_agg(jsonb_build_object(
           'order_id', o.id, 'order_code', o.order_code, 'consignee_name', o.consignee_name,
           'merchant', (select full_name from profiles where id = o.merchant_id),
           'status', o.status, 'delivery_date', o.delivery_date, 'wms_order_no', o.wms_order_no,
           'partial_delivery', coalesce(o.partial_delivery, false),
           'expected_items', fn_expected_return(o)) order by o.delivery_date, o.order_code), '[]'::jsonb)
    into v_goods
    from orders o
   where o.assigned_driver_id = p_driver_id and o.delivery_date between p_from and p_to
     and (is_super_admin() or o.company_id = current_company_id())
     and o.wms_delivery_id is not null and jsonb_array_length(fn_expected_return(o)) > 0
     and not exists (select 1 from cod_handover_orders h where h.order_id = o.id and h.active and h.items_returned is not null);

  return jsonb_build_object('cash', v_cash, 'goods', v_goods);
end $function$;

-- fn_handover_push
CREATE OR REPLACE FUNCTION public.fn_handover_push(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare h cod_handovers; s wms_link; v_orders jsonb; v_exp numeric; v_rec numeric; v_req bigint;
begin
  select * into h from cod_handovers where id = p_id and source = 'lastmile';
  select * into s from wms_link where id = 1;
  if h.id is null or s.id is null or not s.enabled then return; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'wms_delivery_id', o.wms_delivery_id, 'order_code', o.order_code,
           'cod_expected', l.cod_expected, 'cod_collected', l.cod_collected,
           'cod_received', l.cod_received, 'items_returned', l.items_returned)), '[]'::jsonb),
         sum(l.cod_collected) filter (where l.cod_received is not null),
         sum(l.cod_received)  filter (where l.cod_received is not null)
    into v_orders, v_exp, v_rec
    from cod_handover_orders l join orders o on o.id = l.order_id
   where l.handover_id = h.id and l.active and o.wms_delivery_id is not null;

  if v_orders = '[]'::jsonb then
    update cod_handovers set wms_push_status = 'n/a' where id = h.id;
    return;
  end if;

  v_req := net.http_post(
    url     := rtrim(s.wms_url, '/') || '/rest/v1/rpc/fn_lm_handover',
    body    := jsonb_build_object('p_secret', s.secret, 'p_payload', jsonb_build_object(
                 'receipt_no', h.receipt_no, 'source', 'lastmile', 'received_by', h.received_by_name,
                 'received_at', h.received_at, 'driver_name', h.driver_name,
                 'cash_expected', v_exp, 'cash_received', v_rec, 'note', h.note, 'orders', v_orders)),
    headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', s.wms_anon_key),
    timeout_milliseconds := 15000);

  update cod_handovers set wms_push_status = 'sent', wms_push_request_id = v_req,
         wms_pushed_at = now(), wms_push_error = null where id = h.id;
end $function$;

-- fn_handover_refresh
CREATE OR REPLACE FUNCTION public.fn_handover_refresh(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare h cod_handovers; r record; v jsonb;
begin
  select * into h from cod_handovers where id = p_id;
  if h.id is null or h.wms_push_status <> 'sent' or h.wms_push_request_id is null then return; end if;
  select * into r from net._http_response where id = h.wms_push_request_id;
  if not found then return; end if;
  if r.error_msg is not null or r.timed_out is true or r.status_code is null then
    update cod_handovers set wms_push_status = 'failed', wms_push_error = coalesce(r.error_msg, 'No answer from WMS') where id = h.id;
  elsif r.status_code between 200 and 299 then
    begin v := r.content::jsonb; exception when others then v := null; end;
    if v->>'ok' = 'true' then
      update cod_handovers set wms_push_status = 'confirmed', wms_push_error = null where id = h.id;
    elsif v->>'ok' = 'false' then
      update cod_handovers set wms_push_status = 'rejected', wms_push_error = left(v::text, 1000) where id = h.id;
    else
      update cod_handovers set wms_push_status = 'failed', wms_push_error = 'Unexpected answer: ' || left(coalesce(r.content, ''), 300) where id = h.id;
    end if;
  else
    update cod_handovers set wms_push_status = 'failed', wms_push_error = 'HTTP ' || r.status_code || ': ' || left(coalesce(r.content, ''), 300) where id = h.id;
  end if;
end $function$;

-- fn_handover_sync
CREATE OR REPLACE FUNCTION public.fn_handover_sync()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare h cod_handovers; n_resent int := 0;
begin
  if not _handover_staff() then raise exception 'Not allowed'; end if;
  for h in select * from cod_handovers
            where source = 'lastmile' and received_at > now() - interval '30 days'
              and wms_push_status in ('sent','failed')
              and (is_super_admin() or company_id = current_company_id()) loop
    perform fn_handover_refresh(h.id);
    select * into h from cod_handovers where id = h.id;
    if h.wms_push_status = 'failed'
       or (h.wms_push_status = 'sent' and h.wms_pushed_at < now() - interval '2 minutes') then
      perform fn_handover_push(h.id);
      n_resent := n_resent + 1;
    end if;
  end loop;
  return jsonb_build_object('resent', n_resent,
    'waiting', (select count(*) from cod_handovers where source = 'lastmile' and wms_push_status = 'sent'
                   and (is_super_admin() or company_id = current_company_id())),
    'failed', (select count(*) from cod_handovers where source = 'lastmile' and wms_push_status in ('failed','rejected')
                   and received_at > now() - interval '30 days'
                   and (is_super_admin() or company_id = current_company_id())));
end $function$;

-- fn_lm_receive_handover
CREATE OR REPLACE FUNCTION public.fn_lm_receive_handover(p_driver_id uuid, p_orders jsonb, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid(); v_prof profiles; v_drv profiles;
  l jsonb; o orders; ex record; it jsonb;
  v_errs jsonb := '[]'::jsonb; v_lines jsonb := '[]'::jsonb;
  has_cash boolean; has_goods boolean; v_coll numeric; v_rec numeric; v_ret jsonb; v_exp jsonb;
  v_cash_exp numeric := 0; v_cash_rec numeric := 0; v_any_cash boolean := false; v_diff boolean := false;
  v_day date; v_n int; v_no text; v_id uuid; v_qty_ret numeric; v_qty_exp numeric; v_push text;
begin
  select * into v_prof from profiles where id = v_uid;
  if v_prof.id is null or v_prof.role not in ('master_dispatcher','dispatcher','warehouse','super_admin') then
    raise exception 'Not allowed';
  end if;
  select * into v_drv from profiles where id = p_driver_id and role = 'driver';
  if v_drv.id is null then return jsonb_build_object('ok', false, 'error', 'invalid_payload', 'orders', '[]'::jsonb); end if;
  if p_orders is null or jsonb_typeof(p_orders) <> 'array' or jsonb_array_length(p_orders) = 0 then
    return jsonb_build_object('ok', false, 'error', 'invalid_payload', 'orders', '[]'::jsonb);
  end if;

  for l in select * from jsonb_array_elements(p_orders) loop
    select * into o from orders where id = nullif(l->>'order_id', '')::uuid for update;
    has_cash  := jsonb_typeof(l->'cod_received') = 'number';
    has_goods := jsonb_typeof(l->'items_returned') = 'array';
    if o.id is null or (v_prof.role <> 'super_admin' and o.company_id is distinct from v_prof.company_id) then
      v_errs := v_errs || jsonb_build_object('order_id', l->>'order_id', 'part', 'order', 'error', 'order_not_found');
      continue;
    end if;
    if o.assigned_driver_id is distinct from p_driver_id or not (has_cash or has_goods) then
      v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'order', 'error', 'invalid_payload');
      continue;
    end if;

    v_coll := null; v_rec := null; v_ret := null;
    if has_cash then
      if o.status <> 'delivered' then
        v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'cash', 'error', 'not_delivered');
      elsif coalesce(o.cod_amount, 0) <= 0 then
        v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'cash', 'error', 'no_cod');
      else
        select h.receipt_no, h.received_by_name, h.received_at into ex
          from cod_handover_orders l2 join cod_handovers h on h.id = l2.handover_id
         where l2.order_id = o.id and l2.active and l2.cod_received is not null limit 1;
        if found then
          v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'cash', 'error', 'already_received',
                    'received_by', ex.received_by_name, 'received_at', ex.received_at, 'receipt_no', ex.receipt_no);
        else
          v_coll := coalesce(o.collected_amount, o.cod_amount);
          v_rec := round((l->>'cod_received')::numeric, 2);
          if v_rec < 0 then
            v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'cash', 'error', 'invalid_payload');
            v_rec := null;
          end if;
        end if;
      end if;
    end if;

    if has_goods then
      v_exp := fn_expected_return(o);
      if o.wms_delivery_id is null or jsonb_array_length(v_exp) = 0 then
        v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'goods', 'error', 'nothing_to_return');
      else
        select h.receipt_no, h.received_by_name, h.received_at into ex
          from cod_handover_orders l2 join cod_handovers h on h.id = l2.handover_id
         where l2.order_id = o.id and l2.active and l2.items_returned is not null limit 1;
        if found then
          v_errs := v_errs || jsonb_build_object('order_id', o.id, 'order_code', o.order_code, 'part', 'goods', 'error', 'already_received',
                    'received_by', ex.received_by_name, 'received_at', ex.received_at, 'receipt_no', ex.receipt_no);
        else
          -- keep only lines with a positive quantity, in the shape WMS expects
          select coalesce(jsonb_agg(jsonb_build_object('product_id', it->>'product_id', 'sku', it->>'sku',
                    'barcode', it->>'barcode', 'name', it->>'name', 'qty', (it->>'qty')::numeric)), '[]'::jsonb)
            into v_ret from jsonb_array_elements(l->'items_returned') it
           where coalesce((it->>'qty')::numeric, 0) > 0;
          select coalesce(sum((it->>'qty')::numeric), 0) into v_qty_ret from jsonb_array_elements(v_ret) it;
          select coalesce(sum((it->>'qty')::numeric), 0) into v_qty_exp from jsonb_array_elements(v_exp) it;
          if v_qty_ret <> v_qty_exp then v_diff := true; end if;
        end if;
      end if;
    end if;

    if v_rec is not null then
      v_any_cash := true; v_cash_exp := v_cash_exp + v_coll; v_cash_rec := v_cash_rec + v_rec;
      if v_rec <> v_coll then v_diff := true; end if;
    end if;
    v_lines := v_lines || jsonb_build_object('order_id', o.id, 'order_code', o.order_code,
                'cod_expected', o.cod_amount, 'cod_collected', v_coll, 'cod_received', v_rec, 'items_returned', v_ret,
                'wms', o.wms_delivery_id is not null, 'company_id', o.company_id);
  end loop;

  if jsonb_array_length(v_errs) > 0 then
    return jsonb_build_object('ok', false, 'orders', v_errs);
  end if;
  if v_diff and coalesce(trim(p_note), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'note_required', 'orders', '[]'::jsonb);
  end if;

  -- receipt number HO-YYYYMMDD-NNN (Qatar date)
  v_day := (now() at time zone 'Asia/Qatar')::date;
  insert into handover_counters(day, last) values (v_day, 1)
    on conflict (day) do update set last = handover_counters.last + 1 returning last into v_n;
  v_no := 'HO-' || to_char(v_day, 'YYYYMMDD') || '-' || lpad(v_n::text, 3, '0');

  insert into cod_handovers(company_id, receipt_no, source, received_by_id, received_by_name, received_at,
                            driver_id, driver_name, cash_expected, cash_received, note, wms_push_status)
  values (coalesce(v_prof.company_id, (v_lines->0->>'company_id')::uuid), v_no, 'lastmile', v_prof.id, v_prof.full_name, now(),
          v_drv.id, v_drv.full_name,
          case when v_any_cash then v_cash_exp end, case when v_any_cash then v_cash_rec end,
          nullif(trim(p_note), ''), 'n/a')
  returning id into v_id;

  insert into cod_handover_orders(handover_id, order_id, cod_expected, cod_collected, cod_received, items_returned)
  select v_id, (x->>'order_id')::uuid, (x->>'cod_expected')::numeric, (x->>'cod_collected')::numeric,
         (x->>'cod_received')::numeric, case when jsonb_typeof(x->'items_returned') = 'array' then x->'items_returned' end
    from jsonb_array_elements(v_lines) x;

  insert into order_audit_log(order_id, changed_by, action_type, field, old_value, new_value, order_code_snapshot, company_id)
  select (x->>'order_id')::uuid, v_prof.id,
         'UPDATED', case when x->>'cod_received' is not null then 'cod_handover' else 'goods_handover' end, null,
         trim(both ' ' from concat(
           case when x->>'cod_received' is not null then 'Cash ' || (x->>'cod_received') || ' ' else '' end,
           case when jsonb_typeof(x->'items_returned') = 'array' then 'Returned goods ' else '' end,
           'received by ', v_prof.full_name, ' (', v_no, ')')),
         x->>'order_code', (x->>'company_id')::uuid
    from jsonb_array_elements(v_lines) x;

  if exists (select 1 from jsonb_array_elements(v_lines) x where (x->>'wms')::boolean) then
    update cod_handovers set wms_push_status = 'sent' where id = v_id;   -- real status is set by the push below
    perform fn_handover_push(v_id);
  end if;
  select wms_push_status into v_push from cod_handovers where id = v_id;
  return jsonb_build_object('ok', true, 'handover_id', v_id, 'receipt_no', v_no, 'wms_push', v_push);
end $function$;

-- fn_handover_driver_confirm
CREATE OR REPLACE FUNCTION public.fn_handover_driver_confirm(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update cod_handovers set driver_confirmed_at = now()
   where id = p_id and driver_id = auth.uid() and driver_confirmed_at is null and status = 'confirmed';
end $function$;

-- fn_wms_handover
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
            and not (o.status = 'delivered' and coalesce(o.partial_delivery, false)) then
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

-- undo_audit_entry
CREATE OR REPLACE FUNCTION public.undo_audit_entry(p_audit_id bigint)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  entry record;
  current_val text;
  snapshot jsonb;
  order_snapshot jsonb;
  box_snapshot jsonb;
  restored_order_id uuid;
begin
  if not is_master_dispatcher() then
    return json_build_object('success', false, 'message', 'Only a master dispatcher can undo an action.');
  end if;

  select * into entry from order_audit_log where id = p_audit_id;
  if entry is null then
    return json_build_object('success', false, 'message', 'That action no longer exists.');
  end if;

  if entry.undone_at is not null then
    return json_build_object('success', false, 'message', 'This was already undone.');
  end if;

  if entry.action_type = 'CREATED' then
    return json_build_object('success', false, 'message', 'Creation can''t be undone this way — delete the order instead if that''s what you need.');
  end if;

  if entry.action_type = 'UPDATED' and entry.field in ('cod_handover', 'goods_handover') then return json_build_object('success', false, 'message', 'Cash and goods receipts cannot be undone here.'); end if;
  if entry.action_type = 'UPDATED' then
    if entry.order_id is null then
      return json_build_object('success', false, 'message', 'The order this change belonged to no longer exists.');
    end if;

    execute format('select %I::text from orders where id = $1', entry.field) into current_val using entry.order_id;

    if current_val is distinct from entry.new_value then
      return json_build_object('success', false, 'message', 'This field has changed again since this action — can''t safely undo it automatically.');
    end if;

    execute format('update orders set %I = $1 where id = $2', entry.field) using entry.old_value, entry.order_id;

    update order_audit_log set undone_at = now(), undone_by = auth.uid() where id = p_audit_id;
    return json_build_object('success', true, 'message', 'Reverted.');
  end if;

  if entry.action_type = 'DELETED' then
    snapshot := entry.old_value::jsonb;
    order_snapshot := snapshot->'order';
    restored_order_id := (order_snapshot->>'id')::uuid;

    if exists (select 1 from orders where id = restored_order_id) then
      return json_build_object('success', false, 'message', 'An order with this ID already exists — can''t restore.');
    end if;

    insert into orders select * from jsonb_populate_record(null::orders, order_snapshot);

    -- Restoring the order also fires the existing generate_order_boxes
    -- trigger, which auto-creates fresh boxes based on quantity — those
    -- aren't what we want (wrong codes/timestamps/notes vs. what actually
    -- existed), so clear them before restoring the real originals below.
    delete from order_boxes where order_id = restored_order_id;

    for box_snapshot in select * from jsonb_array_elements(snapshot->'boxes') loop
      insert into order_boxes select * from jsonb_populate_record(null::order_boxes, box_snapshot);
    end loop;

    update order_audit_log set undone_at = now(), undone_by = auth.uid() where id = p_audit_id;
    return json_build_object('success', true, 'message', 'Order restored.');
  end if;

  return json_build_object('success', false, 'message', 'Unrecognized action type.');
end;
$function$;


-- ---------- row level security (read only; all writes go through the functions) ----------
drop policy if exists "read handovers" on public.cod_handovers;
create policy "read handovers" on public.cod_handovers for select to authenticated using (
  driver_id = auth.uid()
  or is_super_admin()
  or (_handover_staff() and company_id = current_company_id())
);
drop policy if exists "read handover lines" on public.cod_handover_orders;
create policy "read handover lines" on public.cod_handover_orders for select to authenticated using (
  exists (select 1 from public.cod_handovers h where h.id = handover_id)
);

-- ---------- who may call what ----------
revoke all on function public.fn_handover_outstanding(date, date) from public, anon;
revoke all on function public.fn_handover_candidates(uuid, date, date) from public, anon;
revoke all on function public.fn_handover_push(uuid) from public, anon, authenticated;
revoke all on function public.fn_handover_refresh(uuid) from public, anon, authenticated;
revoke all on function public.fn_handover_sync() from public, anon;
revoke all on function public.fn_lm_receive_handover(uuid, jsonb, text) from public, anon;
revoke all on function public.fn_handover_driver_confirm(uuid) from public, anon;
revoke all on function public._handover_staff() from public, anon;
grant execute on function public.fn_handover_outstanding(date, date) to authenticated;
grant execute on function public.fn_handover_candidates(uuid, date, date) to authenticated;
grant execute on function public.fn_handover_sync() to authenticated;
grant execute on function public.fn_lm_receive_handover(uuid, jsonb, text) to authenticated;
grant execute on function public.fn_handover_driver_confirm(uuid) to authenticated;
grant execute on function public._handover_staff() to authenticated;
grant execute on function public.fn_wms_handover(text, jsonb) to anon, authenticated;
