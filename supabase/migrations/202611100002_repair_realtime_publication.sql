-- Repara instalaciones parciales: cada tabla se comprueba por separado para que
-- una tabla ya publicada no impida publicar las siguientes.
do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'orders',
    'order_lines',
    'business_days',
    'families',
    'products',
    'service_positions',
    'audit_events'
  ]
  loop
    if not exists (
      select 1
      from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = table_name
    ) then
      execute format(
        'alter publication supabase_realtime add table public.%I',
        table_name
      );
    end if;
  end loop;
end $$;
