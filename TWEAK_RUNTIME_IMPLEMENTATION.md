# Tweak Runtime Adapter — documento de implementación

Rama: `experimental/tweak-runtime-adapter` (creada desde
`agent/upstream-and-own-feed`).

**REGLA:** todo el trabajo de este documento ocurre SOLO en esta rama. La rama
`agent/upstream-and-own-feed` no se toca hasta que las pruebas pasen. Cuando
pase, se fusiona esta rama sobre esa.

No es un documento de ideas: es una guía de ejecución con rutas, líneas y
código concreto. Todo lo aquí citado fue verificado en el código el 2026-12-11.

---

## 1. Objetivo

Permitir que LiveContainer importe un `.deb` de tweak, extraiga sus dylibs,
parchee sus rutas para que usen el Substrate/ElleKit **compartido** que ya
carga LiveContainer, los firme y los cargue dinámicamente al iniciar una app
huésped. Sin TrollStore, sin jailbreak, sin root. Debe funcionar en iOS 26.

---

## 2. Causa raíz confirmada

Archivo real analizado: `InApp.dylib` (Theos rootful, FAT armv7+arm64, sin
firma CMS):

```
LC_ID_DYLIB:    /Library/MobileSubstrate/DynamicLibraries/InApp.dylib
LC_LOAD_DYLIB:  /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate
LC_LOAD_DYLIB:  /usr/lib/libobjc.A.dylib
LC_LOAD_DYLIB:  /System/Library/Frameworks/Foundation.framework/Foundation
LC_LOAD_DYLIB:  /usr/lib/libstdc++.6.dylib
LC_LOAD_DYLIB:  /usr/lib/libSystem.B.dylib
```

CydiaSubstrate embebido en LiveContainer:

```
Resources/Frameworks/CydiaSubstrate.framework/CydiaSubstrate
LC_ID_DYLIB: @rpath/CydiaSubstrate.framework/CydiaSubstrate
```

`TweakLoader.m:111` carga ese framework con `RTLD_LAZY | RTLD_GLOBAL`.
`TweakLoader.m:23` carga cada tweak con `RTLD_LAZY | RTLD_GLOBAL`.

dyld empareja imágenes por **install name**. El tweak pide
`/Library/...CydiaSubstrate`, que no coincide con
`@rpath/CydiaSubstrate.framework/CydiaSubstrate`, así que dyld busca un
archivo en disco, no existe, y el tweak falla:

```
Library not loaded: /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate
```

**Conclusión:** no hace falta copiar Substrate dentro de cada app. Ya está
cargado en memoria. Falta parchear el `LC_LOAD_DYLIB` del tweak para que pida
el mismo install name.

---

## 3. Código existente que DEBE reutilizarse (no reescribir)

| Qué | Archivo : líneas | Uso en la implementación |
|---|---|---|
| `extract()` + libarchive | `LiveContainerSwiftUI/Utilities/unarchive.m:29-111`, `unarchive.h:3`, `archive.h`, `archive_entry.h`, `libarchive.tbd` en `LiveContainer.xcodeproj/project.pbxproj:14,153,300,387` | Extraer `.deb` (`ar`) y su `data.tar.*`. `archive.h:447` `format_ar`, `:459` `format_tar`, `:425-443` filtros gzip/xz/zstd/bzip2 |
| `LCParseMachO` | `LiveContainer/LCMachOUtils.m:242-273` | Iterar slices; filtra `CPU_TYPE_ARM64` (ignorar armv7) |
| `insertRPathCommand` | `LCMachOUtils.m:97-105` | Añadir `@loader_path/..` |
| `LCPatchAddRPath` | `LCMachOUtils.m:107-110` | Ya añade `@executable_path/../../Tweaks` y `@loader_path` |
| Reescritura de `LC_LOAD_DYLIB` | `LCMachOUtils.m:198-200` (`strcpy` sobre `dylib.name.offset`) | Patrón para cambiar el path de CydiaSubstrate |
| Neutralizar load command | `LCMachOUtils.m:227` (`cmd = 0x114515`) | Patrón si el path nuevo no cabe |
| `insertDylibCommand` | `LCMachOUtils.m:58-79` | Insertar command nuevo si el viejo no cabe |
| Cálculo de espacio libre | `LCMachOUtils.m:179-185` | Comprobar hueco hasta `__text` |
| ARM64e fixup | `LCMachOUtils.m:275-326` | Antes de firmar |
| `checkCodeSignature` | `LCMachOUtils.m:525-566` | Evitar re-firma innecesaria |
| `LCUtils.signTweaks` | `LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift:13-89` | Firmar dylibs/frameworks extraídos |
| `CodeSigner` | `LiveContainerSwiftUI/codesign/CodeSigner.m:117-216` | Firma real con `rename` para invalidar caché |
| Layout de tweaks | `LiveContainer/LCBootstrap.m:426-446` | `Tweaks/` global o `LCTweakFolder/` por app, symlink `TweakLoader.dylib`, sufijo `.disabled` |
| Carga de tweaks | `TweakLoader/TweakLoader.m:7-57,79-149` |Destino final: global (`:117-134`) y por app (`:136-141`) |
| Resolución `@loader_path` | `LiveContainer/Tweaks/Dyld.m:598-608` | `dladdr` del caller; NO resuelve `/Library/...` |
| Red | `LiveContainerSwiftUI/Views/AppList/LCDownloadView.swift:35-66,150-182` (URLSession background + delegate) y `LCAltStoreSourcesView.swift:322-348` (data + JSONDecoder) | Descargar `.deb` y `Packages.gz` |
| `UTType.deb` | `LiveContainerSwiftUI/Utilities/Shared.swift:191` | Ya declarado, sin uso |

