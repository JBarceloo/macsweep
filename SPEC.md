# Especificación del Proyecto — MacSweep

> **Estado:** Fases 0–5 implementadas. Pendiente la verificación en vivo que se indica en §7 (31 dic 2026)  
> **Nombre:** **MacSweep**  
> **Idioma de la interfaz:** 100% Español  
> **Plataforma objetivo:** macOS 15+ (Apple Silicon) y macOS 13+ (Intel, p. ej. iMac de 2017)  
> **Lenguaje y toolchain:** Blood `0.0.28` (`toolchain: "0.0.28"`) + puente nativo mínimo en Objective-C (`Foundation` / `AppKit` / `Security`)  
> **Ubicación:** raíz del proyecto, publicado en un repositorio público de GitHub.

---

## 1. Problema y objetivo

En macOS, la categoría **"Datos del sistema"** de *Ajustes del Sistema → Almacenamiento* suele acumular decenas de gigabytes sin explicar qué contiene. Además, arrastrar una aplicación a la Papelera solo borra el paquete `.app` y deja atrás cachés, contenedores, soporte de aplicación, agentes de arranque y preferencias.

**MacSweep** es una aplicación nativa para macOS escrita en Blood que:

1. **Escanea todo el volumen de datos** reutilizando el motor rápido de `leech` (`getattrlistbulk`, dedup de clones APFS/hardlinks, respeto estricto a archivos `DATALESS` de iCloud) adaptado a Blood `0.0.28`.
2. **Explica en qué se va el espacio con cuentas honestas** —desglosando "Datos del sistema" en categorías mutuamente excluyentes que cuadran con el uso real del volumen Data— mediante una **interfaz sencilla para personas no técnicas** (sin treemaps, sin 3D, sin jerga).
3. **Permite limpiar cachés con seguridad**, explicando claramente que mover a la Papelera todavía ocupa espacio hasta vaciarla.
4. **Desinstala aplicaciones junto con sus archivos relacionados**, permitiendo elegir entre **conservar ajustes y datos** o **eliminar todo**, con detección real de apps de `root`, firma/entitlements (`application-groups`), componentes de arranque (`LaunchAgents`) y protección contra falsos positivos.

---

## 2. Principios de diseño (UX para personas no técnicas)

- **Lenguaje humano por defecto:** nada de rutas crudas, `bundle ID`, "espacio purgable" ni "instantáneas APFS" en primer plano; los detalles técnicos viven bajo un desplegable opcional *"Ver detalles"*.
- **Honestidad sobre el espacio liberado:**
  - Tres estados explícitos en toda la app: **Seleccionado → En la Papelera (aún ocupa) → Liberado**.
  - Estimaciones siempre expresadas como **"hasta X,X GB"** (por clones APFS e instantáneas locales).
  - Tras mover elementos a la Papelera, el tamaño pasa a sumarse a la categoría **Papelera**, se re-mide el disco y se muestra el aviso **"Falta un paso: vacía la Papelera"** con botón para abrirla en Finder.
- **Permisos antes de escanear (sin cascadas de alertas):** antes del primer escaneo completo se comprueba el estado de *Acceso total al disco* (TCC) mediante una lectura de prueba, evitando que macOS lance decenas de ventanas de permiso o se bloquee al listar `~/Library/Containers`.
- **Seguridad conservadora (cero sorpresas):**
  - Nunca se usa `rm -rf`; todo pasa por la Papelera de macOS.
  - Todo elemento ambiguo o compartido entre varias apps se conserva por defecto.
  - Archivos y cachés: se marcan con casillas y se mueven con un clic, sin diálogo, porque se puede **Deshacer**. Desinstalar una app sí pide confirmación, con un resumen agrupado y rutas desplegables.
  - Todo lo movido queda en un registro local.
- **Aspecto «Grafito»:** gris y menta, en claro y oscuro según el modo del Mac (también si cambia con la app abierta). Tarjetas redondeadas, un color fijo por categoría y poco texto. El rojo se reserva para confirmar una desinstalación.
- **Accesibilidad básica desde el inicio:** navegación por teclado, etiquetas para VoiceOver, buen contraste (tema claro/oscuro sincronizado con macOS) y tamaño mínimo de ventana (`960×640` pt).

---

## 3. Pantallas y flujos de usuario

Ventana nativa macOS (`1120×740` pt, mínimo `960×640` pt) con tema automático claro/oscuro del sistema y barra lateral fija con **5 vistas** (las cuatro siguientes y **Historial**, §3.5) y el espacio libre. **Reescanear** está en el Resumen y en el Explorador:

### 3.0. Pantalla inicial / Banner de permisos (antes de escanear)
Si MacSweep detecta que no tiene *Acceso total al disco*:
- Ofrece dos caminos claros antes de lanzar el escaneo completo:
  1. **"Dar acceso completo"** (recomendado): explica en 2 frases por qué hace falta y abre *Ajustes del Sistema → Privacidad y seguridad → Acceso total al disco*, con botón *"Ya lo activé, escanear"*.
  2. **"Hacer análisis parcial"**: escanea solo lo accesible sin disparar carpetas protegidas por TCC que bloquean el listado.
- Durante y después del escaneo, MacSweep separa claramente **"carpetas que requieren tu permiso"** de **"carpetas reservadas por macOS"** (por ejemplo, subcarpetas exclusivas de `root` en `/private/var`), para que el aviso de permisos desaparezca de verdad cuando el usuario concede acceso.

### 3.1. Resumen (*"¿Dónde está mi espacio?"*)
- **Cabecera:** el espacio libre en grande y una barra con todo el disco, un color por categoría. Al pasar el puntero se nombra cada tramo; al pulsarlo se abre en el Explorador.
- **Contabilidad real del disco (dos niveles claros):**
  - **Nivel disco completo:** `Espacio usado = Volumen de datos (tu Mac) + macOS y volúmenes del sistema` (System, Preboot, Recovery — no atribuidos falsamente a permisos ni snapshots).
  - **Nivel volumen de datos (suma exacta = 100% del volumen Data):** tabla única de categorías **mutuamente excluyentes** (ver §4.3), donde cada byte cae exactamente en una sola categoría:
    1. **Aplicaciones**
    2. **Tus archivos** (Documentos, Escritorio, Fotos, Vídeos, Música, Descargas y las demás carpetas visibles de tu carpeta personal, como `~/Developer`)
    3. **Datos y archivos de aplicaciones** (`~/Library`, `/Library`, contenedores y cachés — con sub-resaltado de cuánto corresponde a *"Cachés limpiables"*, mostrado como subconjunto, nunca sumado dos veces)
    4. **Otros usuarios y carpetas compartidas** (`/Users/<otros>`, `/Users/Shared`)
    5. **Sistema y archivos técnicos** (`/private/var`, carpetas ocultas de herramientas, etc.)
    6. **Papelera** (`~/.Trash`)
    7. **No hemos podido identificarlo** (`usado real del volumen Data − suma escaneada`, sin inventar la causa).
  - **Notas informativas (nunca sumadas como segmento):**
    - Si macOS reporta espacio purgable significativo: nota *"macOS indica que puede liberar hasta X GB automáticamente si hace falta"* (con detalle opcional).
    - Si existen instantáneas locales de Time Machine (`tmutil listlocalsnapshots /`): nota *"Hay N copias locales de Time Machine"* (sin inventar tamaños en GB).
    - Nota breve explicando que la cifra de "Datos del sistema" puede diferir de *Ajustes del Sistema* por la forma en que macOS agrupa archivos.
- **«En qué se va»:** las categorías con su tamaño, su porcentaje real de tus datos y su barra. Cada una abre el Explorador; la Papelera, el Historial.
- **Limpieza rápida:** *"X,X GB para limpiar sin riesgo"* lleva a Limpieza con lo seguro ya marcado.
- **«Archivos más pesados»:** los 5 mayores (más de 100 MB) que se pueden quitar, con casilla.

### 3.2. Explorador
- **«Carpetas»:** empieza en las categorías y se entra hasta cada carpeta, de mayor a menor, con botón **Atrás**, icono de Finder, nombre humano, barra y **"Mostrar en Finder"**. Las rutas, tras «Ver rutas».
- **«Más grandes»:** archivos de más de 100 MB de todo el disco, filtrables por tipo.
- **Qué se puede marcar** (`AppState.pick`; `safety.user_file_block` lo vuelve a comprobar antes de mover):
  - **Casilla:** archivos y carpetas dentro de tu carpeta personal, y las cachés de §3.3.
  - **Solo abrir:** Escritorio, Documentos, Descargas, Fotos, Vídeos, Música, Cachés… nunca se mueven enteras.
  - **Candado con motivo:** lo de macOS y otras cuentas, `~/Library`, archivos ocultos, la fototeca, piezas internas de un paquete, lo que no se pudo leer entero y lo que contenga MacSweep. Las apps ofrecen **"Desinstalar…"**.
  - Un análisis cancelado lo bloquea todo.

### 3.2.1. Bandeja inferior (común a todas las secciones salvo Desinstalar)
- Una sola selección, que se conserva al cambiar de sección. Marcar una carpeta absorbe lo marcado dentro: nada cuenta dos veces.
- *"3 elementos · 19 GB / Al vaciar la Papelera: hasta 203 GB libres"* con **Quitar** y **Mover a la Papelera**.
- Después: *"19 GB en la Papelera"* con **Deshacer** y **Abrir Papelera** (detecta sola cuando se vacía), y los motivos de lo que no se pudo mover.
- **Deshacer** devuelve el último movimiento. Comprueba que lo que hay en la Papelera es lo mismo (`dev`/`ino`) y nunca pisa algo con el mismo nombre (`renamex_np` con `RENAME_EXCL`). Necesita Acceso total al disco y no cubre las desinstalaciones.

