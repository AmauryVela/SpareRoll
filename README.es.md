<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png"><img src="docs/icon-light.png" width="160" alt="Ícono de Spare Roll"></picture></p>

<h1 align="center">Spare Roll</h1>

<p align="center">Respalda tu biblioteca de Fotos de iCloud en un disco, NAS o carpeta tuya.</p>

Spare Roll es una app de macOS que respalda los originales de tu biblioteca de Fotos (iCloud) en un disco, NAS o carpeta tuya, un archivo por elemento, y recuerda qué ya está guardado. El respaldo nunca borra nada de Fotos.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/list-dark.png"><img src="docs/screenshots/list-light.png" alt="Ventana principal de Spare Roll: lista de fotos y videos por respaldar"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/grid-dark.png"><img src="docs/screenshots/grid-light.png" alt="Ventana principal de Spare Roll: vista de cuadrícula de fotos y videos"></picture>

Vista de lista y de cuadrícula de la ventana principal.

## Requisitos

- macOS 15 o superior.
- Versión de descarga directa: [osxphotos](https://github.com/RhetTbull/osxphotos), instalado con `pipx install osxphotos`.
- Permisos: **Fotos** (para descargar los originales de iCloud), **Acceso total al disco** (solo en la versión de descarga directa, osxphotos lee la base de Fotos) y **Automatización** (para copiar título, descripción y palabras clave al reemplazar por JPEG).

## Instalación

Descarga el último DMG desde [Releases](https://github.com/AmauryVela/SpareRoll/releases/latest), ábrelo y arrastra Spare Roll a Aplicaciones.

## Compilar desde el código

```
brew install xcodegen
xcodegen generate
scripts/test.sh
scripts/lint.sh
```

## Privacidad

Spare Roll no recopila datos ni usa analíticas. Todo se queda en tu Mac y en el destino de respaldo que elijas. Tráfico de red: la búsqueda de actualizaciones (Sparkle lee el feed de releases en GitHub; puedes apagar la búsqueda automática) y, si lo configuras, tu propio servidor Immich. Opcional y desactivado por defecto: "Respaldar la lista en iCloud Drive" en Ajustes guarda una copia de la lista (no de tus fotos) en iCloud Drive > Spare Roll. El servidor MCP está desactivado por defecto.

## Desinstalar

Cierra Spare Roll y arrástrala a la Papelera. Los archivos respaldados no se tocan. Su lista y registros están en `~/Library/Application Support/SpareRoll` y `~/Library/Logs/SpareRoll`.

## Agradecimientos

Spare Roll usa [Sparkle](https://sparkle-project.org) (para las actualizaciones de la app descargada) y llama a [osxphotos](https://github.com/RhetTbull/osxphotos) de Rhet Turnbull (se instala aparte, no viene incluido). Ambos tienen licencia MIT; ver [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Las licencias también están en la app: Acerca de → Licencias de código abierto.

## Contribuir y licencia

Ver [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md). Licencia [MIT](LICENSE).
