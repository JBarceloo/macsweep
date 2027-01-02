# Especificación de Adaptación a Arch Linux — Molt (Fases 1 y 2)

> **Estado:** Borrador inicial de especificación (rama `feat/arch-linux`)  
> **Nombre en Linux:** **Molt** (binario `molt`, datos en `$XDG_DATA_HOME/molt/`)  
> **Documento de referencia (macOS):** [SPEC.md](SPEC.md)  
> **Alcance de este documento:** **Fase 1** (base compilable en Linux, abstracción de plataforma, motor de escaneo y volúmenes) y **Fase 2** (categorías XDG/Arch, cachés seguras, Papelera FreeDesktop, restauración atómica y seguridad case-sensitive).  
> **Plataforma objetivo:** Arch Linux (`x86_64`, con compatibilidad para `aarch64` / ARM64) — `glibc`, kernel Linux `>= 5.10` (`getdents64`, `statx`, `renameat2`).  
> **Toolchain:** Blood `0.0.28` (`toolchain: "0.0.28"`) + puente nativo mínimo en C23 (`native/linux.c`, sin dependencias externas obligatorias en Fases 1–2).  
> **Idioma de la interfaz y CLI:** 100 % Español.

---

## 1. Objetivo y estrategia

Adaptar el núcleo de **MacSweep** para ejecutarse de forma nativa en **Arch Linux** bajo el nombre **Molt** sin romper la compilación ni el comportamiento actual en macOS.

En lugar de mantener un fork divergente, la adaptación sigue tres reglas:

1. **Un solo código fuente multiplataforma:** `Disk`, la lógica de árbol, el historial JSONL, los formateadores y el pipeline de verificación se comparten entre macOS y Linux.
2. **Aislamiento explícito por SO:** todo código dependiente del sistema operativo se separa mediante `std.os.target()` / `@target(os: ...)` en Blood y fuentes C independientes (`native/macos.m` vs `native/linux.c`) declaradas en `package.blood`.
3. **Semántica nativa de Arch Linux, no traducción literal de macOS:** en Linux no existen APFS, TCC, `~/Library`, `.app` ni iCloud `DATALESS`; las rutas siguen XDG/FHS, el sistema de archivos es sensible a mayúsculas, la Papelera sigue la especificación FreeDesktop y el espacio de disco puede repartirse en más de un punto de montaje (p. ej. `/` y `/home`).

### Fuera de alcance en Fases 1 y 2 (reservado para Fases 3 y 4)
- **Fase 3:** UI nativa completa en Linux (sustitución de SF Symbols por iconos SVG, barra lateral sin margen de semáforos de macOS, detección de tema oscuro vía portal XDG/D-Bus, `org.freedesktop.FileManager1.ShowItems`, fuentes en `/usr/share`).
- **Fase 4:** Desinstalador nativo de Arch (`pacman`/AUR vía `libalpm` o `pkexec pacman -Rs`, Flatpak, AppImages, unidades `systemd --user` y `~/.config/autostart`), desactivación del auto-actualizador in-place y empaquetado **`PKGBUILD`** para AUR.

---

## 2. Fase 1 — Base compilable en Linux, escáner y contabilidad de volumen

### 2.1. Configuración de compilación y FFI (`package.blood`)
- Mantener el bloque `macos: Link` intacto.
- Añadir un bloque `linux: Link` dentro de `ffi: Ffi` en `package.blood`:
  ```blood
  linux: Link {
      c_sources: ["native/linux.c", "native/update_linux.c"]
      c_flags: ["-std=c23", "-D_GNU_SOURCE", "-Wall", "-Wextra"]
      libs: []
  }
  ```
- **Cero dependencias nativas externas en Fases 1 y 2:** `native/linux.c` utiliza únicamente cabeceras estándar de `glibc` y syscalls del kernel Linux (`<dirent.h>`, `<fcntl.h>`, `<sys/stat.h>`, `<sys/statvfs.h>`, `<sys/vfs.h>`, `<sys/syscall.h>`, `<unistd.h>`, `<time.h>`, `<stdio.h>`). Esto evita problemas de enlazado en entornos Arch mínimos y contenedores de CI.
- **Símbolos exclusivos de cada SO en Blood `0.0.28`:**
  - En Blood `0.0.28`, la poda por destino (`prune_target_blocks`) opera **por función** y exige comprobar `std.os.target()` directamente (p. ej. `match std.os.target() { .MacOs => ..., .Linux => ... }`).
  - Los servicios/llamadas `extern` exclusivos de Darwin (`getattrlistbulk` en `BulkFs`) deben llevar `@target(os: "macos")` y quedar encapsulados en funciones que solo se llamen dentro de la rama `.MacOs`, mientras la rama `.Linux` llama a la función de lectura por lotes de `native/linux.c` (`macsweep_linux_read_dir`).
  - El servicio `MacOs` en `src/native.blood` conserva sus símbolos C (`macsweep_*`) implementados tanto en `native/macos.m` (macOS) como en `native/linux.c` (Linux), evolucionando progresivamente el nombre del servicio a `Platform` (o manteniendo alias limpio mientras convivan ambos targets) para que el resto del código no tenga `#ifdef` repartidos por toda la base.
  - `native/update_linux.c` expone los símbolos `macsweep_update_*` con stubs seguros (devuelven «no configurado» / no soportado) para que `main.blood` enlace y pase `blood check` / `blood test` en Linux sin requerir `libcurl` ni OpenSSL.

