<div align="center">

<img src="images/icon.png" width="128" alt="">

# Photo Sort

**Vous avez 14 photos du même coucher de soleil. Une seule suffit.**

[Read in English](README.md)

</div>

Photo Sort est une petite app Mac pour ranger sa photothèque Apple Photos, une photo à la fois.
À gauche on jette, à droite on garde, en bas on allège. Voilà, c'est tout.

![L'accueil](images/home.png)

## Ce qu'elle fait

- **Trier vite.** Avec les flèches, en glissant la photo ou à deux doigts sur le trackpad. Un regret ? Flèche haut.
- **Proposer quoi jeter.** Doublons, photos presque identiques, floues, vieilles captures d'écran. Avec le temps, elle
  apprend aussi ce que *vous* jetez d'habitude.
- **Libérer de la place sans supprimer.** Alléger les grosses vidéos, figer des Live Photos, ne garder qu'un fichier d'un RAW + JPEG.
- **Commencer où l'on veut.** Tout, une année, un album, les vidéos les plus lourdes, ou les photos prises ce jour-là il y a des années.

![Le tri](images/sort.png)

## Et mes photos, elles risquent quoi ?

L'app fait tout pour les protéger :

- Rien ne change dans Photos sans votre accord, et macOS demande aussi.
- Les photos supprimées restent 30 jours dans « Supprimés récemment ».
- Avant de supprimer un doublon, elle vérifie que l'exemplaire gardé est toujours là.
- Un fichier compressé est comparé à l'original avant de le remplacer. Si quelque chose se perdait en silence, elle refuse.
- Tout se passe sur votre Mac. Pas de compte, pas de serveur, pas de suivi.

Cela reste un projet personnel : faites une sauvegarde avant un grand ménage.

## L'essayer

Il faut macOS 14 ou plus récent et les outils en ligne de commande d'Apple (`xcode-select --install`, version récente). Pas besoin de Xcode.

```bash
git clone https://github.com/leoLebuhotel/photosort.git
cd photosort
./construire.sh --rapide
```

Juste pour voir ? Ceci ouvre l'app avec des photos inventées, sans toucher à votre photothèque :

```bash
open -n "build/Photo Sort/Photo Sort.app" --args --demo
```

Convaincu ? `./construire.sh --installer` compile, lance les tests et copie l'app dans Applications.
Après chaque recompilation, macOS peut redemander l'accès aux photos : l'app n'est pas signée avec un compte développeur Apple.

## Les touches

| Touche | |
|---|---|
| ← | Supprimer |
| → | Garder |
| ↓ | Compresser |
| ↑ ou ⌘Z | Annuler |
| Espace | Zoomer, ou lire une vidéo |
| F · A · C · I | Favori · Album · Comparer · Infos |
| Échap | Retour à l'accueil |

## Sous le capot

SwiftUI, PhotoKit, Vision d'Apple pour les suggestions, et SQLite pour vos choix. L'app parle français et anglais, le code parle français.

`./tests/lancer.sh` vérifie les règles qui protègent les photos, uniquement sur des images inventées.
