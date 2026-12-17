# 7unpack

Descompresor para macOS, al estilo de WinRAR / 7-Zip, integrado en el menú del clic derecho de Finder.

**Clic derecho sobre un archivo → 7unpack → Descomprimir**

## Funciones

- **Menú contextual en Finder** (extensión Finder Sync):
  - *Descomprimir*: modo inteligente. Si el archivo trae una sola carpeta o un solo fichero, lo deja tal cual; si trae varios, crea una carpeta con el nombre del archivo.
  - *Descomprimir en «nombre/»*: siempre en una carpeta nueva.
  - *Descomprimir en…*: eliges la carpeta de destino.
  - *Ver contenido…*: abre el visor.
  - *Comprimir en ZIP* / *Comprimir…* (ZIP, 7Z, TAR.GZ, TAR.XZ).
- **Visor**: árbol de contenido, tamaños y fechas. Puedes extraerlo todo o solo lo seleccionado. Admite arrastrar y soltar.
- **Archivos con contraseña**: la pide al descomprimir.
- **Progreso** con opción de cancelar. Al terminar, muestra el resultado en Finder.
- No sobrescribe nunca: si ya existe, crea `nombre 2`. Limpia `__MACOSX` y `.DS_Store`.
- Funciona sin dependencias gracias a `libarchive` (`bsdtar`), que viene con macOS.

### Formatos

ZIP, RAR (v4 y v5), 7Z, TAR, GZ, TGZ, BZ2, XZ, ISO, CAB, CPIO, XAR, LHA, JAR/APK, CBZ/CBR…

Si instalas 7-Zip (`brew install sevenzip`), 7unpack lo usa automáticamente. Así funcionan los RAR cifrados, los archivos multivolumen (`.part1.rar`, `.7z.001`) y más formatos.

## Instalación

Requisitos: macOS 14 o posterior y las Command Line Tools (`xcode-select --install`). No hace falta Xcode.

```bash
git clone <repo> && cd 7unpack
./build.sh install
```

Esto compila la app como binario universal (Apple Silicon + Intel), la copia a `/Applications`, activa la extensión y reinicia Finder.

Si el menú no aparece, ve a **Ajustes del Sistema → General → Ítems de inicio y extensiones → Extensiones de Finder** (o *Privacidad y seguridad → Extensiones → Añadidos de Finder*) y activa **7unpack**.

Alternativa: también aparece en *clic derecho → Servicios → 7unpack: Descomprimir*.

## Cómo funciona

```
Finder ──clic derecho──▶ FinderExt.appex (sandbox)
                              │  sevenunpack://run?action=extractHere&path=…
                              ▼
                         7unpack.app ──▶ bsdtar / 7zz ──▶ carpeta temporal ──▶ destino final
```

La extensión está en sandbox y no toca archivos: le pasa la orden a la app por un esquema de URL. La app extrae en una carpeta temporal oculta dentro del destino y después mueve el resultado, así que nunca quedan extracciones a medias.

| Archivo | Contenido |
|---|---|
| `Sources/App/Archiver.swift` | Motor: listar, extraer y comprimir (bsdtar / 7-Zip) |
| `Sources/App/Jobs.swift` | Tareas en segundo plano y ventana de progreso |
| `Sources/App/BrowserView.swift` | Visor de contenido y diálogo de compresión |
| `Sources/App/main.swift` | Ciclo de vida, menú, esquema URL y Servicios |
| `Sources/FinderExt/FinderSync.swift` | Extensión del menú contextual |
| `build.sh` | Compilación sin Xcode, firma ad-hoc e instalación |

## Desinstalar

```bash
pluginkit -r /Applications/7unpack.app/Contents/PlugIns/FinderExt.appex
rm -rf /Applications/7unpack.app && killall Finder
```

## Licencia

MIT