### 2.2. Contrato de `native/linux.c` en Fase 1

| Símbolo C | Comportamiento en Linux (Fase 1) |
|---|---|
| `macsweep_disable_dataless_materialization` | No-op; devuelve `0` (Linux no materializa archivos dataless de iCloud a nivel VFS). |
| `macsweep_has_full_disk_access` | Devuelve `1` (no existe TCC en Linux; los permisos son POSIX/DAC por directorio). |
| `macsweep_open_fda_settings` | No-op; devuelve `1` (no aplica en Linux). |
| `macsweep_is_dark_mode` | En Fase 1: consulta heurística sin D-Bus (`GTK_THEME` contiene `:dark` o `MOLT_THEME=dark`), fallback `0` (claro). En Fase 3 se sustituye por portal XDG D-Bus. |
| `macsweep_volume_stats` | Consulta `statvfs(path, &sv)` sobre el volumen objetivo (por defecto `/` o la ruta indicada; ver §2.4). |
| `macsweep_volume_stats_for` *(nuevo)* | Igual que `macsweep_volume_stats` pero recibe ruta (`const uint8_t *path, size_t len`) para soportar volúmenes separados (`/`, `/home`, discos montados). |
| `macsweep_linux_read_dir` *(nuevo)* | Lee entradas de un directorio abierto (`dirfd`) usando `getdents64(2)` + `statx(2)` y serializa un lote compacto para `scan.blood` (ver §2.3). |
| `macsweep_append_log_line` | `open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0600)` + escritura completa en bucle. |
| `macsweep_format_date` | `localtime_r` + `strftime` con meses abreviados en español (`"1 ene 2027, 18:24"`, independiente del `LC_TIME` instalado en el sistema). |
| `macsweep_running_bundle_ids` | En Fase 1: recorre `/proc/<pid>/comm` y `/proc/<pid>/exe` (solo procesos legibles) y devuelve líneas `id=<comm>` y `path=<exe>` para que el detector de cachés sepa qué programas están abiertos. |
| `macsweep_trash_path` / `macsweep_restore_item` | Stub en Fase 1 (`return 2` / `ENOSYS`); implementación completa FreeDesktop + `renameat2` en Fase 2 (§3.4). |
| `macsweep_trash_via_finder` / `macsweep_inspect_app_bundle` / `macsweep_bundle_identity` / `macsweep_read_launch_agent` / `macsweep_terminate_app` / `macsweep_bootout_launch_agent` / `macsweep_reveal_path` / `macsweep_open_trash` / `macsweep_write_png` | Stubs seguros en Fase 1 (devuelven error controlado no destructivo); `reveal`/`open_trash`/`write_png` pasan a Fase 2–3 y la gestión de apps a Fase 4. |

### 2.3. Motor de escaneo nativo Linux (`src/scan.blood` + `native/linux.c`)

El escáner mantiene exactamente la arquitectura paralela por canales (`Scan`, `Work`, `Batch`, `Listed`, `Kid`, `SharedLink`, hasta 8 workers con robo de trabajo y fusión en `Disk` con presupuesto de `5 ms/frame`), cambiando únicamente el listado por directorio en Linux:

- **Apertura segura:** `openat(AT_FDCWD, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` (a través de `std.os.DirFd` o directamente en `native/linux.c`).
- **Enumeración en bloques:** bucle sobre `syscall(SYS_getdents64, dirfd, dent_buf, sizeof(dent_buf))` (buffer de 64–128 KiB por hilo).
  - Omitir `.` y `..`.
  - Si `d_type == DT_LNK`: ignorar inmediatamente sin invocar `statx` (nunca se siguen enlaces simbólicos).
- **Metadatos con `statx(2)`:**
  - Llamar a `statx(dirfd, name, AT_SYMLINK_NOFOLLOW | AT_NO_AUTOMOUNT, STATX_TYPE | STATX_INO | STATX_NLINK | STATX_BLOCKS | STATX_MTIME, &stx)`.
  - **`AT_NO_AUTOMOUNT` es obligatorio:** impide disparar unidades `systemd.automount` / `autofs` o montajes remotos dormidos al escanear (equivalente en Linux a la protección anti-iCloud de macOS).
  - **Tamaño real en disco:** `bytes = stx.stx_blocks * 512` (refleja el espacio realmente asignado y trata correctamente archivos dispersos / *sparse files*, p. ej. imágenes `qcow2` o Docker).
  - **Identidad de dispositivo:** `dev = makedev(stx.stx_dev_major, stx.stx_dev_minor)`.
