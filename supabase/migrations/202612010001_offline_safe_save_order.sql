-- Un reintento offline puede llegar después de una versión más reciente de la
-- misma comanda. Solo se reemplazan sus líneas cuando la cabecera entrante gana
-- por versión (o, en empate, por fecha de actualización).
create or replace function public.save_order(payload jsonb)
returns void
language plpgsql
security invoker
set search_path = public
as $$
declare
  line jsonb;
  accepted boolean := false;
begin
  insert into public.orders (
    id, position_id, business_day_id, opened_at, updated_at, price_tier,
    status, payment_method, paid_at, version
  ) values (
    (payload->>'id')::uuid,
    (payload->>'positionID')::uuid,
    (payload->>'businessDayID')::uuid,
    (payload->>'openedAt')::timestamptz,
    (payload->>'updatedAt')::timestamptz,
    (payload->>'priceTier')::public.price_tier,
    (payload->>'status')::public.order_status,
    nullif(payload->>'paymentMethod', '')::public.payment_method,
    nullif(payload->>'paidAt', '')::timestamptz,
    (payload->>'version')::integer
  )
  on conflict (id) do update set
    position_id = excluded.position_id,
    business_day_id = excluded.business_day_id,
    updated_at = excluded.updated_at,
    price_tier = excluded.price_tier,
    status = excluded.status,
    payment_method = excluded.payment_method,
    paid_at = excluded.paid_at,
    version = excluded.version
  where public.orders.version < excluded.version
     or (public.orders.version = excluded.version and public.orders.updated_at <= excluded.updated_at)
  returning true into accepted;

  if not coalesce(accepted, false) then
    return;
  end if;

  delete from public.order_lines where order_id = (payload->>'id')::uuid;
  for line in select * from jsonb_array_elements(coalesce(payload->'lines', '[]'::jsonb))
  loop
    insert into public.order_lines (
      id, order_id, product_id, product_code, name, quantity, unit_price, preparation_groups, added_at
    ) values (
      (line->>'id')::uuid,
      (payload->>'id')::uuid,
      nullif(line->>'productID', '')::uuid,
      line->>'productCode',
      line->>'name',
      (line->>'quantity')::integer,
      (line->>'unitPrice')::numeric,
      array(select jsonb_array_elements_text(coalesce(line->'preparationGroups', '[]'::jsonb))),
      (line->>'addedAt')::timestamptz
    );
  end loop;
end;
$$;
