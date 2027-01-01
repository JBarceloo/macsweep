<div align="center">

<img src="packaging/icon.png" alt="MacSweep" width="96" height="96" />

# MacSweep

**Analizador de disco, limpiador seguro y desinstalador nativo para macOS.**  
Entiende en qué se va cada gigabyte —incluido lo que macOS agrupa como *«Datos del sistema»*— y recupera espacio sin borrar nada de forma definitiva.

[![Última versión](https://img.shields.io/github/v/release/JBarceloo/macsweep?label=versi%C3%B3n&color=1B3B6F)](https://github.com/JBarceloo/macsweep/releases/latest)
[![Plataforma](https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon%20%7C%2013%2B%20Intel-8F4324)](#requisitos)
[![Binario](https://img.shields.io/badge/binario-Universal%20(arm64%20%2B%20x86__64)-224B3A)](#instalaci%C3%B3n)
[![Escrito en Blood](https://img.shields.io/badge/escrito%20en-Blood%20%2B%20Objective--C-525760)](https://blood-lang.org)

[Características](#-características) · [Capturas](#-capturas) · [Instalación](#-instalación) · [Seguridad](#-seguridad-y-privacidad) · [Compilar](#-desarrollo-y-compilación)

<br />

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/resumen-oscuro.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/resumen.png" />
  <img alt="MacSweep — Resumen" src="docs/screenshots/resumen.png" width="900" />
</picture>

</div>

---

## ¿Qué es MacSweep?

**MacSweep** es una aplicación nativa para macOS diseñada para responder de forma clara y honesta a la pregunta *«¿dónde se ha ido el espacio de mi Mac?»*.

En lugar de cajas negras o limpiezas agresivas, desglosa el volumen APFS en categorías comprensibles, te deja inspeccionar carpetas y archivos pesados al instante, separa las cachés regenerables de los datos sensibles y mueve siempre a la **Papelera de macOS** con posibilidad de deshacer.

---

## ✨ Características

- **Resumen del disco:** cuánto espacio libre tienes, cuánto puedes recuperar sin riesgo y una barra segmentada con desglose completo (Aplicaciones, Archivos personales, Datos de apps, Otros usuarios, Sistema y técnicos, Papelera, No identificado y macOS).
- **Explorador con inspector lateral:** navega por carpetas y archivos ordenados por tamaño, filtra al instante por tamaño o búsqueda en tiempo real y revisa *«¿Qué hay dentro?»* antes de decidir nada. Lo que no conviene tocar lleva candado y explicación.
- **Limpieza segura en 3 pasos:** muestra de un vistazo qué está *Seleccionado*, qué sigue *En la Papelera* y cuánto has *Liberado* hoy, separando las cachés seguras de lo que conviene revisar.
- **Desinstalador completo:** detecta cada app junto a sus agentes de arranque, cachés, preferencias y datos asociados. Puedes elegir **Eliminar todo** o **Conservar mis ajustes y datos**, siempre con confirmación previa.
- **Historial y restauración:** registro local de todo lo enviado a la Papelera con MacSweep, estado en tiempo real (en la Papelera, liberado o restaurado) y restauración en un clic mientras siga en la Papelera.
- **Modo claro y modo oscuro:** sigue automáticamente la apariencia de macOS.
- **Actualizador integrado y firmado:** al abrirse mira si hay una versión nueva y, solo si la hay, enseña un aviso junto al número de versión. Nada se instala hasta que tú lo pides.

---

## 📸 Capturas

<table>
  <tr>
    <td width="50%">
      <strong>Explorador e inspector lateral</strong><br />
      <img src="docs/screenshots/explorador.png" alt="Explorador" />
    </td>
    <td width="50%">
      <strong>Limpieza segura en 3 pasos</strong><br />
      <img src="docs/screenshots/limpieza.png" alt="Limpieza segura" />
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>Desinstalar aplicaciones</strong><br />
      <img src="docs/screenshots/desinstalar.png" alt="Desinstalar aplicaciones" />
    </td>
    <td width="50%">
      <strong>Historial y restauración</strong><br />
      <img src="docs/screenshots/historial.png" alt="Historial" />
    </td>
  </tr>
</table>

<details>
<summary>Ver modo oscuro</summary>
<br />
<img src="docs/screenshots/resumen-oscuro.png" alt="MacSweep en modo oscuro" width="900" />
</details>

---

## 🔒 Seguridad y privacidad

- **Nunca borra definitivamente:** todo pasa primero por la Papelera de macOS. El espacio solo se libera cuando tú decides vaciarla.
- **Deshacer sin sobrescribir:** al restaurar un elemento, MacSweep comprueba su identidad en disco (`dev`/`ino`) y usa `renamex_np` con `RENAME_EXCL` para no pisar jamás ningún archivo nuevo.
- **Respetuoso con iCloud:** desactiva a nivel de kernel la materialización de archivos *dataless* (`IOPOL_MATERIALIZE_DATALESS_FILES_OFF`), por lo que escanear el disco nunca descarga archivos desde iCloud. *(Nota: si sincronizas Escritorio y Documentos con iCloud, lo que muevas de ahí a la Papelera también se quitará de tus otros dispositivos.)*
- **100 % local:** sin telemetría. Solo se conecta a internet para las actualizaciones: una comprobación al abrirse y cuando tú la pides.
- **Actualizaciones verificadas:** cada publicación se valida con firma ECDSA y suma SHA-256 antes de sustituir la app (dejando la copia anterior en la Papelera).

---

## 📦 Instalación

### Requisitos

- Mac con **Apple Silicon** y **macOS 15** o posterior, o
- Mac con **Intel** y **macOS 13 (Ventura)** o posterior *(binario universal; pendiente de pruebas en hardware Intel real)*.

### Opción 1: Instalador rápido (recomendado)

Abre **Terminal** y ejecuta:

```sh
curl -fsSL https://github.com/JBarceloo/macsweep/raw/main/install | sh
```

El script [install](install) descarga la última versión publicada, verifica su firma, instala `MacSweep.app` en `/Applications` y la abre directamente (evitando el paso manual de Gatekeeper). Después, cuando haya una versión nueva aparecerá el aviso de actualización junto al número de versión.

### Opción 2: Descarga manual

1. Descarga [`MacSweep.zip`](https://github.com/JBarceloo/macsweep/releases/latest/download/MacSweep.zip) desde la [última publicación](https://github.com/JBarceloo/macsweep/releases/latest) y descomprímelo.
2. Arrastra `MacSweep.app` a **Aplicaciones** y ábrela.
3. Si macOS muestra un aviso porque no está notarizada por Apple, cierra el aviso (sin moverla a la Papelera), ve a **Ajustes del Sistema › Privacidad y seguridad › Seguridad** y pulsa **Abrir igualmente**.

### Dar «Acceso total al disco»

Sin este permiso MacSweep puede hacer un análisis parcial, pero no podrá leer carpetas protegidas ni ofrecer «Eliminar todo» ni «Deshacer».

1. Abre **Ajustes del Sistema › Privacidad y seguridad › Acceso total al disco** (puedes abrirlo desde el botón *Dar acceso completo* de la app).
2. Activa **MacSweep** (o pulsa **+** y selecciona `MacSweep.app`).
3. Cierra MacSweep, vuelve a abrirlo y pulsa **Reescanear**.

> La primera vez que desinstales una app propiedad de `root`, macOS pedirá permiso para controlar Finder y tu contraseña o Touch ID.

---

## 🛠 Desarrollo y compilación

### Prerrequisitos

- [Blood](https://blood-lang.org) `0.0.28` instalado en `~/.blood/bin`
- Herramientas de línea de comandos de Xcode (`xcode-select --install`)

### Comandos habituales

```sh
# Comprobar tipos y propiedad
blood check

# Reglas de estilo y seguridad
blood lint

# Ejecutar toda la batería de pruebas
blood test

# Ejecutar la app en desarrollo
blood run

# Renderizar todas las vistas sin ventana (claro y oscuro) para revisión visual
blood run -- --render ./renders

# Compilar app universal (.app + .zip) en dist/
sh scripts/package-macos.sh
```

Si modificas `packaging/icon.png`, regenera el icono con:

```sh
swift packaging/make-icon.swift
```

<details>
<summary>Opcional: conservar el permiso de Acceso total al disco al recompilar</summary>

Sin un certificado estable, `package-macos.sh` usa firma ad-hoc que cambia en cada compilación y macOS puede olvidar el permiso de Acceso total al disco. Para evitarlo, crea una sola vez un certificado autofirmado en **Acceso a Llaveros**:

1. Menú **Acceso a Llaveros › Asistente para Certificados › Crear un certificado…**
2. Nombre: `MacSweep Local Dev` · Tipo de identidad: **Raíz autofirmada** · Tipo de certificado: **Firma de código**.
3. Haz doble clic en el certificado, despliega **Confiar** y elige **Confiar siempre** en *Firma de código*.
4. Comprueba que aparece con `security find-identity -v -p codesigning` y vuelve a ejecutar `sh scripts/package-macos.sh`.

</details>

---

## 📁 Estructura del proyecto

```text
.
├── src/                # Código fuente en Blood (escáner, categorías, seguridad, UI y pruebas)
├── native/             # Puente Objective-C hacia AppKit, Foundation, Security y APFS
├── packaging/          # Icono, Info.plist y fuentes TTF empaquetadas
├── scripts/            # Empaquetado universal para macOS
├── docs/screenshots/   # Capturas de la interfaz
├── install             # Instalador de una línea para macOS
└── SPEC.md             # Especificación técnica y de seguridad
```

---

## 📄 Créditos y licencias

- El escáner de disco y el árbol de tamaños adaptan código de [Leech](https://github.com/cyriltovena/leech) de Cyril Tovena (licencia MIT, ver [THIRD-PARTY-LICENSES.txt](THIRD-PARTY-LICENSES.txt)).
- Escrito en [Blood](https://blood-lang.org); sus licencias se empaquetan dentro de `MacSweep.app`.
- Tipografías empaquetadas bajo licencia SIL Open Font License (OFL): **Alata**, **Instrument Sans** y **Source Code Pro**.

> MacSweep se ofrece tal cual, sin garantías. Revisa siempre lo que marcas antes de moverlo y mantén copias de seguridad de tus archivos importantes.