- **Cruces de montaje y sistemas virtuales (exclusión obligatoria):**
  1. Antes de iniciar el escaneo de `root`, capturar `root_dev` mediante `statx` sobre `root`.
  2. Si cualquier directorio hijo tiene `dev != root_dev`: marcar como `mounted = true` (`ERR_SKIPPED`) y **no descender**.
  3. Al abrir un directorio (o al entrar en `root`), verificar el tipo de filesystem con `fstatfs(dirfd, &sfs)` y omitir pseudo-filesystems conocidos:
     - `PROC_SUPER_MAGIC` (`0x9fa0`, `/proc`)
     - `SYSFS_MAGIC` (`0x62656572`, `/sys`)
     - `DEVTMPFS_MAGIC` (`0x1021994` sobre `/dev`), `DEVPTS_SUPER_MAGIC` (`0x1cd1`)
     - `CGROUP_SUPER_MAGIC` (`0x27e0eb`), `CGROUP2_SUPER_MAGIC` (`0x63677270`)
     - `SECURITYFS_MAGIC` (`0x73636673`), `DEBUGFS_MAGIC` (`0x64626720`), `TRACEFS_MAGIC` (`0x74726163`)
     - `EFIVARFS_MAGIC` (`0xde5e81e4`), `PSTOREFS_MAGIC` (`0x6165676c`)
     - `AUTOFS_SUPER_MAGIC` (`0x0187`), `FUSE_CTL_SUPER_MAGIC` (`0x65735543`)
     - `TMPFS_MAGIC` (`0x01021994`) cuando el directorio está bajo `/run`, `/dev/shm` o `/sys/fs/cgroup`.
  4. Adicionalmente, por ruta absoluta, `is_virtual_or_mount_excluded(path)` omite `/proc`, `/sys`, `/dev`, `/run` y montajes FUSE de portal (`/run/user/*/doc`, `/run/user/*/gvfs`).
- **Deduplicación de hardlinks:**
  - Si `S_ISREG(stx.stx_mode)` y `stx.stx_nlink > 1`, emitir `SharedLink { shared: stx.stx_ino, id, bytes }` (dentro de un mismo `root_dev`, `stx_ino` identifica de forma única cada inodo; si en el futuro se combinan varios `dev`, usar clave compuesta `(dev, ino)`).
  - Nota sobre **reflinks de Btrfs / XFS**: `statx` no expone `clone_id` como APFS. Al igual que en APFS cuando hay clones parcialmente reescritos, `VolumeAccount.overcounted_data()` ya absorbe y muestra de forma honesta cualquier caso donde `scanned_total > data_used`.
- **Clasificación de `errno` en Linux:**
  - `ENOENT` (2), `ENOTDIR` (20): ignorar (archivo borrado durante el escaneo).
  - `EACCES` (13), `EPERM` (1): contabilizar como `ERR_DENIED_SYSTEM` si está fuera de `$HOME` (p. ej. `/root`, `/var/lib/pacman/db.lck`, `/etc/polkit-1/rules.d`), o como `ERR_SCAN_ERROR` / permiso de usuario si está dentro de `$HOME`. Nunca atribuirlo a TCC en Linux (`denied_tcc == 0`).
- **Rutas raíz (`real_root` y `usual_path`):**
  - En Linux, `real_root("/")` devuelve `"/"` (no `"/System/Volumes/Data"`).
  - `usual_path(p)` es la identidad en Linux (`p`).
  - `Disk.name(0)` devuelve `"Este equipo"` en Linux (en vez de `"Este Mac"`) cuando `root == "/"`.

### 2.4. Contabilidad de volumen en Linux (`src/volume.blood`)
- **Métricas de `statvfs(root)`:**
  - `bsize = (u64)sv.f_frsize` (con fallback a `sv.f_bsize` si `f_frsize == 0`).
  - `container_total = bsize * sv.f_blocks`
  - `container_free = bsize * sv.f_bavail` (espacio real disponible para el usuario sin privilegios).
  - `data_used = bsize * (sv.f_blocks - sv.f_bfree)` (espacio realmente ocupado por archivos y metadatos en ese filesystem).
  - `important_avail = container_free`, `purgeable = 0`.
  - **Bloques reservados para `root` (ext4):** como `container_used = container_total - container_free`, la diferencia `container_used - data_used = bsize * (sv.f_bfree - sv.f_bavail)` corresponde exactamente al margen reservado para `root` en `ext4` (habitualmente 5 %) o espacio no asignable en Btrfs. Se expone en `system_volumes_used()` con etiqueta adaptada en Linux (*«Reservado por el sistema de archivos»* en vez de *«macOS y volúmenes auxiliares»*).
