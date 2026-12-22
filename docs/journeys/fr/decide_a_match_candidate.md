---
title: "Statuer sur un candidat"
description: "Chaque candidat de la file du gardien reçoit le verdict d'une personne."
journey: "decide_a_match_candidate"
kind: "how-to"
locale: "fr"
version: 1
declaration: "017e60b293807e1282487a9c656d963136fdb319dda70bd6a637b541d838911f"
commit: "9ad198f5de4dd413fa3a11d59f6355a4be17d3a8"
---

# Statuer sur un candidat

Chaque candidat de la file du gardien reçoit le verdict d'une personne.

1. Ouvrez **File du gardien**. La file liste chaque candidat en attente d'un verdict ; choisissez-en un pour lire la paire à côté.

   ![Ouvrez File du gardien. La file liste chaque candidat en attente d'un verdict ; choisissez-en un pour lire la paire à côté.](../../../site/src/assets/journeys/46fee8c865e529012defd0d038de56be1bf9d23262addcde4b5e5110d32ad6ef.png)

2. L'enregistrement en transit et le doublon possible sont côte à côte, avec la raison de la correspondance à droite.

   ![L'enregistrement en transit et le doublon possible sont côte à côte, avec la raison de la correspondance à droite.](../../../site/src/assets/journeys/99e4ecf9b0adcad4f618da953663319ef7431bd2a890e7bf49ac6fcc7f84936d.png)

3. Quand ce sont deux personnes distinctes, **Rejeter la correspondance** garde l'enregistrement en transit comme enregistrement à part entière.

   ![Quand ce sont deux personnes distinctes, Rejeter la correspondance garde l'enregistrement en transit comme enregistrement à part entière.](../../../site/src/assets/journeys/a5deaf87e3401bba70411bace1700094bc35d845458618b95c7c4d264e3a208d.png)

4. Quand c'est la même personne, **Confirmer la correspondance** fusionne l'enregistrement en transit dans le golden.

5. Incertain ? **Marquer comme incertain** enregistre votre verdict et laisse le candidat ouvert pour un gardien senior.

Chaque candidat reçoit un verdict : rejeté, confirmé ou marqué incertain.
