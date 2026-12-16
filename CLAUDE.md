# CLAUDE.md

Guide pour Claude Code sur ce dépôt.

## Le projet en une phrase

Application de bureau qui envoie des SysEx DX7/Volca FM par un **port MIDI
réel**, compose des banks à partir de deux sources, et fait entendre les voix
par un moteur FM intégré.

**Pourquoi elle existe** : le loader SysEx d'AZA passe par la Web MIDI API, qui
n'existe qu'en contexte sécurisé — donc en https, donc par le tunnel Cloudflare.
Dépendre d'un tunnel pour parler à une machine posée sur le bureau est absurde.

## Commandes

```bash
uv run charon                              # lancer
uv run --with pytest pytest tests/ -v      # tester
```

## Architecture

`sysex.py` (format), `midi.py` (sortie), `fm.py` (synthèse) et `audio.py` (son)
**n'importent jamais Qt**. C'est ce
qui permet aux tests de tourner sans écran, donc sur les trois systèmes en
intégration continue. Ne pas casser cette séparation.

Détail : [`docs/architecture.md`](docs/architecture.md).

### Version macOS native (`macos/`)

```bash
bash macos/build_app.sh --install      # → ~/Applications/Charon.app
```

`CharonCore` porte `sysex.py` et `fm.py` en Swift, sans interface. **Le Python
est la référence** : toucher à l'un des deux moteurs oblige à toucher à l'autre,
et `tests/test_swift.py` compare les rendus échantillon par échantillon.
Dans `Note.render` et `Synth.render`, ni allocation ni attente : c'est le fil audio.
Compilable avec les seuls Command Line Tools, donc sans XCTest ni
`@State` (utiliser `@Local`). Pas de `WindowGroup` : il ouvre une fenêtre par fichier.

## ⚠️ Pièges vérifiés — ne pas les redécouvrir

**`rtmidi` ignore le SysEx en entrée par défaut.** Sans
`ignore_types(sysex=False)`, on ne reçoit jamais rien et on conclut à tort que
l'envoi a échoué. Le piège le plus coûteux du projet.

**Sans séquenceur ALSA, `rtmidi.MidiOut()` lève** au lieu de rendre une liste
vide — sur un serveur, un conteneur, un runner. macOS et Windows n'ont pas ce
comportement, donc le bug ne se voit que sur Linux. `output_ports()` rend `[]`,
`send()` explique. Corrigé, avec deux tests qui simulent l'absence d'ALSA.

**Ne jamais découper un message SysEx.** Le délai réglable sépare deux messages,
jamais les morceaux d'un seul : un SysEx tronqué en vol est du bruit que
l'appareil rejette.

**Ne jamais réencoder une voix.** Les 128 octets sont recopiés tels quels. C'est
ce qui garantit qu'un patch déplacé d'une bank à l'autre arrive bit pour bit
identique. `fm.py` interprète les paramètres, mais **à sens unique**, pour
l'oreille : rien de ce qu'il décode ne doit revenir vers `build_bank` ou l'envoi.

**`sounddevice` s'importe au premier son, jamais en tête de module.** Sur un
Linux sans PortAudio l'import lève : Charon doit quand même s'ouvrir et envoyer.

**Reconstruire une liste ne doit rien faire entendre.** Qt déplace le curseur
tout seul (remplissage, prise de focus) et émet `currentRowChanged`. Bloquer les
signaux pendant la reconstruction.

**La somme de contrôle ne couvre que le bloc de données**, jamais l'en-tête —
c'est ce qui rend sûre la réécriture du canal. Un test le vérifie.

## Le format

Deux tailles identifient tout : **4104 o** (bulk 32 voix) et **163 o** (voix
seule). Une bank = 32 voix de 128 octets, nom aux octets 118-127 de chacune.

Référence complète : [`docs/format-sysex.md`](docs/format-sysex.md).

⚠️ Une voix dans une bank (128 o compressés) et une voix seule (155 o non
compressés) sont **deux encodages différents**. `fm.py` sait lire les deux, mais
Charon ne convertit pas de l'un vers l'autre — ne pas ajouter cette conversion sans implémenter la vraie table de
compression, et surtout sans la tester contre un fichier de référence.

## Avant de committer

1. `uv run --with pytest pytest tests/ -v` — la suite entière
2. Si le format est touché : un test qui prouve le comportement sur des octets
   réels, pas sur une simulation
3. L'intégration continue tourne sur Linux, macOS et Windows — un changement
   qui n'affecte qu'un système se voit là