- **Partición `/home` separada (muy frecuente en Arch Linux):**
  - En Linux es común tener `/` en una partición y `/home` (o subvolúmenes/discos extra) en otra.
  - Si `scan` no cruza fronteras de montaje (`stx_dev != root_dev`), las cuentas de `VolumeAccount` **siempre cuadran por volumen** (`statvfs(root)` comparado contra `scanned_total` de ese mismo `root`).
  - En Fase 1 se añade detección de montajes locales relevantes leyendo `/proc/self/mountinfo` (filtrando dispositivos reales `/dev/*` o subvolúmenes Btrfs en `/`, `/home`, etc.):
    - `--probe` muestra los volúmenes detectados (`/` y, si tiene distinto `st_dev`, `/home`) con sus cifras `statvfs`.
    - `--scan [ruta]` escanea `ruta` (por defecto `/` o `$HOME` si se pasa `--scan ~`) y contrasta `scanned_total` contra `statvfs(ruta)` — nunca mezclando totales de dos filesystems distintos en la misma ecuación de contabilidad.
- **Snapshots locales (`count_local_snapshots`):**
  - En Linux no se ejecuta `/usr/bin/tmutil`.
  - En Fase 1 devuelve `0` de forma segura (y opcionalmente, si `root` es Btrfs `BTRFS_SUPER_MAGIC = 0x9123683e` y existe `/.snapshots` legible, cuenta sus subdirectorios de Snapper sin requerir `root` ni inventar tamaños en GB).

### 2.5. Salida de la Fase 1 (verificación)
- `blood check`, `blood lint` y `blood test` pasan en verde tanto en **macOS** (sin regresiones) como en **Arch Linux (`linux-x64`)**.
- `./molt --probe` en Arch Linux imprime estadísticas válidas de volumen (`statvfs`), procesos en ejecución desde `/proc`, comprobación del pipeline `lstat` sobre `TempDir` en `/tmp` y termina con código `0`.
- `./molt --scan /` y `./molt --scan "$HOME"` en Arch Linux completan sin bloquearse en `/proc`, `/sys`, `/dev`, `/run` ni automounts, deduplican hardlinks y cumplen `breakdown.sum_categories() == disk.bytes(0) + disk.moved_to_trash_bytes`.

---

## 3. Fase 2 — Categorías XDG/Arch, cachés seguras, Papelera FreeDesktop y seguridad

### 3.1. Resolución XDG (`XdgDirs`)
Introducir una estructura ligera e inyectable en tests (como `DiscoveryRoots`) que resuelva las variables estándar XDG con fallback seguro según la especificación FreeDesktop:

```blood
pub struct XdgDirs {
    pub home: str
    pub cache_home: str    // $XDG_CACHE_HOME o "$home/.cache"
    pub config_home: str   // $XDG_CONFIG_HOME o "$home/.config"
    pub data_home: str     // $XDG_DATA_HOME o "$home/.local/share"
    pub state_home: str    // $XDG_STATE_HOME o "$home/.local/state"
    pub trash_home: str    // "$data_home/Trash"
    pub downloads_dir: str // XDG_DOWNLOAD_DIR (user-dirs.dirs) o "$home/Downloads" / "$home/Descargas"
}
```

- Cualquier variable `XDG_*_HOME` que esté vacía o no empiece por `/` se ignora y se usa el valor por defecto bajo `$HOME` (regla estricta de la especificación XDG).
- El historial local (`src/log.blood`) pasa a guardarse en `"${xdg.data_home}/molt/history.jsonl"` (por defecto `~/.local/share/molt/history.jsonl`) con permisos `0600` y `O_APPEND | O_NOFOLLOW`.

### 3.2. Tabla única de categorías mutuamente excluyentes en Linux (`src/categories.blood`)

Se conservan las mismas 6 variantes de `DiskCategory` (`Apps`, `Personal`, `AppData`, `OtherUsers`, `SystemTech`, `Trash`) y el **invariante exacto**:

`sum_categories() == disk.bytes(0) + disk.moved_to_trash_bytes`

**Contenedores mixtos (`is_mixed_container` en Linux)** — el particionador desciende dentro de ellos para clasificar cada hijo en su categoría exacta:
- `/`, `/home`, `/var`, `/var/lib`, `$home`, `$home/.local`, `$data_home` (por defecto `$home/.local/share`).

**Tabla ordenada de clasificación en Linux (primera coincidencia gana):**
1. **`Trash` (Papelera):**
   - `${xdg.trash_home}` (`~/.local/share/Trash`) y sus hijos.
   - `/.Trash-<uid>` o `<mount>/.Trash-<uid>` si aparece en la raíz del volumen escaneado.
2. **`Apps` (Aplicaciones y paquetes):**
   - `/usr`, `/opt`
   - `/var/lib/flatpak`, `${xdg.data_home}/flatpak`
   - `$home/Applications`, `$home/.local/bin`