**No usar ChOma** (no está vendorado; `README.md:192` solo lo menciona como
TODO). **No copiar código de TrollFools** (depende de insert_dylib + ChOma +
TrollStore). Solo se reutiliza la técnica de `install_name_tool -change`.

---

## 4. Código NUEVO mínimo a escribir

### 4.1 `LCReplaceDylibPath` en `LiveContainer/LCMachOUtils.m` (+ declaración en `.h`)

Firma sugerida:

```c
// Devuelve 0 si OK, 1 si el command no existe, 2 si no cabe y no se pudo insertar.
int LCReplaceDylibPath(const char *machoPath,
                       const char *oldPathFragment,
                       const char *newPath);
```

Algoritmo:

1. Usar `LCParseMachO(machoPath, false, callback)`.
2. En el callback, recorrer load commands como `LCPatchExecSlice` (`:140-178`).
3. Para cada `LC_LOAD_DYLIB` / `LC_LOAD_WEAK_DYLIB` / `LC_REEXPORT_DYLIB`,
   leer `dylib.name.offset` y comparar con `strstr(name, oldPathFragment)`.
4. Si el path nuevo cabe en `cmdsize - sizeof(struct dylib_command)`:
   `bzero` el área del nombre y `strcpy` el nuevo (patrón `:198-200`).
5. Si no cabe: guardar el viejo `cmd`, poner `cmd = 0x114515` (patrón `:227`) e
   insertar un `LC_LOAD_DYLIB` nuevo con `insertDylibCommand(...)` (`:58-79`),
   comprobando espacio con el cálculo de `:179-185`.
6. Llamar `msync` ya lo hace `LCParseMachO`.
7. Solo actuar sobre slices `CPU_TYPE_ARM64` (el FAT del ejemplo tiene armv7
   que debe ignorarse).

### 4.2 Llamada al parche en `startInstallTweak`

Archivo: `LiveContainerSwiftUI/Views/LCTweaksView.swift:366-385`.

Hoy hace:

```swift
let toPath = self.baseUrl.appendingPathComponent(fileUrl.lastPathComponent)
try fm.moveItem(at: fileUrl, to: toPath)
LCParseMachO((toPath.path as NSString).utf8String, false) { path, header, _, _ in
    LCPatchAddRPath(path, header);
}
```

Cambiar a: después del `moveItem`, si `isTweak` (`.dylib`) o es ejecutable de
`.framework`, ejecutar:

```swift
LCReplaceDylibPath(toPath.path,
                   "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
                   "@rpath/CydiaSubstrate.framework/CydiaSubstrate")
LCReplaceDylibPath(toPath.path,
                   "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
                   "@rpath/CydiaSubstrate.framework/CydiaSubstrate")
```

Y mantener `LCPatchAddRPath`. Añadir `@loader_path/..` vía
`insertRPathCommand` solo si `LCPatchAddRPath` no lo cubre para el caso
`@rpath`.

Declarar `LCReplaceDylibPath` en el bridging header
(`LiveContainerSwiftUI/LiveContainerSwiftUI-Bridging-Header.h`, donde ya está
`unarchive.h` en `:12`).

### 4.3 Importador `.deb` — nuevo `LiveContainerSwiftUI/Utilities/TweakDebImporter.swift`

Responsabilidades:

1. Recibir `URL` de un `.deb`.
2. Extraer con `extract(path, tempDir, progress)` (`unarchive.m:29-111`) a un
   directorio temporal.
3. Localizar `debian-binary`, `control.tar.*` y `data.tar.*`.
4. Extraer `control.tar.*` a otro subdirectorio temporal y leer `./control`
   (o `DEBIAN/control`).
5. Parsear campos: `Package`, `Version`, `Architecture`, `Depends`,
   `Conflicts`, `Provides`, `Description`.
6. Extraer `data.tar.*` a otro subdirectorio.
7. Recorrer recursively y recoger `.dylib` y `*.framework`.
8. Para cada binario: aplicar 4.1 + `LCPatchAddRPath` + fixup ARM64e.
9. Mover a `self.baseUrl` (carpeta `Tweaks/` o `LCTweakFolder`), creando
   `LCTweakItem` (`LCTweaksView.swift:12-24`).
