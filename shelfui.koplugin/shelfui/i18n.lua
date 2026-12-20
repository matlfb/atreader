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
    ["En cours"] = "Reading", ["Tout voir ›"] = "See all ›", ["Chez tes abonnés"] = "From people you follow",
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
    ["Un appui long sur l'heure ferme l'étagère."] = "Long-press the clock to close the shelf.",
    ["Étagère (prototype)"] = "Shelf (prototype)",
    -- fiche livre
    ["Retour"] = "Back", ["Article déjà lu : supprimé de la liseuse"] = "Already read: removed from the device", ["✓ Lu"] = "✓ Read", ["Article indisponible hors ligne"] = "Article not available offline", ["KOReader ne sait pas lire ce format"] = "KOReader cannot read this format", ["Couverture en veille"] = "Cover when asleep", ["Changer le mot de passe"] = "Change password",
    ["Lecteur BookHive connecté"] = "BookHive reader connected", ["Lire"] = "Read now", ["Fichier du livre introuvable sur la liseuse"] = "Book file not found on the device", ["Description"] = "Description", ["Avis"] = "Reviews",
    ["Pas dans ta librairie"] = "Not in your library", ["Lu"] = "Read", ["✓ Lu · "] = "✓ Read · ",
    ["Chargement…"] = "Loading…",
    ["Détails indisponibles : touche ici pour les charger (Wi-Fi requis)."] =
        "Details unavailable: tap here to load them (Wi-Fi required).",
    ["Aucun avis pour l'instant."] = "No reviews yet.",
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