### 3.3. Limpieza de cachés
Lista **propia y conservadora** (no reutiliza `Kind.drains()` de `leech`, que incluía modelos de IA y `node_modules`):
- **Grupo 1 — Seguro de limpiar** (marcables con un clic):
  - Cachés de usuario en `~/Library/Caches/<app>` (excluyendo `com.apple.*`, carpetas en uso por apps actualmente abiertas salvo que se cierren, y carpetas que contengan bases de datos o configuraciones conocidas).
  - Registros antiguos en `~/Library/Logs/<app>`.
  - Cachés conocidas regenerables de navegadores (`Cache_Data`, `Code Cache`, `GPUCache`) cuando el navegador está cerrado.
- **Grupo 2 — Revisar antes de limpiar** (desmarcados por defecto, con explicación clara):
  - Instaladores `.dmg` y `.pkg` en `~/Downloads`.
  - Cachés de `~/Library/Caches` pertenecientes a apps actualmente abiertas (pide cerrar la app o las omite).
  - `Saved Application State` (explicando que solo guarda ventanas abiertas, no es caché pesada).
  - Papelera (botón directo *"Abrir Papelera en Finder"*).
- **Excluidos explícitamente de limpieza automática en v1:** `CacheStorage` (puede guardar datos offline de apps web), `~/Library/Mobile Documents`, `SyncedPreferences`, `/Library/Caches` (salvo aviso "Mostrar en Finder"), modelos de IA y carpetas de desarrollo (`node_modules`, `target`, `DerivedData`).
- **Ejecución:** desde la bandeja inferior (§3.2.1). Las cachés de apps abiertas se omiten y se dice cuáles.

### 3.4. Desinstalar aplicaciones (*App Cleaner*)
Módulo seguro para eliminar una app y sus restos:
- **Panel izquierdo (lista virtualizada de apps):**
  - Escanea `/Applications` y `~/Applications` (hasta 2 niveles, omitiendo apps de sistema en `/System/Applications`, symlinks hacia otras ubicaciones tratados con cautela, apps de iPhone/iPad en Apple Silicon con estructura `WrappedBundle`, y excluyendo al propio **MacSweep**).
  - Buscador instantáneo y ordenación por **Tamaño aprox. (app + restos)** o **Nombre** (solo mostrar fecha de último uso si se consulta `kMDItemLastUsedDate`, nunca usando `mtime` del bundle como "último uso").
  - Muestra icono real de la app (`v.icon`), versión y tamaño aproximado (*"aprox. X,X GB"*).
- **Panel derecho (detalle y desinstalación):**
  - **Detección de casos especiales antes de permitir acción:**
    - **App abierta:** detecta la app y sus procesos auxiliares; ofrece **"Cerrar app"** con espera controlada y timeout (sin `kill -9` forzado; si el usuario cancela el cierre por cambios sin guardar, detiene la desinstalación).
    - **App con desinstalador oficial o extensiones de sistema** (antivirus, VPN, clientes corporativos como FortiClient, Adobe Creative Cloud, etc., o archivos con flag inmutable `schg`): avisa claramente y remite al desinstalador oficial en lugar de intentar un borrado parcial.
    - **App propiedad de `root` u otro usuario** (muy habitual: Office, Teams, Xcode, apps de App Store): se marca claramente antes de pulsar desinstalar y se gestiona según la estrategia definida en §4.4 (mover primero la `.app`; **nunca tocar los restos si la `.app` no pudo moverse**).
    - **Múltiples copias con el mismo `bundle ID`:** si existen dos copias instaladas de la misma app, solo permite eliminar la copia `.app` seleccionada y **no toca los datos compartidos**.
  - **Dos modos excluyentes y claros (sustituyendo el antiguo toggle ambiguo):**
    1. **`(•) Eliminar todo` *(por defecto)*:**
       - Elimina la **Aplicación (`.app`)**, **Componentes de arranque** (`LaunchAgents` tras `launchctl bootout`), **Cachés** y los **Ajustes, datos y contenedores** exclusivos de esta app.
       - Muestra un aviso claro antes de confirmar: *"Se moverá la aplicación junto con sus datos y ajustes a la Papelera (puede incluir sesiones, chats locales o partidas guardadas)."*
    2. **`( ) Conservar mis ajustes y datos`:**
       - Elimina únicamente la **Aplicación (`.app`)**, **Componentes de arranque** y **Cachés** regenerables (incluyendo subcarpetas de caché conocidas dentro de `Containers` / `Application Support`).
       - Conserva intactos `Preferences`, `Application Support` (donde apps como VS Code, Obsidian o apps Electron guardan sus ajustes y licencias), `Containers/.../Data/Library/Preferences` y `Group Containers`.
  - **Desglose en 4 grupos desplegables** (cada elemento muestra el **motivo** por el que se detectó, p. ej. *"Coincide con el identificador de la app"* o *"Solo coincide por nombre"*):
    1. **Aplicación** (`.app`, siempre seleccionada).
    2. **Componentes de arranque** (`~/Library/LaunchAgents/...` verificados por `Label`/`Program`, seleccionados en ambos modos; `/Library/LaunchAgents`, `/Library/LaunchDaemons`, `/Library/PrivilegedHelperTools` mostrados con aviso de administrador / desinstalador oficial).
    3. **Cachés y temporales** (seleccionados en ambos modos).
    4. **Ajustes y datos de la app** (`Preferences`, `Application Support`, `Containers`, `Group Containers` exclusivos — **seleccionados** en Modo 1 *Eliminar todo*, **conservados** en Modo 2 *Conservar mis ajustes y datos*).
    - Las coincidencias encontradas **solo por nombre** aparecen siempre **desmarcadas por defecto** con etiqueta explicativa.
  - **Confirmación explícita y ejecución:**
    - Diálogo de confirmación obligatorio (*"¿Seguro que quieres eliminar `<App>`?"*) con resumen agrupado de lo que irá a la Papelera y, en Modo 2, confirmación explícita de qué carpetas de ajustes/datos se conservan.
    - Orden estricto de ejecución:
      1. Cerrar/verificar que la app no está ejecutándose.
      2. Descargar `LaunchAgents` de usuario con `launchctl bootout gui/<uid>/<label>`.
      3. Mover primero la `.app` a la Papelera; **si falla, abortar inmediatamente sin borrar ningún resto**.
      4. Mover el resto de elementos aprobados deduplicando rutas anidadas y reportando cualquier fallo parcial.
      5. Registrar la operación en el historial local y mostrar *"Falta un paso: vacía la Papelera"*.