10. Llamar `LCUtils.signTweaks` al carpeta destino.

Seguridad en `extract()` (antes de usarla con `.deb`): rechazar entradas con
`..`, paths absolutos y symlinks que salgan de `extractionPath`. Hoy no lo
hace (`unarchive.m:84-87`).

### 4.4 Resolutor de dependencias — `TweakDependencyResolver.swift`

- Parser de `Depends:` estilo dpkg simple: separar por `,`, quitar versiones
  entre paréntesis, ignorar alternativas `|` o tomar la primera.
- Comparación de versionessimple (split por `.`, `-`, `:`; numérico).
- Resolución contra un repo: descargar `Packages` o `Packages.gz` con
  `URLSession` (`LCDownloadView.swift:35-66`), descomprimir con libarchive,
  parsear bloques separados por línea en blanco con el mismo parser de
  `control`. `Packages.gz` de Havoc responde 200 (verificado).
- Mostrar "dependencia no satisfecha" en vez de fallar silenciosamente.
- `ios-repo-updates.com` es un índice web, no un repo apt: útil como buscador
  para el usuario, NO como fuente de `Packages.gz`. El repo real es, por
  ejemplo, `https://havoc.app/Packages.gz`.

### 4.5 UI

- Activar `.deb` en `LCTweaksView.swift:214`:
  `types: [.dylib, .lcFramework, .deb]` (el `UTType.deb` ya existe en
  `Shared.swift:191`).
- En `startInstallTweak`, branching por extensión: `.deb` → `TweakDebImporter`,
  `.dylib`/`.framework` → camino actual.
- Borrar el comentario engañoso `// handle deb file` (`:372`).
- Mostrar nombre/versión del `control` en el `LCTweakItem`.
- Desinstalación limpia: quitar dylib/framework y su entrada; no tocar otros
  tweaks.

---

## 5. Tareas ordenadas (checklist para el agente)

- [x] T1. Añadir `LCReplaceDylibPath` en `LCMachOUtils.m/.h` + bridging header.
  **Aceptación:** `InApp.dylib` pierde el `LC_LOAD_DYLIB` `/Library/...` y
  gana `@rpath/CydiaSubstrate.framework/CydiaSubstrate` (verificar con el
  parser Python de load commands usado en el análisis).
- [x] T2. Llamar a `LCReplaceDylibPath` desde `startInstallTweak` para `.dylib`
  y ejecutables de `.framework`. **Aceptación:** un tweak simple importado
  ya no da el error `Library not loaded`.
- [x] T3. Endurecer `extract()`: path traversal / symlinks / códigos de error.
  **Aceptación:** un `.deb` con `../` no escapa del directorio temporal.
- [x] T4. `TweakDebImporter`: extraer `ar` → `control.tar` → `data.tar`,
  recolectar dylibs, aplicar T1/T2, mover a `Tweaks/`, firmar.
  **Aceptación:** importar un `.deb` de prueba show dylibs activos en la UI.
- [x] T5. Parser de `control` + `Depends` + resolutor contra `Packages.gz`.
  **Aceptación:** mostrar dependencias y descargar un `.deb` desde Havoc.
- [x] T6. Firma recursiva de dylibs anidadas en frameworks.
  **Aceptación:** `checkCodeSignature` true en todos los binarios.
- [x] T7. Perfiles por app + rollback + errores específicos.
  **Aceptación:** desactivar/activar/revertir sin afectar otros tweaks.

---

## 6. Pruebas

1. `InApp.dylib` importado desde Archivos → Tweak tab → activar en una app
   huésped → **no debe aparecer** el error de CydiaSubstrate.
2. Un `.dylib` simple propio con `LC_LOAD_DYLIB` rootful → se carga.
3. Un `.deb` simple → se extrae, se parchea, se firma y se carga.
4. Un tweak con `Depends:` → se muestra la dependencia; si está en el repo,
   se descarga.
5. App sin tweak → comportamiento idéntico al actual.

---

## 7. Prohibido

- Modificar `agent/upstream-and-own-feed` hasta que todo pase.
- Copiar código de TrollFools/TrollTools (licencias/distinto entorno).
- Añadir ChOma o cambiar el parser MachO.
- Meter CydiaSubstrate dentro de cada app.
- Revocar certificados: la firma OTA usa `MaxCertsBehavior::Error` y el
  certificado activo del dispositivo (trabajo ya hecho en `VPS/ota-sign`).

---

## 8. Criterio para fusionar a la rama actual

- T1–T7 pasan.
- Cero impacto en instalación de apps, actualizaciones, SideStorePlus, fuentes
  o firma OTA.
- `git diff` revisado; ningún archivo de la rama actual se modifica en el
  merge excepto los del pipeline de tweaks.

- [x] T8. Conservación completa de paquetes (.framework/.bundle/recursos) en el importador .deb.
- [x] T9. Extractor desde el menú contextual de la app: crea/asigna carpeta, pregunta si existe (reemplazar con respaldo / crear nueva), parchea, firma y verifica.
