# UPnPCast

Application macOS native pour envoyer une vidéo locale vers un téléviseur UPnP/DLNA
(Philips, Samsung, LG, Sony…), avec choix de la piste audio et des sous-titres.

## Prérequis (utiliser l'application)

| Dépendance | Pourquoi | Installation |
|---|---|---|
| macOS 12 ou plus récent | — | — |
| [Homebrew](https://brew.sh) | installe `ffmpeg-full` | voir le site |
| `ffmpeg-full` | analyse, conversion, sous-titres | `brew install ffmpeg-full` |

`ffmpeg-full` est indispensable : le `ffmpeg` standard de Homebrew est compilé **sans
libass**, donc sans incrustation des sous-titres texte.

### Installation automatique

```bash
./install.sh
```

Le script vérifie macOS, Homebrew et `ffmpeg-full`, installe ce qui manque, puis
contrôle que `ffprobe` et le filtre `subtitles` sont disponibles. Relancé, il ne fait rien.

Pour un simple diagnostic, sans rien modifier :

```bash
./install.sh --check   # code 1 si une dépendance manque
```

### Vérification manuelle

`ffmpeg-full` est *keg-only* : il n'est pas lié dans le `PATH`. Utilisez donc son chemin
complet, sinon vous testez le `ffmpeg` standard :

```bash
/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg -filters | grep subtitles
```

Sur un Mac Intel, remplacez `/opt/homebrew` par `/usr/local`.

L'application cherche ffmpeg dans cet ordre : `/opt/homebrew/opt/ffmpeg-full/bin`,
`/usr/local/opt/ffmpeg-full/bin`, `/opt/homebrew/bin`, `/opt/anaconda3/bin`,
`/usr/local/bin`, `/opt/local/bin`, `/usr/bin`. La première version trouvée qui gère le
filtre `subtitles` est utilisée.

### Si l'application affiche un bandeau

- **Homebrew n'est pas installé** : installez-le depuis https://brew.sh.
- **ffmpeg-full n'est pas installé** : bouton « Installer » dans l'application, ou
  `brew install ffmpeg-full`.
- **Sous-titres texte indisponibles** : un `ffmpeg` sans libass a été trouvé (souvent
  celui d'Anaconda). Installez `ffmpeg-full` ; l'application le préférera.

## Compiler depuis les sources

Xcode ou les Command Line Tools sont nécessaires **uniquement pour compiler** :

```bash
xcode-select --install   # ou installer Xcode
./build.sh               # crée dist/UPnPCast.app
./build.sh --run         # compile puis ouvre l'application
./build.sh --quiet       # masque la sortie de swift build
```

Le projet n'a **aucune dépendance Swift tierce** : `swift build` fonctionne hors ligne.
Le binaire produit est universel (arm64 + x86_64) et cible macOS 12.

L'application est signée en ad-hoc ; au premier lancement, macOS peut demander
l'autorisation « réseau local » (nécessaire pour découvrir la TV et lui servir la vidéo).

## Utilisation

1. Ouvrir `dist/UPnPCast.app`.
2. Glisser la vidéo dans la fenêtre, ou cliquer « Choisir un fichier… ».
   Formats acceptés : MP4, MKV, AVI, MOV, WebM, M4V, TS/M2TS, WMV, FLV, MPG/MPEG.
3. Choisir la TV dans la liste (« Actualiser » pour relancer la recherche).
4. Choisir la piste audio et, si besoin, une piste de sous-titres.
5. Cliquer « Caster ». « Arrêter » coupe la lecture et le serveur local.

### Sous-titres externes

Le bouton **+** à côté du sélecteur de sous-titres ajoute un sous-titre qui n'est pas
dans la vidéo :

- **Fichier…** : un `.srt`, `.ass`, `.ssa` ou `.vtt` local.
- **Depuis une URL…** : un lien `http(s)` vers l'un de ces formats (5 Mo maximum).

Le fichier est converti en ASS UTF-8 et incrusté comme une piste intégrée. L'encodage
est détecté automatiquement (UTF-8, UTF-16, sinon Windows-1252 — fréquent pour les
`.srt` français). Un **décalage** de -30 à +30 s est disponible quand un sous-titre
externe est sélectionné, pour resynchroniser.

Les sous-titres externes sont oubliés quand on charge une autre vidéo.

## Fonctionnement

- **Lecture directe** quand c'est possible : MKV ou MP4/M4V en H.264 avec audio
  AC3/AAC/MP3, première piste audio, sans sous-titre. Le fichier est servi tel quel
  en HTTP avec support des requêtes `Range`.
- **Conversion à la volée** sinon : ffmpeg produit un flux MPEG-TS (H.264 + AAC 256 kb/s)
  servi par le serveur local. La vidéo est copiée si elle est déjà en H.264, sinon
  réencodée en `libx264 -preset veryfast`, avec passage en 1080p si la source est plus grande.
- Sous-titres texte : incrustés via le filtre `subtitles` (libass).
- Sous-titres bitmap (PGS, VobSub) : incrustés via `overlay`.

## Limites de la v1

- Pas d'avance/retour pendant une conversion (le flux est séquentiel).
- 4K/HDR : meilleur effort, la conversion réduit à 1080p et ne mappe pas le HDR.
- Une seule TV à la fois, pas de file d'attente.
- Les pistes de sous-titres non reconnues (exotiques) sont désactivées dans l'interface.
- Sous-titres externes : formats texte seulement (SRT, ASS, SSA, VTT), pas les formats
  image (.sup, .idx/.sub).
- Avec un VPN ou plusieurs interfaces réseau actives, la découverte SSDP peut ne rien trouver.

## Tests

```bash
swift test
```

Les tests couvrent l'analyse ffprobe, le choix du mode de lecture, le serveur HTTP
(requêtes `Range`, flux, déconnexion client), l'analyse des réponses SSDP/SOAP et la
détection des dépendances. Aucun test ne contacte de téléviseur.

## Licence

MIT — voir [LICENSE](LICENSE).