### 3.5. Historial
Lo que MacSweep movió a la Papelera (leído de `history.jsonl` en el worker): fecha, nombre humano, tamaño y estado (en la Papelera, devuelto con «Deshacer», ya no está, o desconocido), con **"Mostrar en Finder"** solo para lo que sigue allí. Las rutas para restaurar a mano, tras «Ver rutas». Una línea dañada del registro se salta.

---

## 4. Arquitectura técnica

### 4.1. Estructura en la raíz del proyecto
El proyecto vive en la raíz del repositorio. La carpeta de referencia `leech/` se eliminó al terminar la implementación; su licencia se conserva en `THIRD-PARTY-LICENSES.txt`:

```text
app-cleaner/
├── SPEC.md
├── package.blood            # Package { name: "macsweep", toolchain: "0.0.28", src: "src", ... }
├── package.lock
├── src/
│   ├── main.blood           # Entrada, ui.app.Runner, coordinación de workers y canales
│   ├── scan.blood           # Motor de escaneo macOS (portado de leech/scan.blood)
│   ├── disk.blood           # Árbol compacto, merge (5 ms/frame), consultas y recálculo
│   ├── volume.blood         # Contabilidad APFS: volumen Data vs contenedor, purgable, snapshots
│   ├── categories.blood     # Tabla única de categorías mutuamente excluyentes + reglas de caché
│   ├── apps.blood           # Descubrimiento de apps, firma/entitlements, matcher seguro
│   ├── safety.blood         # Nuevo módulo: raíces permitidas, plan inmutable, anti-symlink, Papelera
│   ├── log.blood            # Registro local de elementos movidos a la Papelera
│   ├── state.blood          # Estado puro de UI y máquinas de estado (permisos, escaneo, desinstalación)
│   ├── ui_shell.blood       # Barra lateral, tema claro/oscuro, pantallas de permisos y confirmación
│   ├── ui_overview.blood    # Vista Resumen (espacio libre, categorías, archivos pesados)
│   ├── ui_explorer.blood    # Vista Explorador (categorías, carpetas y archivos grandes)
│   ├── ui_caches.blood      # Vista Limpieza de cachés conservadora
│   ├── ui_tray.blood        # Bandeja inferior: selección, movimiento y Deshacer
│   ├── ui_widgets.blood     # Tema «Grafito» y controles propios
│   ├── ui_uninstaller.blood # Vista Desinstalador con modos Conservar / Eliminar todo
│   ├── format.blood         # Formateo en español (GB/MB, porcentajes, textos humanos)
│   └── *_tests.blood        # Tests unitarios (contabilidad, categorías, matcher, conservación, seguridad)
├── native/
│   └── macos.m              # Obj-C ARC: plist, SecCodeCopySigningInformation, volumen APFS,
│                            # tema del sistema, running apps, trashItemAtURL, ajustes TCC, Finder
├── packaging/
│   ├── Info.plist           # Bundle ID estable (ej. com.macsweep.app)
│   └── MacSweep.icns / svg
├── scripts/
│   └── package-macos.sh     # Construye MacSweep.app con firma estable desde Fase 0
└── THIRD-PARTY-LICENSES.txt # Licencia MIT de Leech (código adaptado)
```

