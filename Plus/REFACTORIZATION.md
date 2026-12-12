# Refactorización a Capa Plus — especificación

## Objetivo

Que el repositorio principal de trabajo sea **reproducible** a partir de:

```text
LiveContainer upstream limpio
+ capa Plus (archivos nuevos + parches pequeños y reaplicables)
= rama principal funcional
```

El upstream oficial no debe acumular ediciones nuestras dentro de sus
archivos. Cuando upstream incorpore correcciones o funciones nuevas, se
conservan tal cual y encima se reaplica la capa Plus.

## Principios obligatorios

1. **Upstream prístino por defecto.** Los archivos de upstream solo se
   tocan mediante ganchos mínimos, claramente delimitados y registrados
   como parches individuales en `Plus/patches/`.
2. **Módulos nuevos e independientes.** Toda la lógica nueva vive en
   archivos nuevos bajo `LiveContainerSwiftUI/Utilities/` y
   `LiveContainer/Tweaks/`, nunca mezclada dentro de funciones upstream.
3. **Un parche por funcionalidad.** Si upstream cambia una zona, solo
   falla el parche de esa funcionalidad, no toda la capa.
4. **Sin Substrate por app.** CydiaSubstrate/ElleKit se carga una sola vez
   desde LiveContainer (`TweakLoader`) y existe una única copia compartida
   en la raíz de `Tweaks/`. Nunca se copia dentro de cada app invitada.
5. **Sin revocar certificados.** La firma reutiliza el certificado activo
   del dispositivo. El firmador trabaja en modo `Error`, nunca `Revoke`.
6. **Sin sobrescrituras silenciosas.** Ninguna extracción o importación
   reemplaza una carpeta existente sin confirmación explícita del usuario.

## Estado actual verificado

- Rama de trabajo actual: `agent/upstream-and-own-feed` (Plus en uso).
- Rama experimental probada en dispositivo:
  `experimental/tweak-runtime-adapter`.
- Checkpoints para volver atrás si algo se rompe:
  - `checkpoint-tweaks-working-20261211` → `24c7214`
  - `checkpoint-tweak-runtime-working-20261212` → `48c013f`
- El sync actual (`sync-upstream.yml`) fusiona upstream sobre la rama de
  trabajo. La refactorización debe sustituir ese merge directo por:
  upstream limpio → aplicar capa Plus → compilar → publicar.

## Layout objetivo de carpetas de tweaks

Una carpeta de tweaks es un **perfil asignable a una o varias apps**, no un
volcado automático de una extracción.

Debe soportar dos layouts, equivalentes para el loader:

Sin subcarpetas (plano, por defecto):

```text
Tweaks/<perfil>/
├── YTLite.dylib
├── YTLite.plist
├── YTLite.bundle/
└── OLED.dylib
```

Con subcarpetas por paquete (cuando hay colisiones o se quiere orden):

```text
Tweaks/<perfil>/
├── YTLite/
│   ├── YTLite.dylib
│   └── YTLite.bundle/
└── OLED/
    └── OLED.dylib
```

Requisitos:

- El loader recorre recursivamente ambas estructuras al cargar la carpeta
  asignada a una app.
- La carpeta global `Tweaks/` también debe recorrer subcarpetas.
- `.framework` se trata siempre como paquete atómico: se copia entero y
  sus Mach-O internos se parchean/firman, sin descender a él como carpeta
  de tweaks independiente.
- `.bundle` se copia entero y se conserva junto a su dylib.
- Los `.plist` de filtro (`*.plist` hermano de un dylib) se conservan.
- El redireccionador de bundles busca el recurso recursivamente (busca por
  basename) dentro de la carpeta asignada y de la raíz de `Tweaks/`, para
  encontrar bundles planos y anidados.
- La referencia a Substrate se calcula según la profundidad real del
  binario respecto a la raíz de `Tweaks/`:
  `@loader_path/` + `../` × profundidad.

## Destino de importación/extracción (UI obligatoria)

