# DevPulse

DevPulse surveille tes sites web et tes API depuis ton ordinateur Linux. Il te prévient quand l'un d'eux tombe en panne et affiche leur état dans un tableau de bord local.

## Installation

### Prérequis

- Linux, en x64, arm64, ppc64le ou s390x
- Node.js 22.13 ou plus. S'il manque, l'installateur télécharge Node.js 24, réservé à DevPulse (il faut alors `curl` ou `wget`).
- Sur Alpine, installe d'abord Node.js : `apk add nodejs`
- Facultatif : `notify-send`, pour recevoir les notifications sur le bureau

### Installer

Télécharge `devpulse-install.sh` depuis ce dépôt, puis lance-le dans son dossier, **sans `sudo`** :

```sh
sh devpulse-install.sh
```

Pour installer sans répondre aux questions :

```sh
sh devpulse-install.sh --yes
```

Tout est installé dans ton dossier personnel :

| Emplacement | Contenu |
| --- | --- |
| `~/.local/share/devpulse` | L'application et tes données |
| `~/.local/bin/devpulse` | La commande `devpulse` |
| `~/.local/share/applications/devpulse.desktop` | L'icône du menu d'applications |

Si `~/.local/bin` n'est pas dans ton `PATH`, l'installateur l'ajoute à la configuration de ton shell. Ouvre alors un nouveau terminal avant de continuer.

### Mettre à jour

Lance la nouvelle version de `devpulse-install.sh`. Tes sites et leur historique sont conservés. DevPulse est arrêté pendant la mise à jour : relance-le ensuite avec `devpulse`.

## Utilisation

### Lancer DevPulse

```sh
devpulse
```

Le tableau de bord s'ouvre dans ton navigateur, par défaut sur `http://127.0.0.1:4321`. Si ce port est occupé, DevPulse prend le suivant.

La surveillance continue quand tu fermes le terminal ou le navigateur. Elle s'arrête quand tu éteins l'ordinateur : relance `devpulse` après un redémarrage.

### Commandes

| Commande | Effet |
| --- | --- |
| `devpulse` | Lance DevPulse et ouvre le tableau de bord |
| `devpulse status` | Dit si DevPulse tourne et quels sites sont en panne |
| `devpulse stop` | Arrête la surveillance |
| `devpulse uninstall` | Désinstalle DevPulse |
| `devpulse help` | Affiche l'aide |

Pour choisir un autre port de départ :

```sh
devpulse stop
DEVPULSE_PORT=5000 devpulse
```

### Ajouter un site

Dans **Mes sites**, colle une adresse comme `monsite.fr` ou `localhost:3000`, puis clique sur **Ajouter**. Tu peux surveiller jusqu'à 200 sites.

Chaque site est vérifié toutes les minutes. Il est déclaré en panne après 3 essais ratés de suite, espacés de 5 secondes. L'historique est gardé 90 jours.

### Régler un site

Clique sur **Options** à côté du site :

| Réglage | Valeurs possibles |
| --- | --- |
| Clé API | Jeton Bearer, en-tête personnalisé ou paramètre dans l'adresse |
| Fréquence | 30 secondes, 1, 5 ou 15 minutes, 1 heure |
| Attente maximum | De 1 à 30 secondes (10 par défaut) |
| Code HTTP attendu | De 200 à 599, automatique si vide |
| Texte attendu | Un texte qui doit apparaître dans la réponse |

**Tester** essaie les réglages sans les garder. Clique sur **Enregistrer** pour les appliquer. Tu peux aussi y mettre le site en pause ou le supprimer.

Les clés API sont enregistrées sur ton ordinateur, sans chiffrement, dans un fichier que seul ton compte peut lire. Elles ne sont envoyées qu'au site concerné, et seulement en HTTPS (sauf pour une adresse locale).

### Compter les requêtes reçues (facultatif)

DevPulse peut afficher le nombre de requêtes reçues par ton propre serveur Node.js ou Bun. Cela ne marche pas sur un hébergement sans serveur permanent, comme Vercel ou Netlify.

1. Dans **Requêtes reçues**, clique sur **Activer** à côté du site, puis sur **Créer le compteur**.
2. Télécharge `devpulse-compteur.mjs` et place-le dans le dossier de ton serveur.
3. Copie la ligne `DEVPULSE_KEY=…` dans le fichier `.env` de ton serveur. Elle n'est affichée qu'une fois.
4. Relance ton serveur avec le compteur, en adaptant le nom du fichier à ton projet :

   ```sh
   # Next.js
   NODE_OPTIONS="--import ./devpulse-compteur.mjs" npx next start

   # Bun ou Elysia
   bun --preload ./devpulse-compteur.mjs src/index.ts

   # Node.js (Express, NestJS…)
   node --env-file=.env --import ./devpulse-compteur.mjs serveur.js
   ```

5. Clique sur **Tester** dans DevPulse.

Le compteur garde seulement un nombre de requêtes par heure : ni adresse IP, ni contenu, ni page visitée.

Pour ne compter que certains chemins, ajoute par exemple `DEVPULSE_PATHS=/api,/v1` au `.env` de ton serveur.

## En cas de problème

| Problème | Solution |
| --- | --- |
| `devpulse` : commande introuvable | Ouvre un nouveau terminal |
| La page affiche « Ouvre ta session » | Lance `devpulse` dans ton terminal |
| Le navigateur ne s'ouvre pas | Ouvre le lien affiché dans le terminal (valable 10 minutes, une seule fois) |
| DevPulse ne démarre pas | Consulte `~/.local/share/devpulse/data/devpulse.log` |
| Aucune notification | Vérifie que `notify-send` est installé |

## Désinstallation

```sh
devpulse uninstall
```

DevPulse demande une confirmation, puis si tu veux aussi effacer tes sites et leur historique. Si tu refuses, tes données restent dans `~/.local/share/devpulse/data`.
