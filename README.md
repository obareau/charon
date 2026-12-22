# Charon — passeur SysEx vers Volca FM

Application de bureau qui envoie des patches **SysEx DX7 / Volca FM** vers la
machine par un port MIDI réel, qui compose des banks sur mesure, et qui **fait
entendre les voix** avant de les envoyer.

**Pourquoi elle existe :** le loader SysEx d'AZA passe par la Web MIDI API, qui
n'existe qu'en contexte sécurisé — donc en https, donc par le tunnel. En studio,
devant la machine, dépendre d'un tunnel pour parler à un appareil posé sur le
bureau est absurde. Charon ouvre directement le port MIDI du système.

![Charon — onglet d'envoi](docs/capture-envoi.png)

## Installer et lancer

Une seule dépendance à avoir soi-même : [uv](https://docs.astral.sh/uv/).
Il se charge de Python et du reste.

```bash
git clone https://github.com/obareau/charon.git
cd charon
uv run charon
```

| Système | Couche MIDI | Notes |
|---|---|---|
| **Linux** | ALSA / JACK | `libasound2-dev` requis si la roue `python-rtmidi` doit être construite ; `libportaudio2` pour la préécoute |
| **macOS** | CoreMIDI | rien à installer, le Volca apparaît dès qu'il est branché |
| **Windows** | WinMM | — |

### L'app macOS native

Même usage, sans Python ni uv, sur macOS 12.3 et plus (Apple Silicon et Intel).

Télécharge le zip de la dernière version `macos-v…` dans les
[releases](https://github.com/obareau/charon/releases), décompresse-le et glisse
`Charon.app` dans Applications. L'app n'est pas notariée par Apple : au premier
lancement, macOS la bloque. Autorise-la dans **Réglages Système → Confidentialité
et sécurité → Ouvrir quand même**.

Testé sous macOS 12.3 avec une interface MIDI CME et un Korg Volca FM (modèle 1).

Ou construis-la toi-même, avec les seuls Command Line Tools :

```bash
bash macos/build_app.sh --install      # → ~/Applications/Charon.app
```

![Charon natif — l'atelier de banks pendant un envoi](docs/capture-macos.png)

En plus de ce qui suit, une note y dure **tant que la touche est tenue**, les voix
se jouent depuis un **clavier MIDI**, et une bank passe de l'onglet d'envoi à
l'atelier d'un clic.

Depuis la 1.1.0, l'app ressemble à la machine, et ce qui est dessiné est vrai :

- chaque bank est une **cartouche** ; son étiquette tramée vient du nom du fichier,
  donc la même bank garde toujours la même
- l'**algorithme** de la voix, comme sur le capot du DX7 : chaque opérateur se
  remplit au niveau de son enveloppe. En orange ceux qu'on entend, en jaune ceux
  qui les modulent
- un **vumètre à aiguille** montre le niveau de la préécoute, avant le volume
- pendant un envoi, **Charon traverse le fleuve** : sa barque est là où en sont les
  octets réellement partis. Un envoi interrompu la laisse au milieu
- vélocité et volume sont des **faders** ; double-clic pour revenir au réglage d'origine

## Onglet « Envoyer des fichiers »

- liste les **ports MIDI réels** du système, avec suivi des branchements à chaud
- ouvre des `.syx` par le sélecteur ou par **glisser-déposer**
- **sépare les messages** quand un fichier en contient plusieurs, et ignore le
  rembourrage que certains exportateurs intercalent
- reconnaît les formats DX7 — **bulk 32 voix** (4104 o) et **voix seule** (163 o) ;
  le reste passe quand même, annoncé comme brut
- **vérifie la somme de contrôle avant d'envoyer** : un fichier abîmé se voit
  dans la table plutôt que de charger un patch corrompu dans la machine
- **force le canal MIDI** sans invalider le fichier
- temporise entre messages, réglable

## Onglet « Atelier de banks »

![Charon — atelier de banks](docs/capture-atelier.png)

Charge deux banks, pioche dedans, compose la troisième — puis enregistre-la en
`.syx` ou envoie-la directement.

⚠️ **Les voix sont recopiées telles quelles, jamais réencodées.** Une bank DX7,
ce sont 32 voix de 128 octets à la suite (le nom dans les 10 derniers octets de
chacune) ; composer revient à en choisir 32 et à recalculer la somme de
contrôle. Aucun paramètre n'est interprété, donc le patch qui arrive dans la
machine est bit pour bit celui qui est parti de la bank d'origine.

Moins de 32 voix choisies : les emplacements libres reçoivent une voix muette.
Un bulk de moins de 32 voix n'existe pas — la machine le rejetterait.

## Préécoute

Un moteur FM à six opérateurs joue la voix **sur la sortie son de l'ordinateur**,
sans machine branchée. Sous les onglets, commun aux deux :

- un clic sur une voix, ou les flèches ↑ ↓ dans une liste, la fait entendre
- le clavier de cinq octaves la joue à une autre hauteur, et retient la note
- **tenue** (brève, 1 s, 3 s) pour juger aussi bien une percussion qu'une nappe
- **volume** propre à la préécoute, retenu d'une fois sur l'autre
- décocher « jouer à la sélection » pour travailler en silence

Les 32 algorithmes, la réaction, les enveloppes, la mise à l'échelle du clavier,
la vélocité, l'enveloppe de hauteur et le LFO sont rendus.

⚠️ **C'est un aperçu, pas une émulation au bit près.** Ni le convertisseur du DX7
ni les particularités du Volca FM ne sont reproduits : la machine garde le
dernier mot. Et le moteur ne fait que **lire** — les octets envoyés ne passent
jamais par lui.

## Ce que Charon ne fait jamais

**Découper un message.** Un SysEx tronqué en vol n'est pas un SysEx, c'est du
bruit que l'appareil rejette. Le délai réglable sépare deux messages, jamais les
morceaux d'un seul : 4104 octets font déjà ~1,3 s à 31250 bauds.

## Tests

```bash
uv run --with pytest pytest tests/ -v
```

Une centaine de tests, dont un d'intégration qui envoie un vrai dump de 4104 octets par le
port de bouclage MIDI et vérifie qu'il revient identique. Il s'ignore
proprement là où ce port n'existe pas (macOS, Windows).

Le moteur FM est confronté à ce qui ne dépend pas de lui : les 32 algorithmes à
la table de Dexed, et les raies d'une modulation aux fonctions de Bessel.

ℹ️ Les tests n'importent jamais Qt : ils tournent sans écran, ce qui permet de
les passer sur les trois systèmes en intégration continue.

## Documentation

| Document | Contenu |
|---|---|
| [`docs/format-sysex.md`](docs/format-sysex.md) | Le format DX7 tel que Charon le connaît — et ce qu'il ignore délibérément |
| [`docs/architecture.md`](docs/architecture.md) | Les modules, et pourquoi le noyau ignore Qt |
| [`docs/depannage.md`](docs/depannage.md) | Symptômes réels et leurs causes |
| [`CLAUDE.md`](CLAUDE.md) | Repères pour travailler sur le code |

## Licence

MIT pour le code.

Les courbes du moteur FM (enveloppes, vélocité, LFO…) sont des mesures de vrais
DX7 reprises de
[music-synthesizer-for-android](https://github.com/google/music-synthesizer-for-android)
(Google) et [Dexed](https://github.com/asb2m10/dexed) (Pascal Gauthier), sous
**Apache 2.0** — texte dans [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt).

La police de l'écran, **[DotGothic16](https://github.com/fontworks-fonts/DotGothic16)**
de Fontworks, est embarquée sous **SIL Open Font License 1.1** — texte complet
dans [`charon/assets/fonts/OFL.txt`](charon/assets/fonts/OFL.txt).

Elle est incluse dans le dépôt plutôt que téléchargée à l'installation : le
rendu doit être le même sur les trois systèmes sans rien demander à personne.
C'est une matrice de points, pas un afficheur à segments — le DX7 a un LCD à
caractères, une police 7-segments serait un contresens.