Tanto el importador `.deb` como el extractor desde una app deben presentar
la misma elección de destino. Nunca crear carpetas a ciegas.

### Opciones

1. **Crear carpeta nueva**
   - Nombre editable, con sugerencia derivada del Bundle ID origen.
   - El nombre final siempre visible antes de confirmar.
   - Prohibido sufijo automático invisible (`-1`, `-2`).

2. **Añadir a carpeta existente** (combinar)
   - Lista de carpetas con metadatos: paquetes contenidos, Bundle ID de
     origen registrado en manifiesto, apps a las que está asignada y tamaño.
   - Modo por defecto al elegir una existente: **añadir/combinar**.
   - Permite, por ejemplo, `YouTube = YTLite + OLED` cargando ambos.

3. **Reemplazar carpeta existente**
   - Solo cuando el manifiesto confirma que pertenece al mismo origen.
   - Debe hacerse con respaldo atómico: stage temporal → parcheo →
     firma → verificación → intercambio. Si algo falla, se restaura.

4. **Carpeta global `Tweaks/`**
   - Advertencia explícita: se cargará en todas las apps.

### Conflictos de archivos

- Mismo paquete y mismo hash: omitir duplicado.
- Mismo nombre y hash distinto: preguntar por paquete.
- Nunca reemplazar en silencio.
- `CydiaSubstrate.framework` es soporte interno compartido: no es un
  tweak seleccionable ni desactivable. Debe ocultarse de la UI de Tweaks
  o tratarse como archivo interno del sistema, no como paquete de usuario.

### Asignación a la app

- Al terminar, preguntar/confirmar la asignación mediante el `tweakFolder`
  ya existente de la app (`LCTweakFolder`).
- Si el destino es una carpeta nueva específica, asignarla por defecto.
- Si es una carpeta existente usada por otras apps, avisar antes de asignar.
- Al extraer desde una app pre-tweaked, limpiar
  `dontInjectTweakLoader` y `dontLoadTweakLoader` de esa app: sus tweaks
  ahora viven fuera y deben cargarse vía TweakLoader.

## Extractor desde una app instalada (menú contextual)

Punto de integración único: acción adicional en el menú contextual de
cada app, junto a Abrir carpeta de datos / Multitarea / Añadir a pantalla
de inicio / Ajustes / Desinstalar.

Flujo:

1. Escanear el bundle de la app: ejecutable principal, `Frameworks/*.framework`,
   `*.dylib`, `*.bundle`, `PlugIns/*.appex`, filtro `.plist`.
2. Detectar inyectados reales parseando los `LC_LOAD_DYLIB` del ejecutable
   principal. Los frameworks propios de la app aparecen desmarcados por
   defecto; el usuario selecciona.
3. Mostrar la selección con checkboxes, destino (sección anterior) y, si
   aplica, asignación a la app origen.
4. Copiar paquetes completos al stage temporal.
5. Parchear todos los Mach-O:
   - CydiaSubstrate → referencia relativa al compartido en `Tweaks/`.
   - `LC_ID_DYLIB` rootful → `@rpath/...` cuando cabe en sitio.
   - Referencias entre paquetes extraídos → nuevos install names.
   - Primer `LC_RPATH` existente sobrescrito en sitio hacia la raíz de
     `Tweaks/`. Nunca añadir comandos tras `LC_CODE_SIGNATURE`: el firmador
     los descarta y corrompe el header (FAT 32 bits incluido).
6. Firmar recursivamente.
7. Escribir manifiesto de perfil/paquete.
8. Intercambio atómico al destino confirmado.

La app origen nunca se modifica durante la extracción: es copia, no corte.

## Importador `.deb`

Debe reutilizar exactamente el mismo motor de destino/layout/parcheo que el
extractor. Pipeline:

1. Extraer `ar` → `control.tar.*` → `data.tar.*` con libarchive, con
   protección path traversal ya aplicada en `extract()`.
