<img src="images/icon.png" width="96" alt="">

# Photo Sort

Une app Mac pour faire le ménage dans sa photothèque Apple Photos. Les photos défilent une par une et on trie avec les flèches : gauche pour supprimer, droite pour garder, bas pour compresser.

[English version](README.md)

![Le tri](images/sort.jpg)

Elle peut aussi :

- trouver les doublons, les photos semblables, les floues, les vieilles captures d'écran, les notes manuscrites et les photos de diapos
- passer les photos semblables une par une ou en grille, et choisir lesquelles garder, supprimer ou compresser
- compresser les grosses vidéos, retirer l'animation des Live Photos, ou ne garder que le RAW ou le JPEG quand il y a les deux
- couper les vidéos : seule la partie choisie est écrite dans le nouveau fichier, rien n'y reste caché
- choisir une autre photo principale pour une Live Photo, puis garder l'animation ou seulement l'image (la nouvelle image est plus petite, environ 3 mégapixels au lieu de 12 : l'app le dit avant de confirmer)
- retirer l'animation de nombreuses Live Photos à la fois : la grille se filtre par année, sans visage ou par personne
- trier par personne, ou par plusieurs personnes ensemble, avec des visages reconnus sur le Mac
- trier par lieu, sur une carte où les photos sont groupées, ou dans une liste de villes et de pays
- afficher au-dessus de chaque photo les mégapixels, l'appareil, l'objectif et le lieu, pour savoir ce qu'on supprime
- revoir en grille tout ce qu'on a gardé, et changer les favoris, les albums ou les choix
- trier seulement une année, un album ou un type de photo, ou commencer par les fichiers les plus lourds

![Choisir entre des photos semblables](images/similar.jpg)

Rien n'est supprimé pendant le tri. On revoit ses choix à la fin, macOS demande confirmation, et les photos supprimées restent 30 jours dans « Supprimés récemment ». Tout se passe sur le Mac. Seules les cartes viennent d'Internet : Apple Plans voit la zone affichée, pas les photos. Je ferais quand même une sauvegarde avant.

## Installation

[Télécharger Photo Sort](https://github.com/leoLebuhotel/photosort/releases/latest), ouvrir le zip et glisser l'app dans le dossier Applications. Il faut macOS 14 ou plus récent.

La première fois, macOS refuse de l'ouvrir, parce que l'app n'est pas signée avec un compte développeur Apple. Cliquer sur OK, aller dans Réglages Système > Confidentialité et sécurité, descendre et cliquer sur « Ouvrir quand même ». Ensuite, lui donner l'accès complet aux photos.

Pour essayer d'abord avec de fausses photos :

```bash
open -n "/Applications/Photo Sort.app" --args --demo
```

### La compiler soi-même

Il faut une version récente des outils en ligne de commande d'Apple (`xcode-select --install`).

```bash
git clone https://github.com/leoLebuhotel/photosort.git
cd photosort
./build.sh --install
```

Ça lance les tests et met l'app dans le dossier Applications. macOS peut redemander l'accès aux photos après chaque compilation.

## Touches

| Touche | Action |
|---|---|
| ← | Supprimer |
| → | Garder |
| ↓ | Compresser |
| ↑ ou ⌘Z | Annuler |
| R / J | Photos RAW + JPEG : ne garder que le RAW, ou que le JPEG |
| Espace | Zoomer, ou lire une vidéo |
| Tirer les bouts de la bande | Couper une vidéo |
| F | Favori |
| A | Ajouter à un album |
| C | Comparer avec une photo semblable |
| S | Passer les semblables, une par une |
| G | Semblables : passer de la grille au une par une |
| L | Live Photo : retirer l'animation et voir la place gagnée, ou maintenir pour la voir avec le son |
| Maintenir le clic sur une photo | Voir la Live Photo avec le son |
| K | Live Photo : choisir une autre photo principale |
| I | Infos |
| Échap | Retour à l'accueil |

Les lettres se changent dans les réglages.

## Code

Swift et SwiftUI, sans dépendance. L'app est en français et en anglais, le code et les commentaires sont en anglais.

Photos des captures : [Matthew Wiebe](https://unsplash.com/photos/U5rMrSI7Pn4) et [Philippe Wuyts](https://unsplash.com/photos/_h7aBovKia4), Unsplash.