3. **`AppData` (Datos, configuración y cachés de apps):**
   - `${xdg.cache_home}` (`~/.cache`), `${xdg.config_home}` (`~/.config`), `${xdg.state_home}` (`~/.local/state`)
   - `${xdg.data_home}/*` (salvo `Trash` y `flatpak`, ya clasificados arriba)
   - `$home/.var/app` (contenedores de datos y cachés de Flatpak)
   - Carpetas ocultas de aplicaciones conocidas en `$home` (`.mozilla`, `.thunderbird`, `.vscode`, `.config`, `.cargo`, `.rustup`, `.npm`, `.steam`, etc. — o regla general: dotfiles de `$home` que no sean técnicos del sistema van a `AppData` o `SystemTech` según convención consistente y testeada).
     - *Decisión cerrada para Fase 2:* para mantener simplicidad y consistencia con macOS (`~/.*` → `SystemTech` salvo XDG explícitos), los directorios XDG (`~/.cache`, `~/.config`, `~/.local/share`, `~/.local/state`) y `~/.var/app` caen en **`AppData`**, y el resto de archivos/carpetas ocultos en `$home/.*` caen en **`SystemTech`**.
4. **`Personal` (Archivos personales):**
   - Cualquier archivo o carpeta **no oculta** directamente bajo `$home/` (excluyendo `$home/Applications`), p. ej. `Desktop`, `Documents`, `Downloads`, `Pictures`, `Videos`, `Music`, `Projects`, etc.
5. **`OtherUsers` (Otros usuarios):**
   - `/home/<otro>` donde la ruta no coincide con `$home` ni empieza por `$home/`.
6. **`SystemTech` (Sistema y archivos técnicos):**
   - Todo lo demás bajo `/` (`/var`, `/etc`, `/boot`, `/srv`, `/root`, `/lib`, `/bin`, `/sbin`, archivos ocultos restantes en `$home/.*`, archivos sueltos en contenedores mixtos).

### 3.3. Detector conservador de cachés para Arch Linux (`src/categories.blood`)

Se mantienen las mismas garantías conservadoras que en macOS:
- Si `d.cancelled`, devuelve lista vacía.
- Si el nodo tiene `incomplete == true`, **nunca** entra en `.Safe` (baja a `.Review`).
- Si el nodo contiene `FLAG_HAS_LOCAL_HISTORY`, se excluye por completo.
- Si contiene `FLAG_HAS_CACHE_STORAGE` o `FLAG_HAS_SQLITE`, baja a `.Review`.
- Si la aplicación propietaria aparece en `running_apps` (detectada vía `/proc`), baja a `.Review` con el aviso *«La app está abierta: ciérrala antes.»*

#### Fuentes limpiables del usuario (movibles a la Papelera FreeDesktop)
1. **`${xdg.cache_home}/*` (`~/.cache/*`, `>= 1 MB`):**
   - **Lista blanca `.Safe` (regenerables conocidas):**
     - Navegadores: `google-chrome`, `chromium`, `BraveSoftware`, `microsoft-edge`, `mozilla`, `firefox`, `zen`, `vivaldi`, `opera`
     - Apps de escritorio: `spotify`, `discord`, `Slack`, `figma-linux`, `zoom`, `obsidian`, `Code`
     - Gráficos y escritorio Linux: `mesa_shader_cache`, `mesa_shader_cache_db`, `radv_builtin_shaders64`, `nvidia`, `thumbnails`, `fontconfig`, `icon-cache.kcache`
     - Desarrollo y gestores de paquetes de usuario: `pip`, `uv`, `yarn`, `pnpm`, `npm`, `go-build`, `node-gyp`, `electron`, `typescript`, `pre-commit`
     - Helpers de AUR (Arch Linux): `yay`, `paru` *(marcar como `.Review` si se prefiere conservar PKGBUILDs/fuentes compiladas, o `.Safe` solo para subcarpetas de caché — **decisión cerrada Fase 2: `yay` y `paru` entran en `.Review`** con la explicación «Caché de compilación de AUR; volver a compilar puede tardar varios minutos» para no sorprender al usuario)*.
   - **Excluidos por completo:** `JetBrains`, `llama.cpp`, `ollama`, `lmstudio`, `huggingface`, `whisper`, `torch`, `CacheStorage`, `keepassxc`, `gnupg`, archivos/carpetas ocultos (`.`).
   - El resto de carpetas en `~/.cache` no incluidas en la lista blanca entran en `.Review`.
2. **Cachés de apps Flatpak (`~/.var/app/<app-id>/cache`, `>= 1 MB`):**
   - Solo la subcarpeta exacta `cache` dentro de cada `<app-id>` (nunca `config` ni `data`).
   - Clasificada como `.Safe` si está completa, sin SQLite/CacheStorage y la app no está abierta; `.Review` en caso contrario.
3. **Instaladores en `${xdg.downloads_dir}` (archivos directos, `>= 5 MB`, siempre `.Review`):**
   - Extensiones: `.pkg.tar.zst`, `.pkg.tar.xz`, `.AppImage`, `.iso`, `.deb`, `.rpm`.

#### Mantenimiento específico de Arch Linux (solo lectura / informativo en Fase 2)
Estas rutas pertenecen a `root` y **nunca** se añaden al plan de Papelera ni a `is_authorized_root`:
- `/var/cache/pacman/pkg`: caché de paquetes de `pacman` (mostrar tamaño y sugerir `sudo paccache -r`).
- `/var/log/journal`: registros de `systemd-journald` (mostrar tamaño y sugerir `sudo journalctl --vacuum-size=200M`).
- `/var/lib/systemd/coredump`: volcados de memoria de procesos (mostrar tamaño).

