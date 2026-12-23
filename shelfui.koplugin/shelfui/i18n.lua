-- Traductions de l'interface. Le français est la langue de base : tr("texte français")
-- renvoie le texte tel quel en français, et sa traduction en anglais si la langue est "en".
-- Les chaînes inconnues restent inchangées (titres de livres, pseudos, etc.).

local I18N = { lang = "fr" }

local EN = {
    ["Surlignages sur atproto"] = "Highlights on atproto", ["Désactivé"] = "Off",
    ["Facultatif, désactivé par défaut. Publie chaque surlignage en public sur ton compte (Wi-Fi requis)."] = "Optional, off by default. Publishes each highlight publicly on your account (Wi-Fi required).",
    ["Connecte d'abord ton compte atproto (Connexion)."] = "Connect your atproto account first (Connection).",
    ["Enregistrer tes surlignages sur atproto (cartes Semble) ? Ceux faits à partir de maintenant seront publiés en PUBLIC sur ton compte, avec la citation du livre."] = "Save your highlights on atproto (Semble cards)? Those made from now on will be published PUBLICLY on your account, with the quote from the book.",
    ["Activer"] = "Enable", ["Note ajoutée sur Semble"] = "Note added on Semble", ["Surlignage publié sur Semble"] = "Highlight published on Semble",
    -- onglets et titres
    ["Accueil"] = "Home", ["Articles"] = "Articles", ["Activité"] = "Activity", ["Librairie"] = "Library",
    ["Réglages"] = "Settings",
    ["En cours"] = "Reading", ["Tout voir ›"] = "See all ›", ["Recommandé pour toi"] = "Recommended for you",
    ["sans fichier"] = "no file", ["Recommandations"] = "Recommendations", ["Recherche de recommandations…"] = "Finding recommendations…", ["Touche ici pour actualiser."] = "Tap here to refresh.",
    -- filtres
    ["Tous"] = "All", ["À lire"] = "To read", ["Lus"] = "Read", ["Tout"] = "All",
    ["Abonnés"] = "Following", ["Everyone"] = "Everyone",
    ["Aucun livre ici."] = "No books here.",
    -- verbes d'activité
    ["a terminé"] = "finished", ["a commencé"] = "started", ["a ajouté à lire"] = "wants to read",
    ["a abandonné"] = "abandoned", ["a ajouté"] = "added", ["a noté"] = "rated",
    ["en est à 40 %"] = "is at 40 %",
    -- dates relatives
    ["hier"] = "yesterday", ["il y a %d min"] = "%d min ago", ["il y a %d h"] = "%d h ago",
    ["il y a %d jours"] = "%d days ago", ["il y a 1 mois"] = "1 month ago", ["il y a %d mois"] = "%d months ago",
    ["il y a 2 h"] = "2 h ago", ["il y a 2 jours"] = "2 days ago", ["il y a 3 jours"] = "3 days ago",
    ["il y a 4 jours"] = "4 days ago",
    -- réglages
    ["Compte atproto"] = "atproto account", ["Identifiant (handle)"] = "Handle",
    ["Non défini"] = "Not set", ["Connexion"] = "Sign in", ["Connecté"] = "Signed in",
    ["Non connecté"] = "Not signed in", ["Se déconnecter"] = "Sign out",
    ["Mot de passe d'application"] = "App password",
    ["Crée un mot de passe d'application dans les réglages de ton compte, pas ton vrai mot de passe."] =
        "Create an app password in your account settings, not your real password.",
    ["Synchronisation"] = "Sync", ["Actualiser maintenant"] = "Refresh now",
    ["Jamais"] = "Never", ["Dernière synchro : %s"] = "Last sync: %s",
    ["Synchronisation en cours…"] = "Syncing…", ["Synchronisation terminée"] = "Sync finished",
    ["Articles à jour"] = "Articles are up to date", ["Certains sites n'ont pas répondu"] = "Some sites didn't answer",
    ["Synchronisation impossible"] = "Sync failed", ["Indique d'abord ton identifiant"] = "Enter your handle first",
    ["Lecteur BookHive (KOSync + OPDS)"] = "BookHive reader (KOSync + OPDS)",
    ["Configuré"] = "Configured", ["Non configuré"] = "Not configured",
    ["Mot de passe de synchro BookHive"] = "BookHive sync password",
    ["Tu le trouves sur bookhive.buzz, dans les réglages de synchro."] =
        "You can find it on bookhive.buzz, in the sync settings.",
    ["BookHive est configuré. Redémarre KOReader si la synchro de progression ne démarre pas."] =
        "BookHive is configured. Restart KOReader if progress sync does not start.",
    ["Application"] = "App", ["Langue"] = "Language", ["Français"] = "Français", ["English"] = "English",
    ["Ouvrir au démarrage"] = "Open at startup", ["Oui"] = "Yes", ["Non"] = "No",
    ["Format de l'heure"] = "Clock format", ["24 heures"] = "24-hour", ["12 heures"] = "12-hour",
    ["Annuler"] = "Cancel", ["OK"] = "OK",
    ["Connexion réussie"] = "Signed in", ["Connexion refusée"] = "Sign-in refused",
    ["Un appui long sur l'heure ferme atreader."] = "Long-press the clock to close atreader.",
    -- fiche livre
    ["Retour"] = "Back", ["Article déjà lu : supprimé de la liseuse"] = "Already read: removed from the device", ["✓ Lu"] = "✓ Read", ["Article indisponible hors ligne"] = "Article not available offline", ["KOReader ne sait pas lire ce format"] = "KOReader cannot read this format", ["Couverture en veille"] = "Cover when asleep", ["Changer le mot de passe"] = "Change password",
    ["Lecteur BookHive connecté"] = "BookHive reader connected", ["Lire"] = "Read now", ["Fichier du livre introuvable sur la liseuse"] = "Book file not found on the device", ["Description"] = "Description", ["Avis"] = "Reviews",
    ["Pas dans ta librairie"] = "Not in your library", ["Lu"] = "Read", ["✓ Lu · "] = "✓ Read · ",
    ["Chargement…"] = "Loading…",
    ["Détails indisponibles : touche ici pour les charger (Wi-Fi requis)."] =
        "Details unavailable: tap here to load them (Wi-Fi required).",
    ["Aucun avis pour l'instant."] = "No reviews yet.",
    ["Téléchargement de l'article…"] = "Downloading the article…",
    ["Impossible de télécharger cet article."] = "This article could not be downloaded.",
    ["Récupération des articles…"] = "Fetching articles…",
    ["Aucun article. Touche ici pour actualiser."] = "No articles. Tap here to refresh.",
    ["Mode sombre"] = "Dark mode", ["Clair"] = "Light", ["Sombre"] = "Dark", ["Affichage"] = "Display",
    ["✓ Enregistré sur Margin"] = "✓ Saved to Margin", ["Enregistrer sur Margin"] = "Save to Margin", ["Enregistrer"] = "Save",
    ["Visible publiquement sur ton compte."] = "Publicly visible on your account.", ["Avec un commentaire"] = "With a comment",
    ["Modifier le commentaire"] = "Edit comment", ["Ajouter un commentaire"] = "Add a comment", ["Retirer"] = "Remove",
    ["Commentaire (public)"] = "Comment (public)", ["Suppression…"] = "Removing…", ["Enregistrement…"] = "Saving…",
    ["Surlignages (%d) ›"] = "Highlights (%d) ›",
    ["Retiré de Margin."] = "Removed from Margin.", ["Enregistré sur Margin."] = "Saved to Margin.",
    ["Connecte d'abord ton compte atproto : Réglages > Comptes."] = "Connect your atproto account first: Settings > Accounts.",
    ["C'est noté. Ça partira au retour du Wi-Fi."] = "Noted. It will be sent when Wi-Fi is back.", ["À envoyer"] = "To send",
    ["Fait sans Wi-Fi. Partira tout seul au retour du réseau, avec la date d'origine."] = "Done without Wi-Fi. Sent automatically when the network is back, with the original date.",
    ["Mise en veille"] = "Sleep", ["Après %d min"] = "After %d min",
    ["Quand tu ne touches plus la liseuse."] = "When you stop touching the device.",
    ["Nettoyer l'écran"] = "Clean the screen", ["À chaque page"] = "Every page", ["Toutes les %d pages"] = "Every %d pages",
    ["Efface les traces des pages précédentes. Plus souvent : plus net, mais l'écran clignote."] = "Clears traces of previous pages. More often: sharper, but the screen flashes.",
    ["Retirer ce livre de ta liste à lire ?"] = "Remove this book from your to-read list?",
    ["Rester connecté"] = "Stay signed in", ["Jusqu'à la déconnexion"] = "Until sign-out", ["1 jour"] = "1 day", ["1 semaine"] = "1 week", ["1 mois"] = "1 month",
    ["Ton mot de passe d'application sert à te connecter, il n'est pas gardé sur la liseuse."] = "Your app password is used to sign in and is not kept on the device.",
    ["Bienvenue dans atreader"] = "Welcome to atreader", ["Quitter KOReader"] = "Exit KOReader",
    ["Tes livres BookHive, tes articles et ta liseuse au même endroit."] = "Your BookHive books, your articles and your e-reader in one place.",
    ["L'interface d'atreader change ceci dans KOReader :"] = "The atreader interface changes this in KOReader:",
    ["•  les menus pendant la lecture, remplacés par une barre simple\n•  les icônes, les marges et la ligne du bas\n•  l'écran de veille : la couverture du livre en cours"] =
        "•  the menus while reading, replaced by a simple bar\n•  icons, margins and the bottom line\n•  the sleep screen: the cover of your current book",
    ["Tu peux garder KOReader tel quel et n'utiliser que les pages d'atreader. Chaque changement se coupe séparément, et « Restaurer KOReader » remet tout comme avant : Réglages > Système."] =
        "You can keep KOReader as it is and only use the atreader pages. Each change can be turned off separately, and “Restore KOReader” puts everything back: Settings > System.",
    ["Utiliser l'interface d'atreader"] = "Use the atreader interface", ["Garder KOReader tel quel"] = "Keep KOReader as it is",
    ["Intégration à KOReader"] = "KOReader integration", ["Barre de lecture d'atreader"] = "atreader reading bar",
    ["À la place des menus de KOReader pendant la lecture."] = "Instead of KOReader's menus while reading.",
    ["Icônes"] = "Icons", ["Dans les fenêtres de KOReader aussi."] = "In KOReader's windows too.",
    ["Marges de lecture"] = "Reading margins", ["Plus larges par défaut pour les nouveaux livres."] = "Wider by default for new books.",
    ["Ligne du bas"] = "Bottom line", ["Seulement le pourcentage et l'heure."] = "Only the percentage and the time.",
    ["Touches du clavier"] = "Keyboard keys", ["La touche devient noire quand on appuie."] = "Keys turn black when pressed.",
    ["Nettoyage en mode sombre"] = "Dark mode cleaning", ["Écran nettoyé à chaque page."] = "Screen cleaned on every page.",
    ["Restaurer KOReader"] = "Restore KOReader", ["Remet les menus, icônes et réglages d'avant atreader."] = "Puts back the menus, icons and settings from before atreader.",
    ["Restaurer et relancer"] = "Restore and restart", ["Relancer maintenant"] = "Restart now", ["Plus tard"] = "Later",
    ["Relance KOReader pour appliquer les changements."] = "Restart KOReader to apply the changes.",
    ["Remettre KOReader comme avant atreader ? Tes livres et ton compte ne sont pas touchés. atreader restera dans le menu Outils de KOReader."] =
        "Put KOReader back as it was before atreader? Your books and your account are not affected. atreader will stay in KOReader's Tools menu.",
    ["Ajoute ton compte pour voir tes livres ›"] = "Add your account to see your books ›", ["Aucun livre. Touche ici pour actualiser."] = "No books. Tap here to refresh.",
    ["atreader a rencontré une erreur et s'est fermé. Détails dans crash.log."] = "atreader hit an error and closed. Details in crash.log.",
    ["Derniers ajouts"] = "Recently added", ["Rien de nouveau à lire."] = "Nothing new to read.", ["Aucun livre commencé."] = "No book started yet.",
    ["Copie des livres sur la liseuse, ils apparaîtront ici."] = "Copy books to the device, they will show up here.",
    ["Catalogues de livres"] = "Book catalogs", ["Livres libres de droits et catalogues OPDS de KOReader (Wi-Fi requis)."] = "Public domain books and KOReader's OPDS catalogs (Wi-Fi required).",
    ["Avec un compte atproto : BookHive, articles et recommandations."] = "With an atproto account: BookHive, articles and recommendations.",
    ["Facultatif"] = "Optional", ["Continuer sans compte"] = "Continue without an account", ["Ajouter mon compte"] = "Add my account",
    ["Ajouter ton compte atproto ? C'est facultatif : il sert à BookHive, aux articles et aux recommandations."] = "Add your atproto account? It is optional: it is used for BookHive, articles and recommendations.",
    ["Synchroniser la progression"] = "Sync reading progress",
    ["Ton avancement est envoyé sur ton compte quand tu fermes un livre de ta bibliothèque BookHive. Il est public."] = "Your progress is sent to your account when you close a book from your BookHive library. It is public.",
    ["Synchroniser ta progression de lecture avec BookHive ? Elle est envoyée quand tu fermes un livre, et visible publiquement sur ton compte."] = "Sync your reading progress with BookHive? It is sent when you close a book, and publicly visible on your account.",
    ["Synchroniser"] = "Sync", ["Non merci"] = "No thanks",
    -- barre de lecture
    ["Livres"] = "Books", ["Texte"] = "Text", ["Sommaire"] = "Contents", ["Notes"] = "Notes", ["Chercher"] = "Search",
    ["Lumière"] = "Light", ["Taille"] = "Size", ["Police"] = "Font", ["Interligne"] = "Line spacing", ["Marges"] = "Margins", ["Revenir"] = "Go back",
    ["Ce livre n'a pas de sommaire."] = "This book has no table of contents.",
    -- pages de réglages
    ["Réseau"] = "Network", ["Lecture"] = "Reading", ["Langue et heure"] = "Language and time", ["Wi-Fi activé"] = "Wi-Fi on",
    ["Wi-Fi coupé"] = "Wi-Fi off", ["Mode clair"] = "Light mode", ["Redémarrer, infos"] = "Restart, info", ["Adresse IP"] = "IP address",
    ["Choisir ›"] = "Choose ›", ["Non connecté ›"] = "Not connected ›", ["Tester la connexion"] = "Test the connection",
    ["Test de la connexion…"] = "Testing the connection…", ["Internet fonctionne."] = "Internet is working.",
    ["Internet fonctionne, mais la connexion est lente."] = "Internet is working, but the connection is slow.",
    ["Wi-Fi actif, mais pas d'accès à Internet."] = "Wi-Fi is on, but there is no Internet access.", ["Le Wi-Fi est coupé."] = "Wi-Fi is off.",
    ["Reconnecter au réveil"] = "Reconnect on wake", ["Réactive le Wi-Fi à la sortie de veille s'il était actif."] = "Turns Wi-Fi back on after sleep if it was on.",
    ["Affiche la couverture du livre en cours quand la liseuse est en veille."] = "Shows the cover of your current book while the device sleeps.",
    ["Livres, progression, activité et liste des articles."] = "Books, progress, activity and article list.",
    ["Synchronise ta progression et donne accès à tes livres. KOReader garde ce mot de passe en clair."] = "Syncs your progress and gives access to your books. KOReader stores this password in clear text.",
    ["Actualisé %s"] = "Refreshed %s", ["Jamais actualisé"] = "Never refreshed",
    ["Batterie"] = "Battery", ["en charge"] = "charging",
    ["Espace libre"] = "Free space", ["Version de KOReader"] = "KOReader version",
    -- réglages de la liseuse
    ["Liseuse"] = "Device", ["Activé"] = "On", ["Télécharger un livre"] = "Download a book", ["Comptes"] = "Accounts",
    ["Système"] = "System", ["Redémarrer ou éteindre"] = "Restart or power off", ["Redémarrer la liseuse"] = "Restart the device",
    ["Éteindre"] = "Power off", ["Relancer KOReader (rapide)"] = "Restart KOReader (quick)", ["Retourner à la Kindle"] = "Back to the Kindle", ["Mode avancé"] = "Advanced mode",
    ["Affiche les menus d'origine de KOReader et quelques réglages techniques."] = "Shows KOReader's own menus and a few technical settings.",
    ["Menu de KOReader"] = "KOReader menu", ["Accès à distance (SSH)"] = "Remote access (SSH)",
    ["Changer de réseau"] = "Change network", ["Couper le Wi-Fi"] = "Turn Wi-Fi off",
    ["Prototype : ouvrir"] = "Prototype: open",
}

function I18N.set(lang)
    I18N.lang = (lang == "en") and "en" or "fr"
end

function I18N.tr(s)
    if I18N.lang == "en" and type(s) == "string" then
        return EN[s] or s
    end
    return s
end

return I18N
