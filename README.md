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

## Impresoras USB y de red

En el Mac, Ajustes → Buscar impresoras USB muestra las impresoras USB de clase 7 conectadas.
Selecciona una y usa «Imprimir ticket de prueba». MacBar envía ESC/POS por el canal USB bulk
de salida, sin instalar una cola CUPS ni un controlador de impresión. La impresora debe ser
compatible con ESC/POS; detectar la clase USB no garantiza ese lenguaje.
Se guarda fabricante/producto, interfaz y número de serie. Si no hay serie, se usa la ubicación
USB y será necesario volver a seleccionarla al cambiar de puerto. Una identidad duplicada
se rechaza. El envío abre y cierra la interfaz, tiene tiempos de espera y no reintenta tickets.
El permiso `com.apple.security.device.usb` está incluido en los entitlements de macOS.

La opción «Buscar en la red local (Wi-Fi / Ethernet)» se mantiene independiente. Una impresora
apagada o desconectada no puede descubrirse. La selección activa se guarda entre aperturas
de la app; seleccionar USB sustituye la selección de red y viceversa. USB directo solo está
disponible en macOS; iOS mantiene la impresión de red.

### Impresora con IP dinámica (macOS)

En Ajustes → Configurar manualmente, guarda la MAC del autotest y el puerto de impresión
(normalmente 9100). Puedes dejar la IP vacía. «Actualizar IP automáticamente» localiza la
impresora sin imprimir. También se verifica la identidad antes de enviar cada ticket:
se prueba la dirección anterior y, si ya no corresponde, se busca la MAC en la red local.
La dirección nueva queda guardada. Bonjour conserva nombre, tipo y dominio del servicio
para resolverlo de nuevo, en lugar de conservar únicamente su IP.

El descubrimiento solo abre conexiones TCP; no envía tickets ni comandos de configuración.
Si hay identidades ambiguas, no aparece la MAC o el sistema la oculta, se solicita selección
manual. No se reenvía automáticamente un ticket tras un fallo durante el envío para evitar
duplicados. Los resultados por IP son candidatos, no una certificación de compatibilidad ESC/POS.

La lectura de vecinos utiliza las API de Darwin en macOS. En macOS 27, Apple exige la
capacidad `com.apple.developer.networking.topology-observation`. Para distribuir en macOS 27,
activar Network Topology Observation en Signing & Capabilities y usar el archivo preparado
`MacBar/MacBar-macOS27.entitlements` como CODE_SIGN_ENTITLEMENTS del destino macOS.
La aplicación debe firmarse con un perfil que autorice esa capacidad. Por defecto se usa
`MacBar-macOS.entitlements` para macOS 15–26, sin exigir ese perfil adicional.
Una compilación sin firma no verifica los permisos de la app instalada. iOS sigue admitiendo
Bonjour y selección manual; esta implementación de lectura de MAC es exclusiva de macOS.

El escaneo usa interfaces LAN activas (Wi-Fi/Ethernet), hasta 32 conexiones simultáneas,
1022 destinos por subred y 4096 en total. En subredes mayores examina el /24 del dispositivo;
una impresora fuera de ese segmento requiere IP manual o Bonjour. No funciona a través de
aislamiento Wi-Fi, VLANs sin acceso o si la impresora está apagada. La tabla ARP no es un
mecanismo de autenticación criptográfica y puede estar desactualizada brevemente.

Comprobaciones locales sin imprimir (ejecutar desde la raíz del repositorio):

```sh
xcrun swiftc -swift-version 6 -strict-concurrency=complete MacBar/Domain/Models.swift MacBar/Printing/ESCPosPrinterManager.swift MacBar/Printing/PrinterIdentity.swift MacBar/Printing/USBPrinterConnection.swift Tests/PrintingIdentityChecks.swift -o /tmp/macbar-printing-checks
/tmp/macbar-printing-checks
# Opcional: enumerar USB sin imprimir
/tmp/macbar-printing-checks --usb-list
```

## Próximos pasos de producción

La base del TPV, la autenticación y el esquema están listos. Antes de publicar conviene completar impresión/impresoras de cocina, modo offline persistente, gestión visual avanzada del catálogo y pruebas de concurrencia con varios dispositivos.
