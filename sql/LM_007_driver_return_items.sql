-- LM_007: driver app "Back to station > Items" list. Applied as migration: driver_return_items
create or replace function public.fn_driver_return_items(p_from date, p_to date)
 returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v jsonb;
begin
  if auth.uid() is null then raise exception 'Not allowed'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'order_id', o.id, 'order_code', o.order_code, 'consignee_name', o.consignee_name,
           'merchant', (select full_name from profiles where id = o.merchant_id),
           'status', o.status, 'delivery_date', o.delivery_date, 'wms_order_no', o.wms_order_no,
           'partial_delivery', coalesce(o.partial_delivery, false),
           'driver_comment', o.driver_comment,
           'expected_items', fn_expected_return(o),
           'receipt', (select jsonb_build_object('receipt_no', h.receipt_no, 'received_by_name', h.received_by_name,
                                                 'received_at', h.received_at, 'items_returned', l.items_returned,
                                                 'driver_confirmed_at', h.driver_confirmed_at, 'handover_id', h.id)
                         from cod_handover_orders l join cod_handovers h on h.id = l.handover_id
                        where l.order_id = o.id and l.active and l.items_returned is not null and h.status = 'confirmed'
                        limit 1)
         ) order by o.delivery_date desc, o.order_code), '[]'::jsonb)
    into v
    from orders o
   where o.assigned_driver_id = auth.uid()
     and o.delivery_date between p_from and p_to
     and o.wms_delivery_id is not null
     and jsonb_array_length(fn_expected_return(o)) > 0;
  return v;
end $$;
grant execute on function public.fn_driver_return_items(date, date) to authenticated;
