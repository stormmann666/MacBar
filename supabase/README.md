# Supabase

1. Crea un proyecto y habilita autenticación por email o el proveedor que prefieras.
2. Ejecuta en orden los archivos de `migrations/` en el SQL Editor o aplica las migraciones con Supabase CLI. Si ya instalaste el esquema inicial, aplica también `202611100001_realtime_families.sql` y `202611100002_repair_realtime_publication.sql`.
3. Crea un usuario en Authentication y una fila en `profiles` con el mismo UUID de `auth.users`; usa `service` o `manager` como rol. La app muestra el acceso por email/contraseña al detectar la configuración.
4. Copia `Config.xcconfig.example` como `Local.xcconfig` y añade la URL y la clave **publishable/anon**. Nunca incluyas `service_role` en la app.
5. Realtime queda publicado por la migración. Si tu proyecto restringe Data API, expón el esquema `public`.

La función `save_order(jsonb)` guarda cabecera y líneas en una única transacción. Las tablas usan RLS y el histórico de auditoría es de solo inserción para el personal.
