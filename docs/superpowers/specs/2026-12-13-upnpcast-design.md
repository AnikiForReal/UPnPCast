# UPnPCast — Design v1

Date : 2026-12-13 (mis à jour 2026-12-14)
Statut : approuvé par Walid

## Intention

Application macOS native pour envoyer un fichier vidéo local vers un téléviseur UPnP/DLNA, avec choix de la piste audio et des sous-titres. Elle remplace le script Python manuel utilisé pour caster un épisode sur la Philips TV du salon.

## Objectifs

- Glisser-déposer un fichier, ou le choisir via un sélecteur.
- Détecter les renderers UPnP/DLNA du réseau et en choisir un.
- Lister les pistes audio et les sous-titres du fichier.
- Lire les formats vidéo courants : MP4, MKV, AVI, MOV, WebM, M4V, TS/M2TS, WMV, FLV, MPG.
- Lancer et arrêter la lecture sur la TV.
- Sous-titres incrustés : texte (SRT/ASS/SSA/mov_text/WebVTT) et image (PGS/VobSub).

## Non-objectifs v1

- Avance/retour rapide dans les flux convertis.
- Sous-titres « soft » servis séparément à la TV.
- Gestion multi-TV simultanée.
- Distribution signée/notariée.
- Garantie de lecture 4K/HDR : la cible de conversion est 1080p SDR ; 4K/HDR en meilleur effort.

## Anti-objectifs

- Ne pas toucher à la TV pendant que Walid regarde son épisode : aucun test de lecture sans son feu vert.
- Ne pas réencoder quand une lecture directe ou une copie de flux suffit.

## Contraintes

- macOS 12+, Swift 5, SwiftUI, interface en français.
- ffmpeg/ffprobe cherchés dans `/opt/homebrew/opt/ffmpeg-full/bin`, `/opt/homebrew/bin`, `/opt/anaconda3/bin`, `/usr/local/bin`, `/usr/bin`.
- Sous-titres texte : ffmpeg-full (libass) requis. Sans lui, ces pistes sont désactivées avec un message ; les sous-titres image PGS/VobSub marchent avec le ffmpeg standard.
- Projet dans `/Users/walidlahiani/Documents/Projets/UPnPCast`.
- TV de test : Philips à `192.168.49.1` (AVTransport:3). C'est la cible validée ; les autres renderers découverts sont en meilleur effort.

## Approches considérées

1. **Swift/SwiftUI + ffmpeg/ffprobe (retenue)** : app native unique, conversion à la demande, serveur HTTP et pile UPnP intégrés. Réutilise les connaissances validées avec MirrorCast et le script de cast.
2. GUI Python autour du script actuel : plus rapide, mais pas native et dépendante d'un runtime Python.
3. VLCKit : dépendance lourde et UPnP peu adapté.

## Compatibilité et stratégie de lecture

Profils directs connus pour la Philips (issus de son `GetProtocolInfo` et d'un test réel) :

- MKV / H.264 / AC3 : validé en lecture directe dans cette session.
- MP4 / H.264 / AAC ou AC3 : annoncé par la TV.
- MPEG-TS ou MPEG-PS / MPEG-2 / AC3 ou MP2 : annoncé par la TV.
- MPEG-TS / H.264 / AAC : profil de conversion, à valider sur la TV.

Règles v1 :

- Lecture directe seulement si le fichier est dans un profil direct, que la piste audio choisie est la piste par défaut et qu'aucun sous-titre n'est sélectionné.
- Sinon ffmpeg prépare un flux MPEG-TS H.264/AAC en mappant la piste audio choisie. La vidéo est copiée si elle est déjà en H.264, réencodée sinon (`libx264`, `veryfast`).
- Sous-titres texte : filtre ffmpeg `subtitles`.
- Sous-titres image PGS/VobSub : `filter_complex` avec `overlay`.
- Les codecs de sous-titres non gérés sont affichés comme « non supportés » et ne peuvent pas être sélectionnés.
- Sources 4K : réduction en 1080p si conversion nécessaire. HDR : meilleur effort, pas de tone mapping garanti en v1.

## Fonctionnement

- `ffprobe` produit du JSON : format, durée, flux audio (index, langue, titre, codec, canaux) et sous-titres (index, langue, titre, codec).
- Découverte SSDP `M-SEARCH` sur `239.255.255.250:1900`, puis description XML du renderer pour obtenir le control URL AVTransport.
- Lecture directe : le fichier est servi tel quel avec support des requêtes HTTP Range.
- Conversion : ffmpeg écrit sur stdout, servi en HTTP local. Le serveur accepte les sondes GET/HEAD de la TV et les requêtes Range pour la lecture directe.
- Sous-titres incrustés : le réencodage vidéo est obligatoire, audio mappé sur la piste choisie.
- UPnP : `SetAVTransportURI` avec métadonnées DIDL-Lite, puis `Play`. `Stop` pour arrêter. Suivi d'état via `GetTransportInfo`.
- Le serveur HTTP écoute sur le réseau local, port dynamique, et s'arrête avec la session.

## Références validées

- MirrorCast audité : `/private/var/folders/54/6f5zdh_162s15szfxf5y8bnc0000gn/T/opencode/mirrorcast-macos` (SSDP, SOAP, profils ffmpeg, particularités Philips : MPEG-PS, taille < 2^31, sondes Range exactes).
- Script de cast fonctionnel de cette session : `/private/var/folders/54/6f5zdh_162s15szfxf5y8bnc0000gn/T/opencode/play_video.py`.
- Test réel : MKV H.264 High 1080p + AC3 5.1 lu en direct sur la Philips avec MIME `video/x-matroska`, `DLNA.ORG_PN=AVC_MKV_HP_HD_AC3`, serveur HTTP avec Range. Les erreurs de connexion reset des sondes TV sont normales.
- Le profil de conversion MPEG-TS/H.264/AAC n'a pas encore été validé sur la TV.

## Interface

Fenêtre unique en français :

```
┌──────────────────────────────────────────┐
│  Dépose une vidéo ici                    │
│  ou [Choisir un fichier…]                │
│                                          │
│  Fichier : S3-E1.mkv                     │
│  TV : [ Philips TV            ▾ ] [↻]    │
│  Audio : [ French AC3 5.1     ▾ ]        │
│  Sous-titres : [ Aucun        ▾ ]        │
│  Statut : prêt / lecture / erreur        │
│  [ Caster ]  [ Arrêter ]                 │
└──────────────────────────────────────────┘
```

## Tests

- Tests unitaires : parsing ffprobe, mapping des extensions/MIME, génération DIDL-Lite, parsing SSDP/description, construction des commandes ffmpeg (copie, audio, sous-titres texte, sous-titres image).
- Test local du serveur HTTP : réponse 200, réponse 206 Range, Content-Length exact.
- Test d'intégration ffmpeg local : conversion d'un court extrait du fichier de Walid, sans envoyer quoi que ce soit à la TV.
- Tests sur la TV (profil direct et profil converti, audio, sous-titres) : uniquement après autorisation explicite de Walid.

## Ce qui reste au builder

- Structure exacte des fichiers Swift et découpage des types.
- Choix du port HTTP et gestion des erreurs réseau.
- Détails du style SwiftUI.