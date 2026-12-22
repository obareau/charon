# Architecture

Sept modules, une règle : **le noyau ignore tout de l'interface**. `sysex.py`,
`midi.py`, `fm.py` et `audio.py` n'importent jamais Qt — c'est ce qui permet aux tests de tourner
sans écran, donc sur les trois systèmes en intégration continue.

```
charon/
  sysex.py     ← format : découper, valider, composer.  Aucune dépendance.
  midi.py      ← sortie réelle : lister les ports, envoyer.  rtmidi seul.
  fm.py        ← voix DX7 → échantillons.  numpy seul.
  audio.py     ← mélange et sortie son de la préécoute.  sounddevice.
  preview.py   ← clavier et panneau de préécoute.  Qt.
  workshop.py  ← onglet « Atelier de banks ».  Qt.
  app.py       ← fenêtre, onglets, port partagé, journal.  Qt.
```

Le sens des flèches ne s'inverse jamais : `app.py` connaît `sysex.py`, l'inverse
n'arrive pas.

---

## `sysex.py` — le format

Sans état, sans effet de bord, testable en isolation.

| Fonction | Rôle |
|---|---|
| `split_messages(blob)` | isole chaque `F0…F7` d'un fichier, ignore le rembourrage |
| `Message` | un message et ce qu'on en déduit : taille, format, canal, somme |
| `expected_checksum` / `stored_checksum` | comparer l'attendu et l'écrit |
| `set_channel(msg, 1-16)` | réécrit le canal sans toucher aux données |
| `voices(bulk)` | les 32 voix compressées d'une bank |
| `voice_name(packed)` | le nom, nettoyé des caractères non imprimables |
| `build_bank(voix, canal)` | assemble et recalcule la somme |

Détail du format : [`format-sysex.md`](format-sysex.md).

---

## `midi.py` — la sortie réelle

`python-rtmidi` couvre ALSA/JACK, CoreMIDI et WinMM derrière une seule
interface. Deux points de conception :

**Les ports sont relus à chaque appel.** Un port apparaît ou disparaît au
branchement ; une liste mise en cache ferait viser un index périmé, donc
envoyer un dump vers le mauvais appareil.

**L'absence de couche MIDI n'est pas une panne.** Sur un Linux sans séquenceur
ALSA, `rtmidi.MidiOut()` lève. `output_ports()` rend alors une liste vide :
pour l'appelant, « pas de système MIDI » et « aucun appareil branché » sont la
même situation — rien où envoyer. C'est `send()` qui explique la cause, au
moment où quelqu'un tente vraiment quelque chose.

⚠️ **Un message n'est jamais découpé.** Le délai réglable sépare deux messages,
jamais les morceaux d'un seul : un SysEx tronqué en vol n'est pas un SysEx,
c'est du bruit que l'appareil rejette. 4104 octets prennent déjà ~1,3 s à
31250 bauds.

---

## `fm.py` et `audio.py` — la préécoute

**Lecture à sens unique.** `decode_packed` (128 o) et `decode_single` (163 o)
donnent la même `Voice`, qui ne sert qu'au rendu. Il n'existe pas de chemin
retour vers des octets : l'envoi ne peut donc pas en être affecté.

**Rendu d'un bloc, pas en temps réel.** `render()` calcule la note entière en
quelques dizaines de millisecondes au plus, et le résultat est gardé en cache.
Tout est vectorisé, sauf la boucle de réaction, où chaque échantillon dépend des
deux précédents.

**Niveau fixe, sans normalisation** : une voix faible s'entend faible. Seuls les
mélanges qui satureraient sont rabattus.

**Le flux se ferme après 10 s de silence**, et la liste des sorties est relue à
la réouverture : PortAudio la fige à son démarrage, et un casque branché
entre-temps resterait muet.

---

## `app.py`, `workshop.py` et `preview.py` — l'interface

Un port MIDI et un journal **partagés** en haut et en bas, deux onglets entre
les deux. L'atelier ne connaît pas le port : il émet `send_requested(bytes)`,
la fenêtre s'occupe du reste. De même pour le son : il émet
`voice_touched(bytes)`, et le panneau de préécoute joue.

**L'envoi vit dans un `QThread`.** Un dump prend plus d'une seconde sur le
câble ; sans fil séparé, la fenêtre se figerait pendant tout l'envoi et
paraîtrait plantée.

---

## `macos/` — la version native

```
macos/Sources/
  CharonCore/   ← SysEx, Voice, Tables, Layout, Note, Synth.  Ni interface, ni CoreMIDI.
  CharonIO/     ← AudioOutput (AVAudioEngine), MIDIOutput et MIDIInput (CoreMIDI).
  Charon/       ← l'app : Model (état), Views (SwiftUI), Table (AppKit), et les
                   objets dessinés : Machine, Gauges, Crossing, Motif.
  CharonCheck/  ← outil de vérification appelé par les tests.  Non livré.
```

