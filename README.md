# PicQuery Perso

Version personnelle de [PicQuery](https://github.com/greyovo/PicQuery) (recherche de photos en langage naturel, 100 % hors ligne), avec deux ajouts pensés pour les grosses galeries (des dizaines de milliers de photos).

**Télécharger :** page [Releases](../../releases/latest) →
- Android : `PicQuery-Perso-build-N.apk`
- Windows : `PicQuery-Perso-build-N-windows-setup.exe` (installateur non signé : au premier lancement, « Informations complémentaires » puis « Exécuter quand même »)

## Ce qui change par rapport à l'original

### 1. L'indexation continue en arrière-plan

Avant, Android gelait l'appli dès qu'on la quittait ou qu'on verrouillait l'écran : l'indexation se mettait en pause.

Maintenant, pendant l'indexation, l'appli lance un **service de premier plan** avec une notification « Indexing photos » qui affiche l'album et la progression (par exemple `Camera : 2210 / 3157`). Tant que cette notification est là, Android laisse l'appli tourner, même écran verrouillé ou sur une autre appli. Un *wake lock* partiel empêche le processeur de s'endormir.

La notification disparaît d'elle-même quand l'indexation se termine, est mise en pause ou est arrêtée.

Android 12 et plus refuse de démarrer ce service quand l'appli est déjà en arrière-plan. Pour que ça ne casse pas l'indexation :

- le service démarre **dès le début du chargement de l'album** (pendant que l'appli est encore à l'écran), pas seulement au début de l'analyse ;
- son arrêt est retardé de 5 secondes, pour qu'un album en file d'attente ou l'analyse qui suit un chargement réutilise le même service ;
- si Android refuse quand même le démarrage, il est retenté automatiquement dès que l'appli revient au premier plan (et noté dans les journaux).

Si les notifications de l'appli sont désactivées, Android fait quand même tourner le service mais cache sa notification ; l'appli le signale une fois.

### 2. Export et import de l'index

Deux nouvelles entrées dans **Paramètres** :

- **Export index** : crée une copie complète et cohérente de l'index (albums + vecteurs de toutes les photos), puis ouvre le menu de partage pour l'enregistrer sur Drive, dans Fichiers, etc.
- **Import index** : choisit un fichier exporté, vérifie que c'est bien une base SQLite, puis remplace l'index au prochain démarrage de l'appli.

Après un import, l'indexation reprend **là où elle s'était arrêtée** : PicQuery reconnaît chaque photo par son chemin et sa date de modification, donc le bouton d'actualisation ↻ de la page Albums saute les photos déjà faites, ajoute les nouvelles et retire celles qui ont été supprimées.

Utile pour réinstaller l'appli ou changer de version sans tout réindexer.

### 3. Gros albums (50 000 photos et plus)

Avant, ajouter un très gros album pouvait figer l'appli pendant de longues minutes, voire déclencher « PicQuery ne répond pas ». Corrections :

- **Chargement de l'album** : les photos sont récupérées par paquets de 1 000, avec une fenêtre de progression (« Preparing album… 12000 / 50000 »). Le chemin de chaque photo est reconstruit à partir des infos qu'Android fournit déjà, au lieu d'une requête par photo ; la requête individuelle ne sert plus que de secours (carte SD par exemple).
- **Préparation de l'index** : les photos déjà indexées sont retrouvées en une seule lecture de la base et reliées à l'album en une seule transaction, au lieu d'une requête et d'une écriture par photo. Le reste des vérifications laisse respirer l'interface toutes les 250 photos.
- **Mise à jour** : la détection des photos supprimées comparait chaque photo à toute la liste (des milliards d'opérations pour 50 000 photos) ; elle utilise maintenant une recherche instantanée. La suppression en base se fait par paquets de 500 pour rester sous la limite de SQLite.
- **Dossiers illisibles** : un sous-dossier système ou caché illisible n'interrompt plus l'indexation de tout l'album.

### 4. Reprise de l'indexation

- **Photos illisibles mémorisées** : une photo qui échoue (fichier abîmé, format non pris en charge) est notée dans une table `failed_images` avec sa date de modification. Elle n'est plus réessayée à chaque reprise (sauf si le fichier change), et l'album peut enfin être marqué complet. Avant, le compteur reculait à chaque reprise et l'album restait « incomplet » pour toujours.
- **Rien n'est perdu à la pause** : les photos déjà analysées sont enregistrées avant de s'arrêter (avant, jusqu'à 10 photos étaient jetées à chaque pause).
- **Vérification légère après une pause** : on compare seulement le nombre de photos de l'album, au lieu de relister tout l'album en silence.
- **« Continuer » affiche la progression** du chargement de l'album, et un double appui ne lance plus deux chargements.

### 5. Nouvelles photos

- **Mise à jour incrémentale** : pour un album déjà complet, seules les photos ajoutées depuis la dernière indexation sont listées (filtre sur la date de modification) et analysées. Une nouvelle photo est indexée en quelques secondes, même dans un album de 50 000 photos, au lieu de relister l'album entier. Si des photos ont été supprimées, l'album est resynchronisé en entier.
- **Le bouton de mise à jour fonctionne sur Android** : il passait par une fonction prévue pour les dossiers d'ordinateur, qui ignorait les albums du téléphone.
- **Détection rapide** : l'appli écoute les changements de la galerie et vérifie aussi au retour au premier plan, au lieu de ne vérifier qu'au démarrage.
- **Option « Index new photos automatically »** (Paramètres, désactivée par défaut) : si elle est activée, les nouvelles photos sont indexées dès qu'elles apparaissent pendant que PicQuery est ouvert. Sinon, elles sont seulement signalées comme mise à jour disponible.

### 6. Pause et reprise par album

- Le menu ⋮ de chaque album propose **Pause indexing**, **Continue indexing** et **Remove from queue** selon son état.
- **File d'attente** : appuyer sur Continuer (▶) pendant qu'un autre album s'indexe met l'album en attente (icône ⏳, « Queued »). Il démarre automatiquement quand l'album en cours se termine ou est mis en pause. L'icône ⏳ ou le menu le retire de la file.
- Mettre en pause l'album en cours lance l'album suivant de la file.

### 7. Résultats de recherche

- **Nombre de résultats libre** (1 à 1 000) : dans les Paramètres ou directement depuis la barre des résultats (la recherche est relancée avec ce nombre).
- **« Load more results at the end »** (option, désactivée par défaut) : ajoute des résultats par paquets de la taille choisie, jusqu'à 5 000. En tri par pertinence normal, ils se chargent tout seuls en arrivant en bas. Dans les autres tris, un bouton « Load N more (the list will be re-sorted) » les ajoute : la liste est retriée, la vue reste sur la même photo, et les nouvelles photos portent un badge « New » quelques secondes.
- **Texte sous chaque image** : rang et score relatif (`#12 · 87%`, 100 % = meilleur résultat de la recherche), album et date. En mode liste : nom du fichier, album, date, résolution et taille.
- **Affichage** : liste, ou 1 à 6 images par ligne ; pincer l'écran change le nombre de colonnes. Le choix est mémorisé.
- **Tri** : pertinence, date, nom de fichier (tri naturel : IMG_2 avant IMG_10) ou album ; le bouton ⇅ inverse n'importe quel tri. Mémorisé.
- **Filtres** (sur les résultats chargés) : albums, période (7 jours, 30 jours, 1 an), score minimum.
- **Barre de défilement** à droite, qu'on peut attraper et faire glisser, avec une bulle `#250 / 500` pendant le défilement.

### 8. Version Windows

Toutes les améliorations qui ne sont pas propres à Android (résultats, gros dossiers, reprise, export/import) sont aussi dans la version PC. Spécificités :

- Elle s'installe **à côté** de PicQuery officiel (nom « PicQuery Perso », identifiant d'installation distinct, dossier `%LOCALAPPDATA%\Programs\PicQuery Perso`).
- Index, réglages et journaux sont rangés dans `%APPDATA%\Grey\PicQuery Perso`, et non dans le dossier Documents partagé avec l'officiel.
- L'export de l'index demande un dossier d'enregistrement au lieu du menu de partage.
- Ctrl + molette, ou Ctrl + / Ctrl -, change le nombre d'images par ligne.
- La proposition de mise à jour vers la version officielle est désactivée (elle installerait une autre appli).
- Installateur en anglais, chinois ou français selon la langue de Windows.
- **Réglage « Image model runs on »** (Paramètres, Windows) : Automatic (carte graphique via DirectML, comme l'original), Processor (CPU) ou Graphics card (GPU). Avec une puce graphique intégrée, le processeur est souvent plus rapide, car les photos sont analysées une par une. Le réglage indique le moteur réellement utilisé et s'applique au prochain démarrage.

### Journal de vitesse

Toutes les 100 photos, le journal (Paramètres → View logs) contient une ligne « Index pace » : temps réel par photo, photos par seconde, et la répartition moyenne entre lecture du fichier, décodage et modèle, avec le moteur utilisé. Pratique pour comparer CPU et GPU, ou repérer des photos lentes à lire (OneDrive, disque externe).

### 9. Spécifique à cette version perso

- Identifiant d'appli `me.grey.picquery.perso` et nom « PicQuery Perso » : elle s'installe **à côté** de la version officielle sans conflit (chacune a son propre index).
- Build automatique : chaque push sur `main` lance le workflow *Build PicQuery Perso (Android + Windows)* qui publie l'APK et l'installateur Windows dans les Releases. La clé de signature est générée par GitHub Actions et gardée dans le cache (aucune clé dans le dépôt). Si ce cache expire, une nouvelle clé est créée : il faut alors exporter l'index, désinstaller, réinstaller et réimporter.

## Fichiers modifiés

| Fichier | Rôle |
|---|---|
| `android/.../IndexingService.kt` | Nouveau service de premier plan + notification + wake lock |
| `android/.../MainActivity.kt` | Canal `picquery/indexing_service` (start / update / stop) |
| `android/app/src/main/AndroidManifest.xml` | Permissions `FOREGROUND_SERVICE(_SPECIAL_USE)`, `WAKE_LOCK`, `POST_NOTIFICATIONS` + déclaration du service |
| `lib/src/utils/background_indexing.dart` | Côté Dart : démarre / met à jour / arrête le service |
| `lib/src/managers/indexing_manager.dart` | Branche le service sur le début, la progression, la fin et la pause de l'indexation |
| `lib/src/utils/index_backup.dart` | Export (`VACUUM INTO`) et import (remplacement au démarrage) de l'index |
| `lib/src/engine/db.dart` | `exportTo()`, table `failed_images`, liaison des photos déjà indexées en une transaction, suppression par paquets |
| `lib/src/utils/app_startup.dart` | Applique un import en attente avant d'ouvrir la base |
| `lib/src/pages/settings_page.dart` | Les deux entrées Export / Import |
| `lib/src/utils/path_selector.dart` | Chargement des albums par paquets, chemins sans requête par photo, fenêtre de progression |
| `lib/src/engine/indexer.dart` | Préparation par lots, échecs mémorisés, sauvegarde à la pause, mode incrémental, dossiers illisibles ignorés |
| `lib/src/managers/indexing_manager.dart` | Reprise, mise à jour incrémentale, écoute de la galerie, option d'indexation auto, pause/reprise par album et file d'attente |
| `lib/src/widgets/album_grid_card.dart`, `lib/src/pages/album_manage_page.dart` | Menu pause / reprise / retirer de la file, état « Queued » |
| `lib/src/stores/settings_store.dart` | Réglage « Index new photos automatically » |
| `lib/src/app_shell.dart` | Démarre l'écoute de la galerie |
| `lib/src/pages/search_results_page.dart`, `lib/src/widgets/search_results_view.dart` | Barre d'outils, tri, filtres, affichage liste / colonnes, textes, barre de défilement, chargement de résultats supplémentaires |
| `lib/src/managers/search_manager.dart`, `lib/src/widgets/result_count_dialog.dart` | Nombre de résultats libre, réglages d'affichage et de tri mémorisés |
| `lib/src/engine/api.dart`, `lib/src/engine/models.dart` | Infos des résultats (album, date, taille, résolution), `searchMoreResults()` |
| `windows/installer/picquery.iss`, `windows/runner/*` | Nom « PicQuery Perso », identifiant d'installation distinct, installateur en français |
| `lib/src/utils/app_data_dir.dart` (+ `app_startup`, `settings_store`, `app_logger`, `index_backup`) | Dossier de données propre sur ordinateur |
| `lib/src/services/update_service.dart` | Pas de proposition de mise à jour vers l'officielle |
| `lib/src/engine/ort_engine.dart`, `lib/src/widgets/compute_backend_tile.dart` | Choix du moteur de calcul (Auto / CPU / GPU) |
| `lib/l10n/*` | Textes en anglais, chinois simplifié et traditionnel |

L'interface de l'appli reste en anglais ou en chinois : PicQuery n'a pas de traduction française.

---

*Ci-dessous : le README d'origine de PicQuery.*

# PicQuery

English | [中文](README_zh.md)

![PicQuery](README_assets/cover_en.jpg)

PicQuery is an offline image search app. It indexes local folders or photo albums and lets you search them with text or a similar image. Photos, indexes, and model inference stay on your device.

Features include folder and album indexing, Chinese-to-English query translation, image similarity search, folder-scoped search, incremental index updates, and dark mode.

> ✨ PicQuery V2 has been completely rewritten in Flutter and adds desktop support for Windows, macOS, and Linux. Its database is not compatible with the previous version, so you must rebuild your image indexes after upgrading.
>
> The Play Store version has not yet been updated.

## Install

Download the package for your platform from [GitHub Releases](https://github.com/greyovo/PicQuery/releases).

### macOS

Because the app is not signed or notarized with a paid Apple Developer account, macOS may prevent it from opening. To allow it, open Terminal and run:

```bash
sudo xattr -rd com.apple.quarantine "/Applications/PicQuery.app"
```

## Build from source

Install Git, [Git LFS](https://git-lfs.com/), Flutter 3.47.4 (stable), and the Flutter toolchain required by your target platform.

```bash
git lfs install
git clone https://github.com/greyovo/PicQuery.git
cd PicQuery
git lfs pull
flutter pub get
```

Before running or building the app, `assets/models/` must contain:

- `mobileclip2_s0_visual.onnx`
- `mobileclip2_s0_text.onnx`
- `mt_zho-eng.fp32.quantized.onnx` // Stored with Git LFS

Models are exported by `export.sh` in [`greyovo/picquery-models`](https://github.com/greyovo/picquery-models). Install [uv](https://docs.astral.sh/uv/getting-started/installation/), then run:

```bash
bash ci/prepare_models.sh
```

The script uses the sibling directory `../picquery-models` by default. If missing, it clones the repository, installs dependencies, exports models, and copies them into `assets/models/`. `ci/build.sh` runs this preparation automatically before building the app.

Run the app:

```bash
flutter run

# For lint and tests
flutter analyze lib/
flutter test
```

## Contributing and acknowledgments

Issues and pull requests are welcome. Please include reproduction steps, the affected platform, and relevant check output. Model or preprocessing changes should include numerical and retrieval validation.

PicQuery builds on Apple [MobileCLIP](https://github.com/apple/ml-mobileclip). Thanks to [@mazzzystar](https://github.com/mazzzystar) and [@Young-Flash](https://github.com/Young-Flash) for their help; see the [original discussion](https://github.com/mazzzystar/Queryable/issues/12).

- [mazzzystar/Queryable](https://github.com/mazzzystar/Queryable), the inspiration for this project and an [iOS app](https://apps.apple.com/us/app/queryable-find-photo-by-text/id1661598353)
- [IacobIonut01/Gallery](https://github.com/IacobIonut01/Gallery)

## License

The project source is available under the [MIT License](LICENSE). Third-party dependencies and model assets retain their respective licenses, including the [Apple MobileCLIP model license](https://github.com/apple/ml-mobileclip/blob/main/LICENSE_MODELS).
