# Dispo — autour de moi

Appli de proximité : on annonce qu'on est dispo (courir, se balader, café, papoter, verre, fête, danse, shopping, manger, visiter le coin, roller, muscu, dessin, musique…) et les personnes à moins de **3 km** la voient sur un radar. Elles peuvent proposer de se joindre ; si on accepte, un chat s'ouvre. Un onglet **Avis** permet de laisser un commentaire libre sur l'appli, et le bas de l'écran affiche **combien de personnes l'ont déjà utilisée**.

Langues : français, anglais, espagnol, allemand, italien (choix automatique selon le téléphone, modifiable via le bouton globe).

## Protection des utilisateurs
- **Géolocalisation seulement quand l'appli est ouverte** : le GPS s'arrête dès que l'appli passe en arrière-plan.
- **Position floutée à ~500 m sur le téléphone** avant tout envoi ; les autres ne voient qu'une distance arrondie et une direction.
- **Annonces éphémères** (30 min à 3 h), supprimées avec leurs chats 2 h après la fin.
- Comptes **anonymes** (pseudo seulement), **18 ans et plus**.
- **Signaler / bloquer** les personnes ; un avis signalé par 3 personnes est masqué automatiquement.

## Fichiers
| Fichier | Rôle |
|---|---|
| `index.html` | Toute l'appli (interface, traductions, logique) |
| `schema.sql` | Base de données Supabase |
| `manifest.json`, `sw.js` | Rendent l'appli installable sur téléphone et utilisable hors connexion |
| `icon.svg`, `icon-192.png`, `icon-512.png`, `icon-maskable-512.png` | Icônes |

## 1. Essayer (mode démo)
Ouvrez `index.html` : sans configuration, l'appli tourne avec des données fictives.

## 2. Brancher le vrai service (gratuit)
1. Créez un projet sur [supabase.com](https://supabase.com).
2. Dans les réglages d'authentification, **activez les connexions anonymes** (Anonymous sign-ins), et si possible un CAPTCHA.
3. Dans l'**éditeur SQL**, collez `schema.sql` et exécutez-le (on peut le relancer sans risque après une mise à jour).
4. Copiez l'**URL du projet** et la **clé publique (anon / publishable)** en haut du script de `index.html` :
   ```js
   const CONFIG = { SUPABASE_URL: "https://xxxx.supabase.co", SUPABASE_ANON_KEY: "eyJ...", RAYON_KM: 3 };
   ```
   Jamais la clé `service_role`.

Le compteur « personnes ayant utilisé Dispo » compte les comptes anonymes créés : en pratique, un par téléphone ou navigateur.

## 3. Mettre en ligne (GitHub Pages)
1. Créez un dépôt GitHub et déposez-y **tous les fichiers** ci-dessus.
2. **Settings → Pages → Deploy from a branch**, branche `main`, dossier `/ (root)`.
3. Le site est publié sur `https://<votre-compte>.github.io/<depot>/`.

Dès ce moment, l'appli s'**installe sur téléphone** sans passer par un store :
- Android (Chrome) : bouton « Installer l'appli » en bas de l'écran, ou menu → « Installer l'application ».
- iPhone (Safari) : Partager → « Sur l'écran d'accueil ».

## 4. Publier sur Google Play / App Store
L'appli est une PWA complète (manifeste, icônes, service worker, HTTPS) : elle peut être emballée pour les stores avec **PWABuilder** (outil gratuit de Microsoft).
1. Allez sur [pwabuilder.com](https://www.pwabuilder.com), entrez l'adresse GitHub Pages de l'appli.
2. Cliquez sur **Package for stores**, choisissez **Android** (et/ou **iOS**), puis téléchargez le paquet.
3. **Google Play** : compte développeur payant une fois (25 $). Suivez le README du paquet (signature, fichier `assetlinks.json` à mettre en ligne dans `.well-known/`). Un compte personnel récent doit d'abord faire tester l'appli par 12 personnes pendant 14 jours.
4. **App Store** : abonnement Apple Developer (99 $/an) et un Mac avec Xcode pour envoyer le paquet iOS. Apple refuse parfois les applis qui ne sont qu'un site emballé : soignez la fiche et l'expérience mobile.

À prévoir pour être accepté par les deux stores (appli avec contenu publié par les utilisateurs et localisation) :
- **Politique de confidentialité** en ligne (RGPD), **CGU**, **mentions légales** et une **adresse de contact** visible dans l'appli.
- Outils de **modération** (déjà présents : signaler, bloquer, masquage automatique) et quelqu'un pour traiter les signalements (tables `signalements` et `commentaires` dans Supabase).
- Remplir les questionnaires des stores sur l'âge (appli 18+), les données collectées et la localisation.

## 5. Notifications push
Deux notifications, activables séparément : réponse à ma proposition, nouvelle proposition à moins de 3 km (regroupées, une toutes les 30 minutes au maximum).
1. Exécutez `sql/notifications-installer.sql` dans Supabase (retour en arrière : `sql/notifications-annuler.sql`).
2. Dans Netlify, créez les variables `VAPID_PRIVATE_KEY` et `PUSH_SECRET` (cette dernière est dans le coffre Supabase, sous le nom `dispo_push_secret`).
3. La clé publique VAPID est dans `index.html` et dans `netlify/functions/notifier.mjs` : elle doit être identique aux deux endroits.

La clé privée et le secret ne doivent jamais être déposés dans ce dépôt.