Le moteur Swift fait le même calcul que `fm.py`, mais **par blocs de 64
échantillons**, sans allocation ni verrou : il peut tourner sur le fil audio, et
une note dure tant que la touche est tenue. Seize notes prennent 2,4 % d'un cœur
sur un Mac M4.

**Le fil audio n'attend jamais.** `Synth` reçoit des ordres de l'interface et
*tente* seulement le verrou : s'il est pris, l'ordre attend le bloc suivant. Il ne
libère pas de mémoire non plus, les notes finies partent dans une corbeille que
l'interface vide. Un essai compte les allocations et exige zéro.

**Le point d'entrée est en AppKit**, pas une `App` SwiftUI : avec `WindowGroup`,
chaque `.syx` ouvert depuis le Finder faisait apparaître une fenêtre de plus.

**Deux moteurs, et le chaos.** Comparés sur 40 banks réelles (1268 voix audibles),
Python et Swift donnent les mêmes échantillons, sauf 34 voix à fort feedback
(4 à 7). Ce n'est pas un défaut : la boucle y est chaotique, et le Python diverge
autant de lui-même si on décale une phase de 10⁻¹³. Le volume, lui, reste le même.

**Un SysEx part entier**, par `MIDISendSysex`, vers un port retrouvé par son
identifiant CoreMIDI au moment de l'envoi. `Job.fraction` lit `bytesToSend`, que
CoreMIDI fait descendre pendant l'envoi : la barque montre les octets partis, pas
une durée estimée.

**Les cadrans ne touchent pas au son.** Le fil audio note la crête du bloc et les
niveaux des six opérateurs, et les publie quand il tient déjà le verrou.
`Gauges` les relit trente fois par seconde, seulement tant qu'il y a du son, et
redessine deux vues AppKit sans réveiller SwiftUI.

`CharonCheck audio <bank.syx>` essaie la vraie sortie son, presque muette ; les
tests automatiques ne le lancent pas, une machine d'intégration n'en a pas.

`Tables.swift` a été engendré depuis `fm.py`, pas recopié à la main.

---

## Tests

```bash
uv run --with pytest pytest tests/ -v
```

| Fichier | Ce qu'il couvre |
|---|---|
| `test_sysex.py` | formats, sommes, découpage, canal |
| `test_banks.py` | découper deux banks, en composer une troisième |
| `test_fm.py` | décodage, algorithmes (table de Dexed), raies (Bessel), enveloppes, mélangeur |
| `test_swift.py` | le noyau Swift contre le Python : sons, lecture, assemblage ; polyphonie et envoi CoreMIDI (macOS seul) |
| `test_midi_loopback.py` | **envoi réel** par le port de bouclage, et absence d'ALSA |

Le test de bouclage envoie un vrai dump de 4104 octets sur « Midi Through » et
vérifie qu'il **revient identique**, canal forcé compris. Il s'ignore
proprement là où ce port n'existe pas (macOS, Windows).

⚠️ **`rtmidi` ignore le SysEx en entrée par défaut.** Sans
`ignore_types(sysex=False)`, on ne reçoit jamais rien et on croit que l'envoi a
échoué. C'est le piège le plus coûteux de ce projet.

---

## Intégration continue

`.github/workflows/tests.yml` — Linux, macOS et Windows, en 3.11 et 3.13.

Elle a immédiatement gagné son coût : elle a trouvé le plantage sans ALSA
décrit plus haut, sur la plateforme même où le projet a été écrit. Trois
systèmes au vert et Linux seul en échec, parce que macOS et Windows n'ont pas
ce comportement.

---

## L'apparence

La palette reprend celle du DX7 de 1983, parce qu'un outil qui parle à cette
machine gagne à lui ressembler — et parce que quatre matières suffisent à s'en
souvenir :

| Élément | Couleur | Ce que ça imite |
|---|---|---|
| Châssis | `#2B2724` | le brun sombre du boîtier, plus chaud qu'un noir |
| Touches | `#C6BCA8` | les touches à membrane beige, avec un liseré bas qui les bombe |
| Accent | `#C2551F` | l'orange Yamaha, réservé à l'action principale |
| Journal | `#A9BE55` sur `#23300F` | l'écran LCD vert-jaune à caractères sombres |
| Police de l'écran | DotGothic16 | une **matrice de points**, embarquée sous OFL |

⚠️ **La sélection n'utilise pas l'orange plein.** Essayé, puis abandonné : elle
recouvrait la colonne État et rendait illisibles les couleurs de somme de
contrôle, qui sont l'information la plus utile de la table. C'est un ambre
brûlé avec un liseré orange à gauche — présent sans écraser.