> **Nota sobre licencia:** Al adaptar partes de `scan.blood` y `disk.blood` de `leech`, se conservará el aviso de licencia MIT correspondiente.

### 4.2. Interfaz con Blood `0.0.28` (`pkg/ui`)
- **Bucle de eventos:** usar **`ui.app.Runner`** (no `ui.app.run`, que fija tema oscuro y no integra bien workers, ni el bucle manual `Window`+`Scene` de `leech`), combinando `Shell.every` / `Shell.fd` con canales `Job` / `Done` y fusión de lotes con presupuesto de `5 ms` por frame.
- **Tema del sistema:** pequeña función nativa en `native/macos.m` para leer el tema claro/oscuro de macOS (`NSApp.effectiveAppearance` / `AppleInterfaceStyle`).
- **Componentes nativos de `pkg/ui`:**
  - `v.icon` para iconos reales de apps y SF Symbols (sin código nativo manual para iconos).
  - `ui.kit` para diálogos, casillas, acordeones, pestañas y barras de progreso.
  - `v.list` con virtualización **desde la Fase 2** para todas las listas de carpetas, archivos y aplicaciones.

### 4.3. Contabilidad de volumen y categorías mutuamente excluyentes
- **Uso por volumen (no contenedor):** obtener el uso real del volumen `/System/Volumes/Data` mediante `ATTR_VOL_SPACEUSED` (`getattrlist` sobre el volumen) o `diskutil apfs list -plist`, y separar:
  - `macOS y volúmenes auxiliares = usado_contenedor_apfs − usado_volumen_data`
  - `No hemos podido identificarlo = max(0, usado_volumen_data − suma_escaneada)`
