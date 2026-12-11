# Spare Roll: store listing draft

Draft 2026-12-11. English (U.S.) and Spanish (Mexico). Counts are characters as App Store Connect counts them. The Developer ID download page reuses the description. Everything below must stay true for the build that ships: the App Store build is PhotoKit-only, so no sentence mentions Full Disk Access, Python or scripts.

Voice: plain and short, a person telling another person. No price claim and no ranking claim (App Review 2.3.7). The Spanish is written for Mexico, not translated word by word (tú, "respaldo", "video").

## English (U.S.)

| Field | Text | Count |
|---|---|---|
| Name | Spare Roll: Photo Backup | 24 / 30 |
| Subtitle | Back up iCloud Photo originals | 30 / 30 |
| Promotional text (editable without a new build) | Copy the full-quality originals from your iCloud Photos library to your own disk or NAS, and see exactly what is safe. | 118 / 170 |
| Keywords (comma-separated, no spaces after commas; the name is already indexed) | `icloud,originals,nas,external drive,raw,video,export,archive,immich,library,disk,storage,free up` | 96 / 100 |

### Description (1118 / 4000)

Spare Roll copies the original photos and videos from your iCloud Photos library to a place you own: an external disk, a NAS or a folder on your Mac.

Your library keeps growing and iCloud storage costs money every month. Spare Roll lets you keep your own full-quality copy first, so you know what is safe before you free up space.

What it does
• Scans your Photos library and shows what still needs a copy.
• Backs up the original of every photo and video, one file per item, with the original name and date.
• Downloads items that are only in iCloud, with progress.
• Checks every copy against the original (size and SHA-256).
• Remembers what is already saved, so nothing is copied twice.
• Keeps RAW and JPEG pairs, and videos.
• Optionally updates your own Immich server so you can browse the backup.

Private by design
• No account, no ads, no analytics. Nothing leaves your Mac except the files you send to your own storage.
• Spare Roll never deletes anything from your Photos library.

Free. Spare Roll is an independent app and is not affiliated with Apple. Keep a second copy of anything you can't replace.

## Español (México)

| Field | Text | Count |
|---|---|---|
| Name | Spare Roll: Respaldo de fotos | 29 / 30 |
| Subtitle | Respalda originales de iCloud | 29 / 30 |
| Promotional text (editable without a new build) | Copia los originales en calidad completa de tu biblioteca de Fotos de iCloud a tu propio disco o NAS, y ve con claridad qué está a salvo. | 137 / 170 |
| Keywords (comma-separated, no spaces after commas; the name is already indexed) | `icloud,originales,nas,disco externo,raw,video,exportar,archivo,immich,biblioteca,almacenamiento` | 95 / 100 |

### Description (1201 / 4000)

Spare Roll copia las fotos y los videos originales de tu biblioteca de Fotos de iCloud a un lugar que es tuyo: un disco externo, un NAS o una carpeta en tu Mac.

Tu biblioteca no deja de crecer y el almacenamiento de iCloud cuesta cada mes. Con Spare Roll primero guardas tu propia copia en calidad completa, y así sabes qué está a salvo antes de liberar espacio.

Qué hace
• Revisa tu biblioteca de Fotos y te muestra lo que todavía necesita copia.
• Respalda el original de cada foto y video, un archivo por elemento, con su nombre y fecha originales.
• Descarga lo que solo está en iCloud, con progreso.
• Compara cada copia con el original (tamaño y SHA-256).
• Recuerda lo que ya está guardado, así que nada se copia dos veces.
• Conserva las parejas RAW y JPEG, y los videos.
• Opcionalmente actualiza tu propio servidor Immich para que puedas ver el respaldo.

Privado desde el diseño
• Sin cuenta, sin anuncios, sin analíticas. Nada sale de tu Mac, salvo los archivos que mandas a tu propio almacenamiento.
• Spare Roll nunca borra nada de tu biblioteca de Fotos.

Gratis. Spare Roll es una app independiente y no está afiliada a Apple. Guarda una segunda copia de lo que no puedas reemplazar.

## URLs (GitHub Pages, from the site repo's README)

| Field | URL |
|---|---|
| Support URL | https://amauryvela.github.io/spareroll-site/support/ (Spanish: `/es/support/`) |
| Privacy Policy URL | https://amauryvela.github.io/spareroll-site/privacy/ (Spanish: `/es/privacy/`) |
| Marketing URL (optional) | https://amauryvela.github.io/spareroll-site/ (Spanish: `/es/`) |

If spareroll.com is registered later, only these three fields change. Check that all six pages open before submitting.

## Category

- Primary: **Photography** (matches `LSApplicationCategoryType` in the app).
- Secondary: **Utilities**.

## App Privacy ("nutrition label")

**Data Not Collected.** Spare Roll has no server, account, analytics, ads or third-party SDK. Photos, file names and the backup database stay on the Mac and on the storage the user picks. The optional Immich sync sends data only to the user's own server, which is not the developer. Tracking: **No**.

Verify against the shipping build before submitting: if Sparkle is added to the download build, it is outside this label (App Store build has no updater). The privacy page must say the same.

## Age rating

**4+**. Every content question is None. No web access, no user-generated content, no ads, no purchases.

## Review notes (paste into App Store Connect)

> Spare Roll is a free utility that copies the original photos and videos of the user's Photos library to a folder the user chooses (external disk, NAS or a folder on the Mac). No account or login, no server, no tracking.
>
> To test: open the app, allow access to Photos, choose a destination folder in the first-run screens, then start a backup. A small test library is enough. The app only reads from Photos and writes new files into the chosen folder; it never deletes anything from Photos.
>
> The optional Immich sync needs a user-run Immich server and can be ignored for review.
>
> Encryption: ITSAppUsesNonExemptEncryption is NO.

## Screenshots

Not drafted here. Light and dark, English and Spanish, at the sizes App Store Connect asks for (taken from a non-production build with made-up data, per the Quality bar). Do the upload by hand for the first release.
