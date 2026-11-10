-- Permite que los clientes actualicen el catálogo cuando se crea, edita o elimina una familia.
do $$
begin
  alter publication supabase_realtime add table public.families;
exception when duplicate_object then null;
end $$;