- **Tabla única y ordenada de categorías del volumen Data** (primera coincidencia gana; **test obligatorio**: la suma de todas las categorías coincide exactamente con el total escaneado del volumen Data):
  1. `Papelera`: `~/.Trash`
  2. `Aplicaciones`: `/Applications`, `~/Applications`
  3. `Tus archivos`: `~/Desktop`, `~/Documents`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music`, `~/Public`, cualquier otra carpeta visible de `~`, `~/Library/Mobile Documents`, `~/Library/CloudStorage`
  4. `Datos y archivos de apps`: `~/Library/*`, `/Library/*` (sub-etiquetando aparte las cachés limpiables para mostrarlas como subconjunto en el Resumen sin doble conteo)
  5. `Otros usuarios`: `/Users/<otros>`, `/Users/Shared`
  6. `Sistema y archivos técnicos`: todo lo demás bajo `/System/Volumes/Data` (`/private/var`, carpetas ocultas en `~`, `/opt`, `/usr/local`, etc.)

### 4.4. Nuevo módulo de seguridad y autorización (`safety.blood`)
A diferencia de `leech/bulk.blood` (que bloquea `library`, `applications`, `.app`, carpetas con symlinks, carpetas sin `EntryId` y archivos `< 1 MB`), MacSweep implementa un **módulo de seguridad propio**:
- **Plan inmutable de eliminación:** cada operación genera una lista inmutable de `{ruta, tipo, dev, ino, ámbito, categoría, motivo}` antes de mover. El ámbito (cachés, archivos propios o desinstalación) decide qué rutas se autorizan.
- **Deduplicación de rutas anidadas:** antes de ejecutar, eliminar cualquier ruta hija cuya carpeta padre ya esté en el plan (evita errores y evita que `Disk.remove` reste el espacio dos veces).
- **Verificación puntual (`lstat`) para todo elemento** (incluidos archivos `< 1 MB` como `.plist` en `~/Library/Preferences`, que `BIG_FILE` no indexa en `Disk`).
- **Validación de identidad y symlinks:**
  - Comprobar que ningún componente padre hasta la raíz permitida es un enlace simbólico.
  - Verificar `dev`, `ino` y tipo (`dir`/`file`) antes de mover — **sin exigir `mtime` idéntico** en apps ni cachés activas, donde un cambio menor de timestamp no invalida el elemento.
  - Documentar explícitamente que existe una ventana TOCTOU residual inherente a mover por ruta.
- **Mecanismo único de Papelera:** usar **`NSFileManager trashItemAtURL:resultingItemURL:error:`** desde `native/macos.m` (devuelve errores `NSError` claros y la ruta final dentro de `.Trash` para el registro local).
- **Apps propiedad de `root` / permisos elevados (flujo automático vía Finder):**
  - Para apps de usuario normales, `NSFileManager trashItemAtURL:` mueve directamente la `.app` a la Papelera tras el diálogo *"¿Seguro que quieres eliminar…?"*.
  - Para apps propiedad de `root` (Office, Teams, Xcode, Numbers, etc.), tras la misma confirmación explícita, MacSweep delega automáticamente el borrado a **Finder vía Apple Events** (`tell application "Finder" to delete POSIX file ...`), de forma que macOS muestra su diálogo nativo de Touch ID / contraseña y mueve la app directamente a la Papelera del usuario sin salir de MacSweep.
  - Esto se valida en **Fase 0**; si el usuario deniega el permiso de Automatización de Finder (o en casos con flag inmutable `schg` / desinstalador oficial), se cae limpiamente a **"Mostrar en Finder"** y se detecta su eliminación para limpiar los restos después.

### 4.5. Motor de emparejamiento del Desinstalador (`apps.blood` + `native/macos.m`)
- **Metadatos nativos por app:**
  - Leer `Contents/Info.plist` (y `WrappedBundle` si aplica) con `Foundation`.
  - Leer **Team ID** y **`com.apple.security.application-groups`** desde la firma de código con `SecCodeCopySigningInformation` (evita perder grupos como `UBF8T346G9.Office` de Microsoft).
  - Enumerar también los `bundle ID` de extensiones internas (`.appex` en `Contents/PlugIns/` y `Contents/Library/LoginItems/`).
- **Reglas de emparejamiento sin falsos positivos:**
  1. **Coincidencia por identificador:** coincidencia exacta o con delimitador `.` (`<id>` o `<id>.*`), asignando cada archivo/carpeta al **`bundle ID` instalado más largo** que encaje (evita que `com.google.antigravity` capture archivos de `com.google.antigravity-ide` o que Chrome capture Chrome Canary).
  2. **Sufijos conocidos de actualizadores:** reconocer `<bundle_id>.ShipIt` y equivalentes en `Caches`.
  3. **Group Containers:** solo proponer un contenedor de grupo si figura en los entitlements de la app **y ninguna otra app instalada lo declara**.
  4. **Tabla corta de excepciones conocidas de fabricantes** (p. ej. `Google/Chrome`, `Microsoft/...`) verificadas por ruta exacta, nunca por subcadena libre.
  5. **Coincidencia solo por nombre:** únicamente igualdad exacta de nombre (`≥ 4` caracteres, excluyendo nombres genéricos) en `Application Support`, `Caches` y `Logs`, **siempre desmarcada por defecto** y etiquetada como *"Coincide solo por nombre — revísalo"*.
  6. **Exclusiones absolutas:** nunca incluir `com.apple.*`, `~/Library/Mobile Documents`, `~/Library/SyncedPreferences` ni datos compartidos si hay dos copias de la misma app instaladas.
- **Componentes de arranque (`LaunchAgents`):**
  - Leer `Label` y `Program`/`ProgramArguments` de cada plist en `~/Library/LaunchAgents` y verificar que apunta a la `.app` o su `bundle ID`.
  - Ejecutar `launchctl bootout gui/<uid>/<label>` antes de mover el plist a la Papelera.
  - Detectar elementos en `/Library/LaunchAgents`, `/Library/LaunchDaemons`, `/Library/PrivilegedHelperTools` o extensiones del sistema para avisar al usuario (y remitir al desinstalador oficial cuando existan).

### 4.6. Actualizador (`update.blood` + `native/update.m` + `ui_update.blood`)
- **Publicación estática:** `latest.json`, `latest.json.sig` y `MacSweep.zip` bajo una dirección HTTPS. Dirección y clave pública van en el Info.plist (firmado), escritas por `package-macos.sh` desde `packaging/update.conf`. Sin ellas no hay red.
- **Autenticidad:** firma ECDSA P-256/SHA-256 sobre los bytes exactos del manifiesto, comprobada antes de interpretarlo. El zip debe coincidir en tamaño y SHA-256. Solo versiones estrictamente más nuevas y compatibles con el procesador y el macOS. Descargas con tope de tamaño y de tiempo. `file:` y bucle local solo con una clave del Info.plist que el empaquetado nunca escribe (pruebas).
- **Instalación:** `ditto` a una carpeta temporal del mismo volumen; el paquete debe ser solo `MacSweep.app`, con su identificador y versión, firma válida, código para este Mac y sin enlaces hacia fuera. Se intercambia con `renamex_np(RENAME_SWAP)`, se vuelve a validar y se deshace si falla. En volúmenes sin intercambio atómico (HFS+) se usan dos renombrados con vuelta atrás, con un instante sin app en la ruta. La versión anterior va a la Papelera. Un proceso de la app nueva espera a que termine la anterior y la abre con `open`, sin intérprete de órdenes.
- **Permisos:** si el paquete nuevo no cumple el requisito designado del instalado (firma ad-hoc), se avisa antes de instalar.
- **Red:** una comprobación silenciosa al abrir la app y las que pida la persona. Si falla, no se dice nada. Nada se descarga ni se instala sin pulsar «Actualizar».
- **Aviso:** un icono de flechas con un punto rojo junto a la versión, solo cuando hay una más nueva y compatible. Sin ella, «Versión X» abre el panel.
- **Límites conocidos:** quien tenga la clave privada puede publicar código; no hay revocación ni rotación de clave. Un servidor malicioso puede ocultar que hay una versión nueva, pero no instalar otra cosa ni una antigua.

---

## 5. Invariantes de seguridad obligatorios

1. **Invariante de conservación (Modo *Conservar mis ajustes y datos*):** ningún elemento en la cola de eliminación puede ser, contener ni estar dentro de una ruta que deba conservarse; **ante ambigüedad, se conserva**. Validado con tests automáticos sobre una app sandbox simulada (`Containers/.../Data/Library/Preferences`), una app Electron simulada (`Application Support/<App>/User/settings.json`) y una suite con `Group Containers` compartidos.
2. **Invariante de orden de desinstalación:** nunca se mueve ningún resto si la `.app` no se movió primero con éxito (o ya no existe).
3. **Invariante de contabilidad:** la suma de todas las categorías del volumen Data más `"No hemos podido identificarlo"` iguala exactamente el espacio usado reportado por el volumen Data (test obligatorio).
4. **Invariante de Papelera:** cero llamadas a borrado destructivo (`unlink`/`rmdir`/`rm -rf`); todo movimiento se registra localmente con fecha, origen y destino en `.Trash`.
5. **Invariante anti-iCloud:** `DATALESS` (`0x4000_0000`) jamás se abre ni se lista.

---

## 6. Plan de implementación por fases

| Fase | Contenido | Condición de salida (verificación obligatoria) |
|---|---|---|
| **Fase 0 — Pruebas de riesgo y base** | Crear `package.blood` (`toolchain: "0.0.28"`, `src: "src"`, aislado de `leech/`), `MacSweep.app` con bundle ID y firma estable desde el día 1, ventana con `ui.app.Runner` + worker, lectura de tema claro/oscuro, detección TCC y prueba controlada de mover app `root` (Finder Apple Events vs flujo "Mostrar en Finder"). | `blood check`/`blood test` en verde sin tocar `leech/`; las 4 pruebas de riesgo pasan o dejan alternativa cerrada. |
| **Fase 1 — Motor de escaneo y contabilidad** | Portar `scan.blood` y `disk.blood` (solo macOS) a Blood `0.0.28`; implementar `volume.blood` (uso real del volumen Data, purgable, conteo de snapshots), `categories.blood` (tabla única excluyente) y `safety.blood`. | La suma de categorías cuadra al 100% con el volumen Data; tests de contabilidad y seguridad en verde. |
| **Fase 2 — Resumen, Explorador y Limpieza** | Pantalla inicial de permisos TCC, barra lateral y tema nativo, Resumen de espacio, Explorador virtualizado (`v.list`) con Archivos grandes y "Mostrar en Finder", Limpieza conservadora de cachés con los 3 estados de Papelera y registro local. | Flujo completo usable sin ayuda técnica; listas fluidas; confirmación y Papelera verificadas con árboles descartables. |
| **Fase 3 — Desinstalador (solo lectura)** | `native/macos.m` (plist, `SecCodeCopySigningInformation`, running apps, `launchctl` inspección), `apps.blood` (matcher completo con prefijo más largo, `.appex`, `Group Containers`, excepciones de fabricante) y vista de inspección en UI mostrando el motivo de cada hallazgo. | Validación manual frente a 15–20 apps reales instaladas en este Mac sin falsos positivos marcados por defecto. |
| **Fase 4 — Desinstalador (con acciones)** | Dos modos excluyentes (*Conservar mis ajustes y datos* vs *Eliminar todo*), cierre ordenado de apps con timeout, `launchctl bootout`, orden estricto `.app` → restos, manejo de apps de `root`/inmutables/desinstaladores oficiales y resultados parciales. | Tests automáticos de conservación pasando con app sandbox, app Electron y suite compartida; pruebas de fallo parcial. |
| **Fase 5 — Pulido y empaquetado final** | Accesibilidad (VoiceOver, teclado, contraste), pulido visual en español, registro/historial navegable de elementos enviados a la Papelera y (opcional) detección de restos huérfanos. | `blood check`, `blood lint`, `blood test` 100% en verde y `MacSweep.app` empaquetado listo para usar. |

**Rediseño «Grafito» (31 dic 2026):** nuevo aspecto, borrado desde el Resumen y el Explorador, bandeja común y Deshacer.

**Estado de la Fase 5:** implementada. `blood check` correcto, `blood lint` sin hallazgos, 62/62 pruebas; app y zip generados (universal: arm64 con macOS 15.0 mínimo, x86_64 con macOS 13.0 mínimo; Intel sin probar en un equipo real; firma ad-hoc porque no existe el certificado local). Los restos huérfanos (opcional) no se han hecho.

**Límites de accesibilidad de `pkg/ui` 0.0.28:** no hay botón por defecto ni foco inicial al abrir un diálogo (Return sin foco no hace nada); Tab solo recorre botones y campos; no se han usado globos de ayuda (las rutas están tras «Ver rutas» / «Ver detalles»); VoiceOver no se ha podido comprobar.

---

## 7. Criterios de aceptación

Solo se marca lo comprobado. «En vivo» = falta probarlo en la app abierta sobre un Mac real.

- [ ] `MacSweep.app` tiene bundle ID y firma estable desde Fase 0 para conservar permisos de macOS entre compilaciones. *(Bundle ID `com.macsweep.app` comprobado. La firma actual es ad-hoc: falta crear el certificado, ver README.)*
- [ ] Pide/comprueba permisos antes de escanear y distingue carpetas sin permiso de carpetas reservadas por macOS. *(En vivo.)*
- [ ] Escanea el volumen Data sin congelar la UI y sin descargar archivos `DATALESS` de iCloud. *(En vivo.)*
- [x] Las categorías del Resumen son mutuamente excluyentes y cuadran con el uso real del volumen Data, separando el volumen del sistema macOS. *(Pruebas de contabilidad.)*
- [ ] Toda limpieza y desinstalación usa exclusivamente la Papelera, actualiza el contador de Papelera y avisa claramente de que falta vaciarla para recuperar espacio. *(Contador, también con archivos pequeños, y avisos comprobados con pruebas e imágenes. Mover de verdad: en vivo.)*
- [ ] El Desinstalador detecta apps de `root`, apps abiertas, `LaunchAgents` y `Group Containers` compartidos; en modo *"Conservar mis ajustes y datos"* preserva intactos tanto `Preferences` como configuraciones en `Application Support` y `Containers`. *(Comprobado con árboles temporales y sistema simulado. Finder, contraseña, cierre de apps y `launchctl` reales: en vivo.)*
- [x] Pasa `blood check`, `blood lint` y toda la suite de `blood test`.
- [ ] Marcar archivos, moverlos y deshacer en la ventana real. *(Reglas, cuentas y devolución en disco: pruebas. El ciclo completo en la app: en vivo.)*
- [ ] Teclado y VoiceOver en la ventana real. *(Pruebas sin ventana: Return no confirma por defecto y Escape cancela. VoiceOver: en vivo.)*
- [ ] El zip se abre en el segundo Mac. *(En vivo.)*
- [x] Una copia configurada se actualiza sola desde una publicación firmada. *(Pruebas y ensayo real sin ventana con servidor local, en Apple Silicon y con el código Intel bajo Rosetta.)*
- [x] Una copia anterior se actualiza desde las publicaciones de GitHub (Apple Silicon, `--update-now`).
- [ ] Actualizar desde GitHub con el botón, en el iMac Intel con macOS 13: descarga, aviso de Gestión de apps, Papelera y reapertura. *(En vivo.)*

---

## 8. Decisiones cerradas

1. **Nombre:** **MacSweep**
2. **Idioma:** **Español** (100%)
3. **Ubicación y Git:** todo en la raíz; el repositorio público de GitHub se creó al publicar (`leech/` se eliminó al terminar).
4. **Modo por defecto del Desinstalador:** **`Eliminar todo`** por defecto, con la alternativa **`Conservar mis ajustes y datos`** siempre visible a un clic y confirmación explícita (*"¿Seguro que quieres eliminar…?"*) antes de mover nada.
5. **Apps propiedad de `root` en `/Applications`:** flujo automático mediante **Finder (Apple Events)** tras la confirmación del usuario, que dispara el diálogo nativo de Touch ID / contraseña de macOS y envía la app directo a la Papelera del usuario (validado en Fase 0, con respaldo *"Mostrar en Finder"* si se rechaza Automatización o hay flag `schg`/desinstalador oficial).
6. **Uso y distribución (uso personal en 2 Macs):** firma local estable (certificado autofirmado en Llavero para no perder *Acceso total al disco* al recompilar en este Mac) y empaquetado `.app`/`.zip` sencillo para compartir con la segunda persona (con instrucción simple de desbloqueo de Gatekeeper, igual que `leech`, sin requerir cuenta de pago Apple Developer ID).
7. **Actualizaciones:** aviso al abrir e instalación a petición, con publicación estática firmada (no Sparkle ni `transfusion`, que exigen Homebrew o Developer ID).
8. **Sin confirmación al mover archivos y cachés:** el diálogo se sustituye por **Deshacer**. Desinstalar sigue confirmando.
