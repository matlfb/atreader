# atreader — Étagère, a home screen for KOReader on e-ink readers

*(English summary below)*

Plugin KOReader qui remplace l'explorateur de fichiers par un écran d'accueil à quatre onglets
(Accueil, Articles, Activité, Librairie), une page Réglages et des fiches livre, alimentés par
**atproto** : tes livres [BookHive](https://bookhive.buzz), l'activité de tes contacts, tes abonnements RSS
et les articles standard.site. Conçu pour une Kindle Basic (600×800) et testé aussi en 1072×1429.

> Projet personnel, testé sur Kindle Basic 10e génération (jailbreak) avec KOReader v2026.07.1.
> Fourni tel quel, sans garantie.

## Ce que ça fait
- Ouverture automatique au lancement de KOReader ; appui long sur l'heure pour quitter vers la Kindle.
- Un livre « en cours » s'ouvre directement dans le lecteur, à l'avancement noté sur BookHive.
- Articles lisibles hors ligne (HTML nettoyé + images), défilement vertical avec colonne ▲/▼,
  balayage horizontal pour passer à l'article suivant/précédent, coche « Lu » puis suppression.
- Français / English (change aussi le clavier : AZERTY / QWERTY), pourcentage et heure en bas du lecteur,
  couverture en veille, icônes batterie et réglages.

## Installer
1. Copier `shelfui.koplugin/` dans `koreader/plugins/` de la liseuse, relancer KOReader.
2. Générer les données depuis un ordinateur (aucun mot de passe, lecture publique uniquement) :
   ```bash
   python3 mac/sync.py ton-handle.bsky.social
   ```
   (`sips` est utilisé pour les miniatures : macOS.) Puis copier `mac/out/` dans `koreader/shelfui/` sur la liseuse.
3. Option : Réglages > « Actualiser maintenant » met à jour livres et activité directement sur la liseuse (Wi-Fi).
   Les articles ne sont mis à jour que par `mac/sync.py`.

## Vie privée et sécurité
- Tout ce qui est lu est public. **Aucune écriture** sur ton compte atproto.
- Le mot de passe d'application atproto (jamais ton vrai mot de passe) et le mot de passe de synchro BookHive
  sont enregistrés **en clair** dans les réglages de KOReader sur la liseuse. N'utilise que des mots de passe révocables.
- `mac/sync.py` télécharge des articles pour **ton usage personnel hors ligne** : respecte les droits des auteurs,
  ne redistribue pas le dossier généré. Les pages payantes sont ignorées.

## Développement
Les tests tournent sans KOReader, avec des faux modules : `lua tests/harness.lua shelfui.koplugin 600 800`
(variable `SHELFUI_DIR` = dossier de travail), `tests/sync_test.lua` pour la synchro embarquée.

## English
atreader (the "Étagère" plugin) is a KOReader plugin that replaces the file browser with a four-tab home screen (Home, Articles, Activity,
Library) fed by atproto: your BookHive library, your follows' activity, RSS subscriptions and standard.site documents.
Install `shelfui.koplugin/` into `koreader/plugins/`, run `python3 mac/sync.py your-handle` and copy `mac/out/` to
`koreader/shelfui/`. Read-only on your account; credentials typed on the device are stored in plain text in KOReader's settings.

## Licence
AGPL-3.0, comme KOReader (voir `LICENSE`).
