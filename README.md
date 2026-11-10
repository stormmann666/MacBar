# MacBar

TPV nativo universal para iPhone, iPad y macOS, escrito en SwiftUI y preparado para Supabase Realtime.

## Incluido

- Plano configurable de mesas y puestos de barra, con tarifa por zona.
- Catálogo por familias, búsqueda y concepto manual “Varios”.
- Comandas agrupadas, estados, correcciones auditadas, traslado y fusión.
- Cobro en efectivo/tarjeta con bloqueo de un único proceso activo.
- Jornada comercial con corte a las 08:00, histórico e informe operativo.
- Persistencia transaccional y sincronización Realtime con Supabase.
- Inicio de sesión del personal y carga de permisos desde `profiles`.
- Modo demo local automático cuando Supabase aún no está configurado.

## Ejecutar

1. Abre `MacBar.xcodeproj` con Xcode 27 o posterior.
2. Elige **My Mac** o un simulador iPhone/iPad y ejecuta el esquema `MacBar`.
3. Sin configuración se carga un catálogo demo. Para conectar Supabase, sigue [supabase/README.md](supabase/README.md).

## Configuración segura

```sh
cp Config.xcconfig.example Local.xcconfig
```

Rellena únicamente la URL y la clave pública/publishable. `Local.xcconfig` no entra en Git. La clave `service_role` nunca debe distribuirse en una app.

## Próximos pasos de producción

La base del TPV, la autenticación y el esquema están listos. Antes de publicar conviene completar impresión/impresoras de cocina, modo offline persistente, gestión visual avanzada del catálogo y pruebas de concurrencia con varios dispositivos.
