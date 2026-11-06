create extension if not exists pgcrypto;

create type public.staff_role as enum ('service', 'manager');
create type public.service_area as enum ('Mesas', 'Barra', 'Otras');
create type public.price_tier as enum ('bar', 'table');
create type public.order_status as enum ('open', 'bill_requested', 'pending_payment', 'paid', 'voided');
create type public.payment_method as enum ('cash', 'card');
create type public.audit_action as enum ('item_removed', 'line_removed', 'order_voided', 'sale_excluded', 'sale_restored', 'order_moved');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null,
  role public.staff_role not null default 'service',
  created_at timestamptz not null default now()
);

create table public.families (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order integer not null default 0,
  color_hex text not null default '4F8EF7',
  created_at timestamptz not null default now()
);

create table public.products (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null,
  family_id uuid not null references public.families(id),
  bar_price numeric(12,2) not null check (bar_price >= 0),
  table_price numeric(12,2) not null check (table_price >= 0),
  preparation_groups text[] not null default '{}',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.service_positions (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  area public.service_area not null,
  price_tier public.price_tier not null,
  sort_order integer not null default 0,
  is_active boolean not null default true
);

create table public.business_days (
  id uuid primary key default gen_random_uuid(),
  business_date date not null unique,
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  operation_count integer not null default 0 check (operation_count >= 0),
  opened_by uuid references public.profiles(id),
  closed_by uuid references public.profiles(id)
);

create unique index one_open_business_day on public.business_days ((closed_at is null)) where closed_at is null;

create table public.orders (
  id uuid primary key,
  position_id uuid not null references public.service_positions(id),
  business_day_id uuid not null references public.business_days(id),
  opened_at timestamptz not null,
  updated_at timestamptz not null default now(),
  price_tier public.price_tier not null,
  status public.order_status not null default 'open',
  payment_method public.payment_method,
  paid_at timestamptz,
  version integer not null default 0,
  excluded_at timestamptz,
  excluded_by uuid references public.profiles(id),
  exclusion_reason text,
  check ((status <> 'paid') or (payment_method is not null and paid_at is not null))
);

create unique index one_active_order_per_position on public.orders(position_id)
where status in ('open', 'bill_requested', 'pending_payment');
create index orders_business_day_idx on public.orders(business_day_id, paid_at desc);

create table public.order_lines (
  id uuid primary key,
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id),
  product_code text not null,
  name text not null,
  quantity integer not null check (quantity > 0),
  unit_price numeric(12,2) not null check (unit_price >= 0),
  preparation_groups text[] not null default '{}',
  added_at timestamptz not null default now()
);
create index order_lines_order_idx on public.order_lines(order_id);

create table public.audit_events (
  id uuid primary key,
  order_id uuid not null references public.orders(id),
  action public.audit_action not null,
  actor_id uuid not null,
  actor_name text not null,
  reason text not null check (length(trim(reason)) > 0),
  details text not null default '',
  created_at timestamptz not null default now()
);
create index audit_order_idx on public.audit_events(order_id, created_at desc);

create or replace function public.save_order(payload jsonb)
returns void
language plpgsql
security invoker
set search_path = public
as $$
declare
  line jsonb;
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
  where public.orders.version <= excluded.version;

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

create or replace function public.close_business_day(day_id uuid)
returns void
language plpgsql
security invoker
set search_path = public
as $$
begin
  if exists (
    select 1 from public.orders
    where business_day_id = day_id and status in ('open', 'bill_requested', 'pending_payment')
  ) then
    raise exception 'No se puede cerrar una jornada con comandas pendientes';
  end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'manager') then
    raise exception 'Se requieren permisos de responsable';
  end if;
  update public.business_days set closed_at = now(), closed_by = auth.uid() where id = day_id and closed_at is null;
end;
$$;

alter table public.profiles enable row level security;
alter table public.families enable row level security;
alter table public.products enable row level security;
alter table public.service_positions enable row level security;
alter table public.business_days enable row level security;
alter table public.orders enable row level security;
alter table public.order_lines enable row level security;
alter table public.audit_events enable row level security;