Se exponen en una estructura separada (p. ej. `SystemMaintenanceHint`) para que el resumen / CLI las muestre con honestidad sin mezclarlas jamás con los elementos movibles a la Papelera del usuario.

### 3.4. Papelera FreeDesktop y restauración atómica (`native/linux.c` + `src/safety.blood`)

#### Mover a la Papelera (`macsweep_trash_path` en Linux)
Implementa la **FreeDesktop.org Trash Specification v1.0** sin invocar shells ni borrar archivos:

1. Resolver `trash_root` (`$XDG_DATA_HOME/Trash`, o `$HOME/.local/share/Trash`), creando `trash_root`, `trash_root/files` y `trash_root/info` con modo `0700` si no existen.
2. Comprobar mediante `lstat` que `path` existe, **no es symlink** (a menos que el llamador ya validó tipo en `safety.blood`) y que `src.st_dev == trash_files.st_dev`.
   - **Si `src.st_dev != trash_files.st_dev` (`EXDEV`):** comprobar si existe una papelera de volumen `<mount>/.Trash-<uid>` propiedad del usuario con permisos `0700` (sin symlinks). Si no existe o no es escribible, **fallar con código claro** (*«El elemento está en otro disco/partición y no tiene Papelera propia»*). **Prohibido copiar y borrar (`unlink`) silenciosamente.**
3. Generar nombre destino libre dentro de `files/` y `info/`:
   - Probar `<basename>`, luego `<basename>.2`, `<basename>.3`, … (hasta un límite acotado, p. ej. `10000`).
   - Reservar el nombre creando `<trash_root>/info/<candidate>.trashinfo` con `open(..., O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600)`.
   - Escribir el contenido estándar:
     ```ini
     [Trash Info]
     Path=<ruta_original_codificada_RFC2396>
     DeletionDate=YYYY-MM-DDTHH:MM:SS
     ```
     *(codificando bytes no seguros en `%XX`, preservando `/` en la ruta; fecha local ISO-8601 sin zona horaria según la especificación FreeDesktop)*.
   - Hacer `fsync` o comprobar escritura completa y cerrar el descriptor.
4. Mover el origen de forma atómica con:
   ```c
   renameat2(AT_FDCWD, src_path, AT_FDCWD, files_dest_path, RENAME_NOREPLACE)
   ```
   - Si `renameat2` falla con `EEXIST`, borrar el `.trashinfo` recién creado y reintentar con el siguiente sufijo.
   - Si falla por cualquier otro motivo (`EACCES`, `EPERM`, `EXDEV`, etc.), borrar el `.trashinfo` recién creado (rollback limpio) y devolver código `1` (permiso denegado) o `2` (otro error) con mensaje descriptivo.
5. En éxito, devolver `files_dest_path` en `dest_out` (mismo contrato que `NSFileManager trashItemAtURL:` en macOS).

#### Restauración atómica («Deshacer», `macsweep_restore_item` en Linux)
- Misma firma y garantías que en macOS:
  ```c
  int32_t macsweep_restore_item(const uint8_t *from, size_t from_len, const uint8_t *to, size_t to_len);
  ```
- Valida que `from` y `to` empiecen por `/` y ejecuta:
  ```c
  renameat2(AT_FDCWD, from_c, AT_FDCWD, to_c, RENAME_NOREPLACE)
  ```
- Si devuelve `0`: intenta eliminar el fichero hermano `<trash_root>/info/<basename(from)>.trashinfo` (si `from` estaba en `.../Trash/files/<basename>`), ignorando `ENOENT` para que no quede un `.trashinfo` huérfano en la Papelera.
- Si falla: devuelve `errno` (`EEXIST = 17` si ya existe algo en `to`, `EACCES = 13` / `EPERM = 1` por permisos). **Jamás sobrescribe un archivo existente.**

### 3.5. Módulo de seguridad en Linux (`src/safety.blood`)

- **Sensibilidad a mayúsculas por plataforma:**
  - Introducir helper interno `norm_path_cmp(p: str) -> str`: en `.MacOs` devuelve `ascii_lower_str(p)`; en `.Linux` devuelve `p.clone()`.
  - `dedupe_nested_plan` y `paths_overlap` usan `norm_path_cmp` para evitar colisiones falsas entre rutas con distinta capitalización en Linux.
