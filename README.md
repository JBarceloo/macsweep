# MacSweep

Aplicación para macOS que explica en qué se va el espacio del disco, incluido lo que Ajustes del Sistema agrupa como «Datos del sistema», y ayuda a recuperarlo sin sustos.

## Qué hace

- **Resumen:** cuánto queda libre, en qué se va el resto y tus archivos más pesados, para marcarlos ahí mismo.
- **Explorador:** entra en cada categoría y marca los archivos y carpetas que sobran. Lo que no conviene tocar lleva un candado con el motivo.
- **Limpieza:** cachés y registros, separados entre lo seguro y lo que conviene mirar antes.
- **Desinstalar:** quita una app junto con sus restos, o conserva tus ajustes y datos. Siempre pregunta antes.
- **Historial:** lo que MacSweep ha movido a la Papelera y si sigue allí.
- **Actualizar:** el botón junto al número de versión busca una versión nueva y la instala. Solo se conecta a internet cuando lo pulsas.

MacSweep nunca borra definitivamente: todo pasa por la Papelera y el espacio se libera cuando la vacías. Lo que marques se reúne en una barra inferior y se mueve con un clic, sin más preguntas, porque **Deshacer** lo devuelve a su sitio mientras siga en la Papelera (hace falta Acceso total al disco). Más tarde, o tras desinstalar una app, abre la Papelera y arrástralo a su carpeta original: la ruta aparece en Historial > «Ver rutas».

Si sincronizas Escritorio y Documentos con iCloud, lo que quites de ahí desaparece también de tus otros dispositivos.

## Requisitos

- Mac con Apple Silicon y macOS 15 o posterior, o
- Mac con Intel y macOS 13 (Ventura) o posterior. *Aún sin probar en un Mac Intel real.*

## Cómo compilarlo

Se compila en un Mac con Apple Silicon y genera una app universal. Hacen falta Blood 0.0.28 (en `~/.blood/bin`) y las herramientas de línea de comandos de Xcode.

```sh
sh scripts/package-macos.sh
```

Genera `dist/MacSweep.app` y `dist/MacSweep.zip`.

Para comprobar el código: `blood check`, `blood lint` y `blood test`.

El icono ya está generado. Si cambias `packaging/icon.svg`, ejecuta `swift packaging/make-icon.swift`.

## Abrirlo en el segundo Mac

En el otro Mac, abre Terminal y pega:

```sh
curl -fsSL https://github.com/JBarceloo/macsweep/raw/main/install | sh
```

El script [install](install) descarga la última publicación, comprueba su firma, la instala en Aplicaciones y la abre. Sirve para la primera instalación; después usa el botón **Actualizar**. Así macOS no muestra el aviso de «Abrir igualmente».

Si prefieres hacerlo a mano:

1. En el otro Mac, descarga [MacSweep.zip](https://github.com/JBarceloo/macsweep/releases/latest/download/MacSweep.zip) de la última publicación y descomprímelo.
2. Arrastra `MacSweep.app` a Aplicaciones y ábrela. macOS la bloqueará porque no está certificada por Apple: cierra el aviso sin moverla a la Papelera.
3. Ve a **Ajustes del Sistema > Privacidad y seguridad**, baja hasta «Seguridad» y pulsa **Abrir igualmente**.
4. Confirma con tu contraseña o Touch ID. Solo hace falta la primera vez.

Hazlo únicamente con una copia que hayas compilado tú o que venga de alguien de confianza.

## Dar Acceso total al disco

Sin este permiso MacSweep hace un análisis parcial y «Eliminar todo» no está disponible.

1. Abre **Ajustes del Sistema > Privacidad y seguridad > Acceso total al disco** (el botón «Dar acceso completo» de la app te lleva allí).
2. Activa MacSweep. Si no aparece, pulsa **+** y elige `MacSweep.app`.
3. Cierra MacSweep, vuelve a abrirlo y analiza de nuevo.

La primera vez que desinstales una app protegida, macOS también pedirá permiso para controlar Finder y tu contraseña.

## Opcional: conservar el permiso al recompilar

Sin certificado, el script usa una firma provisional que cambia en cada compilación, así que macOS puede olvidar el Acceso total al disco. Para evitarlo, crea una sola vez un certificado propio en el Mac donde compilas:

1. Abre **Acceso a Llaveros** (búscalo con Spotlight).
2. Menú **Acceso a Llaveros > Asistente para Certificados > Crear un certificado…**
3. Nombre: `MacSweep Local Dev`. Tipo de identidad: **Raíz autofirmada**. Tipo de certificado: **Firma de código**. Pulsa **Crear**.
4. Haz doble clic en el certificado, despliega **Confiar** y en **Firma de código** elige **Confiar siempre**.
5. Comprueba que aparece con `security find-identity -v -p codesigning` y vuelve a ejecutar `sh scripts/package-macos.sh`. La primera vez, macOS puede pedirte permiso para usar la clave.

Después de cambiar de firma, quita MacSweep de la lista de Acceso total al disco y añádelo de nuevo.

Este certificado no evita el paso de «Abrir igualmente» en el segundo Mac.

## Publicar una actualización

Con esto, después de compilar en un Mac, en el otro basta con pulsar **Actualizar**.

### Preparación (una sola vez, en el Mac donde compilas)

1. **Recomendado, antes que nada:** crea el certificado `MacSweep Local Dev` (sección anterior). Sin él, cada actualización obliga a volver a dar el Acceso total al disco.
2. Usa un repositorio **público** de GitHub: las descargas sin iniciar sesión solo funcionan así. Este repositorio ya trae su `packaging/update.conf`; si haces tu propia copia, ejecuta el paso siguiente con tu repositorio para que la app se actualice desde él y con tu clave.
3. Ejecuta, con tu usuario y repositorio:

   ```sh
   sh scripts/setup-updates.sh https://github.com/USUARIO/REPO/releases/latest/download
   ```

   Crea la clave privada en `~/.config/macsweep/update-key.pem` y escribe `packaging/update.conf`. **Guarda una copia de la clave y no la subas nunca.** Si se pierde, hay que crear otra e instalar a mano una vez más en cada Mac.
4. Compila con `sh scripts/package-macos.sh` e **instala a mano esa copia en los dos Mac** (en Aplicaciones). Una copia anterior a esto no sabe actualizarse.

### Cada versión nueva

1. Opcional: escribe las novedades en un archivo de texto, por ejemplo `novedades.txt`.
2. Ejecuta `sh scripts/release.sh 0.2.0 novedades.txt` (un número mayor que el anterior). No sube nada.
3. Publica los tres archivos de `dist/release/`, con [GitHub CLI](https://cli.github.com):

   ```sh
   gh release create v0.2.0 dist/release/MacSweep.zip dist/release/latest.json dist/release/latest.json.sig --title "MacSweep 0.2.0" --notes-file novedades.txt
   ```

   O desde la web: **Releases > Draft a new release**, etiqueta `v0.2.0`, arrastra los tres archivos, deja marcado **Set as the latest release** y pulsa **Publish release**.

   Después, guarda en el repositorio el nuevo número de `packaging/VERSION`.
4. En el otro Mac: **Actualizar > Buscar actualizaciones > Actualizar**.

La app solo instala lo que venga firmado con tu clave, sea más nuevo que lo que tiene y funcione en ese Mac. La versión anterior queda en la Papelera. Cualquier servidor web con HTTPS sirve en lugar de GitHub.

Sin `packaging/update.conf`, `package-macos.sh` funciona igual y la app indica que las actualizaciones no están configuradas. La versión sale de `packaging/VERSION`.

Si macOS impide la sustitución, permite MacSweep en **Ajustes del Sistema > Privacidad y seguridad > Gestión de apps**. *El actualizador se ha probado en un Mac con Apple Silicon, con GitHub (desde la línea de órdenes) y con un servidor local (también el código Intel con Rosetta); falta probarlo en un Mac Intel con macOS 13.*

## Créditos y licencias

El escáner de disco y el árbol de tamaños adaptan código de [Leech](https://github.com/cyriltovena/leech), de Cyril Tovena (licencia MIT, en [THIRD-PARTY-LICENSES.txt](THIRD-PARTY-LICENSES.txt)). La app está escrita en [Blood](https://blood-lang.org); las licencias de Blood se incluyen dentro de `MacSweep.app`.

MacSweep se ofrece tal cual, sin garantías. Revisa siempre lo que has marcado antes de moverlo y conserva copias de seguridad.