create policy "staff read profiles" on public.profiles for select to authenticated using (true);
create policy "staff read families" on public.families for select to authenticated using (true);
create policy "staff read products" on public.products for select to authenticated using (true);
create policy "staff read positions" on public.service_positions for select to authenticated using (true);
create policy "staff read days" on public.business_days for select to authenticated using (true);
create policy "staff write days" on public.business_days for all to authenticated using (true) with check (true);
create policy "staff read orders" on public.orders for select to authenticated using (true);
create policy "staff write orders" on public.orders for all to authenticated using (true) with check (true);
create policy "staff read lines" on public.order_lines for select to authenticated using (true);
create policy "staff write lines" on public.order_lines for all to authenticated using (true) with check (true);
create policy "staff read audit" on public.audit_events for select to authenticated using (true);
create policy "staff append audit" on public.audit_events for insert to authenticated with check (true);

create policy "manager manages families" on public.families for all to authenticated
using (exists (select 1 from public.profiles where id = auth.uid() and role = 'manager'))
with check (exists (select 1 from public.profiles where id = auth.uid() and role = 'manager'));
create policy "manager manages products" on public.products for all to authenticated
using (exists (select 1 from public.profiles where id = auth.uid() and role = 'manager'))
with check (exists (select 1 from public.profiles where id = auth.uid() and role = 'manager'));
create policy "manager manages positions" on public.service_positions for all to authenticated
using (exists (select 1 from public.profiles where id = auth.uid() and role = 'manager'))
with check (exists (select 1 from public.profiles where id = auth.uid() and role = 'manager'));

grant usage on schema public to authenticated;
grant select on public.profiles, public.families, public.products, public.service_positions to authenticated;
grant select, insert, update on public.business_days, public.orders, public.order_lines to authenticated;
grant delete on public.order_lines to authenticated;
grant select, insert on public.audit_events to authenticated;
grant execute on function public.save_order(jsonb), public.close_business_day(uuid) to authenticated;

do $$
begin
  alter publication supabase_realtime add table public.orders;
  alter publication supabase_realtime add table public.order_lines;
  alter publication supabase_realtime add table public.business_days;
  alter publication supabase_realtime add table public.products;
  alter publication supabase_realtime add table public.service_positions;
  alter publication supabase_realtime add table public.audit_events;
exception when duplicate_object then null;
end $$;

alter table public.orders replica identity full;
alter table public.order_lines replica identity full;

insert into public.families (id, name, sort_order, color_hex) values
  ('00000000-0000-0000-0000-000000000101', 'Refrescos', 0, '4F8EF7'),
  ('00000000-0000-0000-0000-000000000102', 'Tapas', 1, 'F59E52'),
  ('00000000-0000-0000-0000-000000000103', 'Vinos', 2, 'A45A72')
on conflict do nothing;

insert into public.products (code, name, family_id, bar_price, table_price, preparation_groups) values
  ('REF-001', 'Coca-Cola', '00000000-0000-0000-0000-000000000101', 2.20, 2.50, array['Bebidas']),
  ('REF-002', 'Agua mineral', '00000000-0000-0000-0000-000000000101', 1.50, 1.80, array['Bebidas']),
  ('TAP-001', 'Tortilla', '00000000-0000-0000-0000-000000000102', 3.20, 3.60, array['Zona fría']),
  ('TAP-002', 'Croquetas', '00000000-0000-0000-0000-000000000102', 5.50, 6.00, array['Freidora']),
  ('VIN-001', 'Copa de Rioja', '00000000-0000-0000-0000-000000000103', 2.80, 3.20, array['Bebidas'])
on conflict (code) do nothing;

insert into public.service_positions (name, area, price_tier, sort_order)
select 'Mesa ' || n, 'Mesas', 'table', n from generate_series(1, 8) n
on conflict (name) do nothing;
insert into public.service_positions (name, area, price_tier, sort_order)
select 'Barra ' || n, 'Barra', 'bar', 100 + n from generate_series(1, 5) n
on conflict (name) do nothing;