- **Zonas protegidas (`is_protected_path` en Linux):**
  - Raíces de sistema siempre bloqueadas:
    `/boot`, `/etc`, `/usr`, `/bin`, `/sbin`, `/lib`, `/lib64`, `/opt`, `/srv`, `/dev`, `/proc`, `/sys`, `/run`, `/var`, `/root`, `/home`, `/lost+found`, `/mnt`, `/media`.
  - Excepción estricta para tests unitarios con `TempDir`: en Linux `TempDir` crea rutas bajo `/tmp/...`; permitir exclusivamente subrutas estrictas dentro de `home` cuando `home` empieza por `/tmp/`, manteniendo `/tmp` en sí bloqueado.
  - Rutas exactas protegidas bajo `$HOME`:
    `$home`, `${xdg.cache_home}`, `${xdg.config_home}`, `${xdg.data_home}`, `${xdg.state_home}`, `$home/.local`, `$home/.local/bin`, `${xdg.trash_home}`, `${xdg.trash_home}/files`, `${xdg.trash_home}/info`, y carpetas personales raíz (`Desktop`, `Documents`, `Downloads`, `Pictures`, `Videos`, `Music`, `Public` y sus equivalentes XDG).
  - Subárboles sensibles bloqueados por completo (nunca movibles ni desde caché ni desde explorador):
    `$home/.ssh`, `$home/.gnupg`, `$home/.pki`, `${xdg.data_home}/keyrings`, `$home/.password-store`, `$home/.kube`, `$home/.aws`.
- **Raíces autorizadas (`is_authorized_root` en Linux):**
  - `.CacheCleanup`:
    - Hijos bajo `${xdg.cache_home}/` (no ocultos y no en lista excluida).
    - Carpeta exacta `cache` o sus hijos bajo `$home/.var/app/<app-id>/cache`.
    - Instaladores directos (`.pkg.tar.zst`, `.pkg.tar.xz`, `.AppImage`, `.iso`, `.deb`, `.rpm`) en `${xdg.downloads_dir}`.
  - `.UserFiles`:
    - Archivos y carpetas bajo `$home/` que no sean ocultos (ni vivan dentro de un segmento oculto como `.config`/`.local`/`.ssh`), no sean carpetas de «solo abrir» (`is_open_only_folder`) y no sean protegidos.
  - `.AppUninstall`:
    - En Fase 2 devuelve `false` en Linux (se habilitará en Fase 4 con reglas específicas de AppImages y datos de usuario tras desinstalar vía `pacman`/Flatpak).
- **Verificación en `restore_one` (`src/safety.blood`):**
  - Comprobar que `rec.trash_path` empieza por `"${xdg.trash_home}/files/"` en Linux (en vez de `"$home/.Trash/"`), que coincide `(dev, ino)` y que no hay symlinks en los ancestros de `rec.source_path`.
- **Actualización del árbol `Disk` (`move_to_trash`, `drop_from_trash`, `move_loose_to_trash`):**
  - Usar el helper de ruta de papelera de la plataforma (`trash_files_dir(home)` → `"$home/.Trash"` en macOS, `"${xdg.trash_home}/files"` en Linux) en lugar de `"$home/.Trash"` hardcodeado en `src/disk.blood`.

---

## 4. Invariantes obligatorios (Fases 1 y 2)

1. **Invariante de no regresión en macOS:** ningún cambio de Fases 1–2 puede alterar el comportamiento, los tests existentes ni el empaquetado `.app` de macOS.
2. **Invariante de contabilidad por volumen:** para cualquier escaneo no cancelado sobre un volumen `root`, `breakdown.sum_categories() == disk.bytes(0) + disk.moved_to_trash_bytes`, y `unexplained_data` se calcula siempre frente al `statvfs` del mismo volumen `root`.
3. **Invariante anti-montaje y anti-virtual:** el escáner Linux jamás desciende en `/proc`, `/sys`, `/dev`, `/run`, ni cruza fronteras de `st_dev`, ni dispara `automount` (`AT_NO_AUTOMOUNT`).
4. **Invariante FreeDesktop Trash (cero borrado destructivo):** ninguna operación de limpieza ni de archivos de usuario llama a `unlink`/`rmdir` sobre el origen; todo pasa por `Trash/files` + `Trash/info/*.trashinfo` en el mismo volumen y se registra en `history.jsonl`.
5. **Invariante de restauración segura:** `restore_from_trash` verifica `(dev, ino)` y usa `renameat2(..., RENAME_NOREPLACE)`, de modo que jamás sobrescribe un archivo o carpeta existente y limpia el `.trashinfo` correspondiente solo tras tener éxito.
6. **Invariante case-sensitive en Linux:** rutas con distinto uso de mayúsculas (p. ej. `Cache` y `cache`) nunca colisionan en `dedupe_nested_plan` ni en `paths_overlap`.

---

## 5. Plan de pruebas

### Pruebas unitarias en Blood (ejecutables en CI / Arch Linux y portables en macOS donde aplique)
- **Fase 1 (`src/linux_phase1_tests.blood`):**
  - Escaneo sobre un `TempDir` en Linux con archivos grandes (`>= 1 MB`), pequeños (`< 1 MB`), subcarpetas, symlinks (verificando que no se siguen ni crean bucles), hardlinks (`nlink > 1`, verificando que solo se cuentan una vez) y archivos dispersos (`ftruncate` + escritura al final, verificando `stx_blocks * 512`).
  - Detección de flags de contenido (`CacheStorage`, `LocalHistory`, `.sqlite`).
  - `read_volume_stats` sobre `/` y `TempDir`: `is_valid() == true`, `container_total >= container_free`, `data_used <= container_total`.
  - `format_date` en español para marcas de tiempo conocidas.
