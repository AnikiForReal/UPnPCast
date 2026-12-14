# UPnPCast

Application macOS native pour envoyer une vidéo locale vers un téléviseur UPnP/DLNA
(Philips, Samsung, LG, Sony…), avec choix de la piste audio et des sous-titres.

## Prérequis

- macOS 12 ou plus récent.
- `ffmpeg` et `ffprobe` installés. Homebrew :

  ```bash
  brew install ffmpeg
  ```

- Sous-titres texte (SRT, ASS, WebVTT…) incrustés dans l'image : il faut une version
  d'ffmpeg compilée avec libass. Avec Homebrew :

  ```bash
  brew install ffmpeg-full
  ```

  UPnPCast cherche ffmpeg dans cet ordre : `/opt/homebrew/opt/ffmpeg-full/bin`,
  `/opt/homebrew/bin`, `/opt/anaconda3/bin`, `/usr/local/bin`, `/opt/local/bin`,
  `/usr/bin`. La première version trouvée qui gère le filtre `subtitles` est utilisée.

## Compilation

```bash
./build.sh          # crée dist/UPnPCast.app
./build.sh --run    # compile puis ouvre l'application
```

L'application est signée en ad-hoc ; au premier lancement, macOS peut demander
l'autorisation « réseau local » (nécessaire pour découvrir la TV et lui servir la vidéo).

## Utilisation

1. Ouvrir `dist/UPnPCast.app`.
2. Glisser la vidéo dans la fenêtre, ou cliquer « Choisir un fichier… ».
   Formats acceptés : MP4, MKV, AVI, MOV, WebM, M4V, TS/M2TS, WMV, FLV, MPG/MPEG.
3. Choisir la TV dans la liste (« Actualiser » pour relancer la recherche).
4. Choisir la piste audio et, si besoin, une piste de sous-titres.
5. Cliquer « Caster ». « Arrêter » coupe la lecture et le serveur local.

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
- Avec un VPN ou plusieurs interfaces réseau actives, la découverte SSDP peut ne rien trouver.

## Tests

```bash
swift test
```

Les tests couvrent l'analyse ffprobe, le choix du mode de lecture, le serveur HTTP
(requêtes `Range`, flux, déconnexion client) et l'analyse des réponses SSDP/SOAP.
Aucun test ne contacte de téléviseur.

## Licence

MIT — voir [LICENSE](LICENSE).