2. Parsear `DEBIAN/control`: Package, Version, Architecture, Depends.
3. Resolver dependencias contra repos (`Packages`/`Packages.gz`) cuando el
   usuario lo pida; descargar el `.deb` y procesarlo en orden, sin ciclos.
4. Inventariar paquetes completos (dylib/framework/bundle/filtros).
5. Elegir destino con la UI anterior (nueva / existente-combinar / global).
6. Parchear y firmar igual que en la extracción.
7. Registrar manifiesto y asignar carpeta a la app destino si se indicó.

Arquitecturas: `iphoneos-arm` y `iphoneos-arm64` se tratan por contenido del
`data.tar` (`/Library/...` frente a `/var/jb/Library/...`), no por nombre.

## Orden de carga entre paquetes

- Construir grafo desde `LC_LOAD_DYLIB` entre paquetes extraídos.
- Cargar dependencias antes que consumidores.
- Substrate compartido se precarga siempre antes que cualquier tweak.
- Un `dlopen` fallido debe mostrar el `dlerror` concreto; nunca fallar en
  silencio cuando el tweak sí fue seleccionado y asignado.

## Estructura de módulos objetivo

```text
LiveContainerSwiftUI/Utilities/
├── TweakPackageInventory.swift   — escaneo .dylib/.framework/.bundle
├── TweakFolderManager.swift      — perfiles, manifiestos, destinos, conflictos
├── TweakDebImporter.swift        — lector .deb (ar/control/data)
├── TweakDependencyResolver.swift — Packages.gz + descarga de dependencias
├── TweakExtractor.swift          — extracción desde app instalada
├── TweakMachOPatcher.swift       — reescrituras in-place y RPATH
└── TweakBundleRedirector (en TweakLoader)
                                  — NSBundle/NSFileManager → carpeta Tweaks
```

Ganchos upstream mínimos aceptables (cada uno su propio parche):

- Menú contextual: una acción que delega en `TweakExtractor`.
- Selector de archivos: aceptar `.deb`.
- `startInstallTweak`: delegar `.deb` en el importador.
- Firma de tweaks: recursión delegada al patcher.
- `TweakLoader`: instalación del redireccionador y carga recursiva global.
- Información UTI `.deb` solo si el selector no lo reconoce sin ella.

## Secuencia de refactorización (sin romper lo que funciona)

1. Partir de `refactor/plus-layer` local, creada desde la rama principal.
2. Mover primero los módulos ya probados sin cambiar comportamiento.
3. Sustituir el destino automático del extractor por la UI de destino.
4. Añadir manifiesto por perfil y manejo de combinaciones.
5. Hacer recursiva la carga global y la búsqueda del redireccionador.
6. Ocultar `CydiaSubstrate.framework` de la UI de Tweaks.
7. Convertir los añadidos directos existentes en la rama principal
   (build combinada, feeds, fuente, sync) en parches/módulos `Plus/`.
8. Cambiar el sync a: upstream limpio → aplicar capa Plus → compilar →
   publicar rama generada.
9. Probar en dispositivo el mismo caso que ya funciona hoy (YTLite limpio
   + carpeta asignada) antes de fusionar nada a la rama principal.
10. Solo entonces fusionar `refactor/plus-layer` sobre la principal.

## Criterios de aceptación

- YTLite extraído de una IPA pre-tweaked carga sobre la misma versión limpia.
- AutoFlex y cualquier tweak simple cargan igual en global y por app.
- Combinar YTLite + otro tweak en una carpeta carga ambos.
- Desactivar un dylib concreto no afecta al resto de la carpeta.
- Al actualizar la app a una versión posterior, los tweaks siguen en su
  carpeta y se cargan sin PC ni re-parcheo, si son compatibles.
- Desactivar la carpeta devuelve la app a comportamiento original.
- Ninguna extracción sobrescribe otra carpeta sin confirmación.
- `CydiaSubstrate.framework` no aparece como tweak desactivable.