- **Fase 2 (`src/linux_phase2_tests.blood`):**
  - Resolución `XdgDirs` (valores por defecto, overrides con rutas absolutas y rechazo de valores relativos inválidos).
  - Partición exacta de categorías Linux sobre árbol simulado (`/usr`, `/opt`, `/var/cache/pacman/pkg`, `/home/otro`, `$HOME/Documents`, `$HOME/.cache`, `$HOME/.config`, `$HOME/.local/share/Trash`, `$HOME/.local/share/flatpak`, `$HOME/.var/app`): `sum_categories() == disk.bytes(0)`.
  - Detector de cachés Linux: `.Safe` vs `.Review`, exclusión de `JetBrains`/`ollama`/`LocalHistory`, degradación a `.Review` por app abierta o SQLite, detección de `.pkg.tar.zst`/`.AppImage` en Descargas, y separación estricta de `/var/cache/pacman/pkg` como aviso de sistema (nunca en la cola de Papelera).
  - Ciclo completo de Papelera FreeDesktop sobre `TempDir` (`XDG_DATA_HOME` temporal en el mismo volumen):
    - Mover archivo y carpeta → existen en `Trash/files/` y su `.trashinfo` válido en `Trash/info/`.
    - Colisión de nombres al mover dos archivos con el mismo nombre → sufijos únicos sin sobrescribir.
    - `tally_trash` detecta elementos en Papelera, eliminados y restaurados por `(dev, ino)`.
    - `restore_from_trash` restaura correctamente y elimina `.trashinfo`; si se crea otro archivo en el destino original, falla con `EEXIST` sin sobrescribirlo.
  - Seguridad Linux: `is_protected_path` bloquea `/usr`, `/etc`, `/var/lib/pacman`, `~/.ssh`, `~/.gnupg`, `~/.config`, `~/.local/share/Trash`; `dedupe_nested_plan` distingue `/tmp/a/Foo` y `/tmp/a/foo` en Linux.

---

## 6. Criterios de aceptación (Fases 1 y 2)

### Fase 1
- [ ] `package.blood` declara `linux: Link` con `native/linux.c` y `native/update_linux.c`, y compila sin errores en Arch Linux (`blood check`, `blood lint`, `blood build --release`).
- [ ] En macOS siguen pasando `blood check`, `blood lint` y el 100 % de las pruebas existentes sin cambios de comportamiento.
- [ ] El escáner Linux (`getdents64` + `statx` + `AT_NO_AUTOMOUNT`) completa `--scan /` y `--scan "$HOME"` en un sistema Arch Linux real sin seguir symlinks, sin cruzar montajes ni entrar en `/proc`/`/sys`/`/dev`/`/run`, y deduplicando hardlinks.
- [ ] `--probe` informa estadísticas `statvfs` reales y detecta si `/home` está en un montaje distinto de `/`.

### Fase 2
- [ ] Las categorías XDG/Arch suman exactamente `disk.bytes(0) + disk.moved_to_trash_bytes`.
- [ ] El detector de cachés identifica cachés seguras en `~/.cache` y `~/.var/app/*/cache`, respeta procesos abiertos en `/proc`, excluye zonas sensibles y muestra `/var/cache/pacman/pkg` y `/var/log/journal` solo como mantenimiento informativo del sistema.
- [ ] Mover a la Papelera crea entradas válidas según FreeDesktop (`Trash/files` + `Trash/info/*.trashinfo`, visibles y restaurables desde Dolphin/Nautilus/Thunar) y registra cada movimiento en `$XDG_DATA_HOME/molt/history.jsonl`.
- [ ] «Deshacer» usa `renameat2(..., RENAME_NOREPLACE)` verificando `(dev, ino)` y nunca pisa archivos existentes.
- [ ] Todas las pruebas unitarias de `linux_phase1_tests.blood` y `linux_phase2_tests.blood` pasan en verde en Arch Linux.

---

## 7. Decisiones cerradas y abiertas

### Cerradas
1. **Nombre de la app en Linux:** **Molt** (binario `molt`, datos en `$XDG_DATA_HOME/molt/`, variable `MOLT_THEME`). En Fases 1 y 2 se mantiene el paquete interno Blood (`macsweep`) y los símbolos C (`macsweep_*`) para no introducir cambios innecesarios en la compilación de macOS.

### Abiertas (a confirmar antes de implementar)
1. **Caché de `yay` / `paru`:** en esta especificación entran en **`.Review`** (desmarcadas por defecto) para evitar recompilaciones largas inesperadas; confirmar si se prefiere así o como `.Safe`.
2. **Partición `/home` separada:** en Fase 1 `--scan` opera sobre un volumen cada vez (por defecto `/` o `$HOME`) para garantizar contabilidad exacta contra `statvfs`; confirmar si en Fase 3 la UI debe mostrar un selector de volúmenes en «Ubicaciones» (`/` y `/home`).
