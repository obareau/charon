"""Moteur FM à six opérateurs — pour ÉCOUTER une voix DX7, jamais pour l'écrire.

La lecture des paramètres est à sens unique : `decode_*` fabrique un objet
`Voice` qui ne sert qu'au rendu sonore. Aucune fonction ne fait le chemin
inverse, et il n'en faut pas : ce qui part vers la machine reste la copie bit
pour bit des octets d'origine.

Le rendu se fait d'un bloc, hors temps réel : une note tenue puis relâchée,
rendue comme un tableau d'échantillons que `audio.py` n'a plus qu'à jouer.

Les courbes de la machine (enveloppes, vélocité, LFO…) sont des mesures faites
sur de vrais DX7 par les projets music-synthesizer-for-android (Google) et
Dexed (P. Gauthier), licence Apache 2.0 — voir LICENSES/Apache-2.0.txt.
"""
import math
from dataclasses import dataclass
from functools import lru_cache

import numpy as np

from .sysex import PACKED_VOICE_SIZE, VOICE_SIZE, YAMAHA, data_span, voice_name

RATE = 44100
BLOCK = 64                  # les enveloppes et le LFO avancent par blocs
BLOCKS_PER_S = RATE / BLOCK
MAX_TAIL = 4.0              # au-delà, une voix qui ne s'éteint pas est coupée
UNIT = 1 << 24              # une octave, en hauteur comme en niveau

# ── Algorithmes ──────────────────────────────────────────────────────────────
# « porteuses | modulations (source>cible) | boucle de réaction (source>cible) »
_ALGORITHMS = """
1 3         | 2>1 4>3 5>4 6>5     | 6>6
1 3         | 2>1 4>3 5>4 6>5     | 2>2
1 4         | 2>1 3>2 5>4 6>5     | 6>6
1 4         | 2>1 3>2 5>4 6>5     | 4>6
1 3 5       | 2>1 4>3 6>5         | 6>6
1 3 5       | 2>1 4>3 6>5         | 5>6
1 3         | 2>1 4>3 5>3 6>5     | 6>6
1 3         | 2>1 4>3 5>3 6>5     | 4>4
1 3         | 2>1 4>3 5>3 6>5     | 2>2
1 4         | 2>1 3>2 5>4 6>4     | 3>3
1 4         | 2>1 3>2 5>4 6>4     | 6>6
1 3         | 2>1 4>3 5>3 6>3     | 2>2
1 3         | 2>1 4>3 5>3 6>3     | 6>6
1 3         | 2>1 4>3 5>4 6>4     | 6>6
1 3         | 2>1 4>3 5>4 6>4     | 2>2
1           | 2>1 3>1 5>1 4>3 6>5 | 6>6
1           | 2>1 3>1 5>1 4>3 6>5 | 2>2
1           | 2>1 3>1 4>1 5>4 6>5 | 3>3
1 4 5       | 2>1 3>2 6>4 6>5     | 6>6
1 2 4       | 3>1 3>2 5>4 6>4     | 3>3
1 2 4 5     | 3>1 3>2 6>4 6>5     | 3>3
1 3 4 5     | 2>1 6>3 6>4 6>5     | 6>6
1 2 4 5     | 3>2 6>4 6>5         | 6>6
1 2 3 4 5   | 6>3 6>4 6>5         | 6>6
1 2 3 4 5   | 6>4 6>5             | 6>6
1 2 4       | 3>2 5>4 6>4         | 6>6
1 2 4       | 3>2 5>4 6>4         | 3>3
1 3 6       | 2>1 4>3 5>4         | 5>5
1 2 3 5     | 4>3 6>5             | 6>6
1 2 3 6     | 4>3 5>4             | 5>5
1 2 3 4 5   | 6>5                 | 6>6
1 2 3 4 5 6 |                     | 6>6
"""


@dataclass(frozen=True)
class Algorithm:
    carriers: tuple[int, ...]
    modulators: dict[int, tuple[int, ...]]      # cible → sources
    feedback: tuple[int, int]                   # (source, cible)


def _parse(line: str) -> Algorithm:
    carriers, links, loop = (part.split() for part in line.split("|"))
    mods: dict[int, tuple[int, ...]] = {}
    for link in links:
        src, dst = map(int, link.split(">"))
        mods[dst] = mods.get(dst, ()) + (src,)
    src, dst = map(int, loop[0].split(">"))
    return Algorithm(tuple(map(int, carriers)), mods, (src, dst))


ALGORITHMS = tuple(_parse(line) for line in _ALGORITHMS.strip().splitlines())

# ── Courbes mesurées sur la machine ──────────────────────────────────────────
_LOW_LEVELS = (0, 5, 9, 13, 17, 20, 23, 25, 27, 29, 31, 33, 35, 37, 39, 41, 42,
               43, 45, 46)

# Durée d'un palier d'enveloppe (niveau inchangé), en échantillons à 44,1 kHz.
_HOLD = (
    1764000, 1764000, 1411200, 1411200, 1190700, 1014300, 992250, 882000,
    705600, 705600, 584325, 507150, 502740, 441000, 418950, 352800, 308700,
    286650, 253575, 220500, 220500, 176400, 145530, 145530, 125685, 110250,
    110250, 88200, 88200, 74970, 61740, 61740, 55125, 48510, 44100, 37485,
    31311, 30870, 27562, 27562, 22050, 18522, 17640, 15435, 14112, 13230,
    11025, 9261, 9261, 7717, 6615, 6615, 5512, 5512, 4410, 3969, 3969, 3439,
    2866, 2690, 2249, 1984, 1896, 1808, 1411, 1367, 1234, 1146, 926, 837, 837,
    705, 573, 573, 529, 441, 441)

_VELOCITY = (
    0, 70, 86, 97, 106, 114, 121, 126, 132, 138, 142, 148, 152, 156, 160, 163,
    166, 170, 173, 174, 178, 181, 184, 186, 189, 190, 194, 196, 198, 200, 202,
    205, 206, 209, 211, 214, 216, 218, 220, 222, 224, 225, 227, 229, 230, 232,
    233, 235, 237, 238, 240, 241, 242, 243, 244, 246, 246, 248, 249, 250, 251,
    252, 253, 254)

_EXP_SCALE = (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 14, 16, 19, 23, 27, 33, 39, 47,
              56, 66, 80, 94, 110, 126, 142, 158, 174, 190, 206, 222, 238, 250)

_PITCH_RATE = (
    1, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13,
    13, 14, 14, 15, 16, 16, 17, 18, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28,
    30, 31, 33, 34, 36, 37, 38, 39, 41, 42, 44, 46, 47, 49, 51, 53, 54, 56, 58,
    60, 62, 64, 66, 68, 70, 72, 74, 76, 79, 82, 85, 88, 91, 94, 98, 102, 106,
    110, 115, 120, 125, 130, 135, 141, 147, 153, 159, 165, 171, 178, 185, 193,
    202, 211, 232, 243, 254, 255)

_PITCH_LEVEL = (
    -128, -116, -104, -95, -85, -76, -68, -61, -56, -52, -49, -46, -43, -41,
    -39, -37, -35, -33, -32, *range(-31, 36),
    38, 40, 43, 46, 49, 53, 58, 65, 73, 82, 92, 103, 115, 127)

_LFO_HZ = (
    0.062541, 0.125031, 0.312393, 0.437120, 0.624610, 0.750694, 0.936330,
    1.125302, 1.249609, 1.436782, 1.560915, 1.752081, 1.875117, 2.062494,
    2.247191, 2.374451, 2.560492, 2.686728, 2.873976, 2.998950, 3.188013,
    3.369840, 3.500175, 3.682224, 3.812065, 4.000800, 4.186202, 4.310716,
    4.501260, 4.623209, 4.814636, 4.930480, 5.121901, 5.315191, 5.434783,
    5.617346, 5.750431, 5.946717, 6.062811, 6.248438, 6.431695, 6.564264,
    6.749460, 6.868132, 7.052186, 7.250580, 7.375719, 7.556294, 7.687577,
    7.877738, 7.993605, 8.181967, 8.372405, 8.504848, 8.685079, 8.810573,
    8.986341, 9.122423, 9.300595, 9.500285, 9.607994, 9.798158, 9.950249,
    10.117361, 11.251125, 11.384335, 12.562814, 13.676149, 13.904338,
    15.092062, 16.366612, 16.638935, 17.869907, 19.193858, 19.425019,
    20.833333, 21.034918, 22.502250, 24.003841, 24.260068, 25.746653,
    27.173913, 27.578599, 29.052876, 30.693677, 31.191516, 32.658393,
    34.317090, 34.674064, 36.416606, 38.197097, 38.550501, 40.387722,
    40.749796, 42.625746, 44.326241, 44.883303, 46.772685, 48.590865,
    49.261084)

_PITCH_MOD_SENS = (0, 10, 20, 33, 55, 92, 153, 255)
_AMP_MOD_SENS = (0.0, 4342338 / UNIT, 7171437 / UNIT, 1.0)


# ── Lecture des paramètres ───────────────────────────────────────────────────
@dataclass(frozen=True)
class Operator:
    rates: tuple[int, ...]
    levels: tuple[int, ...]
    break_point: int
    left_depth: int
    right_depth: int
    left_curve: int
    right_curve: int
    rate_scaling: int
    amp_mod_sens: int
    velocity_sens: int
    output_level: int
    fixed: bool
    coarse: int
    fine: int
    detune: int             # 0-14, 7 = juste


@dataclass(frozen=True)
class Voice:
    name: str
    operators: tuple[Operator, ...]     # operators[0] est OP1
    pitch_rates: tuple[int, ...]
    pitch_levels: tuple[int, ...]
    algorithm: int                      # 1-32, comme sur la machine
    feedback: int
    key_sync: bool
    lfo_speed: int
    lfo_delay: int
    lfo_pitch_depth: int
    lfo_amp_depth: int
    lfo_sync: bool
    lfo_wave: int
    pitch_mod_sens: int
    transpose: int                      # 24 = aucune


def _v(b: int, top: int = 99) -> int:
    """Borne un paramètre : une bank abîmée doit sonner faux, pas planter."""
    return min(b, top)


def _voice(ops, common, flags, name) -> Voice:
    """`ops` arrive dans l'ordre du fichier, OP6 d'abord."""
    algorithm, feedback, key_sync, lfo_sync, lfo_wave, pms = flags
    return Voice(
        name=name, operators=tuple(reversed(ops)),
        pitch_rates=tuple(map(_v, common[0:4])),
        pitch_levels=tuple(map(_v, common[4:8])),
        algorithm=_v(algorithm, 31) + 1, feedback=_v(feedback, 7),
        key_sync=bool(key_sync),
        lfo_speed=_v(common[8]), lfo_delay=_v(common[9]),
        lfo_pitch_depth=_v(common[10]), lfo_amp_depth=_v(common[11]),
        lfo_sync=bool(lfo_sync), lfo_wave=_v(lfo_wave, 5),
        pitch_mod_sens=_v(pms, 7), transpose=_v(common[12], 48))


def decode_packed(p: bytes) -> Voice:
    """Lit une voix de bank (128 octets compressés)."""
    if len(p) != PACKED_VOICE_SIZE:
        raise ValueError(f"voix de {len(p)} o au lieu de {PACKED_VOICE_SIZE}")
    ops = []
    for i in range(6):
        o = p[i * 17:(i + 1) * 17]
        ops.append(Operator(
            rates=tuple(map(_v, o[0:4])), levels=tuple(map(_v, o[4:8])),
            break_point=_v(o[8]), left_depth=_v(o[9]), right_depth=_v(o[10]),
            left_curve=o[11] & 3, right_curve=(o[11] >> 2) & 3,
            rate_scaling=o[12] & 7, detune=_v((o[12] >> 3) & 15, 14),
            amp_mod_sens=o[13] & 3, velocity_sens=(o[13] >> 2) & 7,
            output_level=_v(o[14]),
            fixed=bool(o[15] & 1), coarse=(o[15] >> 1) & 31, fine=_v(o[16])))
    flags = (p[110] & 31, p[111] & 7, (p[111] >> 3) & 1,
             p[116] & 1, (p[116] >> 1) & 7, (p[116] >> 4) & 7)
    return _voice(ops, p[102:110] + p[112:116] + p[117:118], flags, voice_name(p))


def is_single_voice(msg: bytes) -> bool:
    """Une autre machine peut émettre 163 octets : l'en-tête Yamaha fait foi."""
    return len(msg) == VOICE_SIZE and msg[1] == YAMAHA and msg[3] == 0


def decode_single(msg: bytes) -> Voice:
    """Lit un message « voix seule » (163 octets, paramètres non compressés)."""
    if not is_single_voice(msg):
        raise ValueError(f"pas une voix seule DX7 ({len(msg)} o)")
    start, end = data_span(msg)
    d = msg[start:end]
    ops = []
    for i in range(6):
        o = d[i * 21:(i + 1) * 21]
        ops.append(Operator(
            rates=tuple(map(_v, o[0:4])), levels=tuple(map(_v, o[4:8])),
            break_point=_v(o[8]), left_depth=_v(o[9]), right_depth=_v(o[10]),
            left_curve=o[11] & 3, right_curve=o[12] & 3,
            rate_scaling=_v(o[13], 7), amp_mod_sens=o[14] & 3,
            velocity_sens=_v(o[15], 7), output_level=_v(o[16]),
            fixed=bool(o[17] & 1), coarse=o[18] & 31, fine=_v(o[19]),
            detune=_v(o[20], 14)))
    flags = (d[134], d[135], d[136] & 1, d[141] & 1, d[142], d[143])
    name = "".join(chr(b) if 32 <= b < 127 else " " for b in d[145:155]).rstrip()
    return _voice(ops, d[126:134] + d[137:141] + d[144:145], flags,
                  name or "(sans nom)")


# ── Mises à l'échelle ────────────────────────────────────────────────────────
def _scale_level(level: int) -> int:
    return 28 + level if level >= 20 else _LOW_LEVELS[level]


def _curve(group: int, depth: int, curve: int) -> int:
    """Courbes 0-3 : −LIN, −EXP, +EXP, +LIN."""
    if curve in (0, 3):
        s = (group * depth * 329) >> 12
    else:
        s = (_EXP_SCALE[min(group, 32)] * depth * 329) >> 15
    return -s if curve < 2 else s


def _keyboard_scaling(note: int, op: Operator) -> int:
    offset = note - op.break_point - 17
    if offset >= 0:
        return _curve((offset + 1) // 3, op.right_depth, op.right_curve)
    return _curve((1 - offset) // 3, op.left_depth, op.left_curve)


def _out_level(op: Operator, note: int, velocity: int) -> int:
    level = min(127, _scale_level(op.output_level) + _keyboard_scaling(note, op)) << 5
    vel = _VELOCITY[max(0, min(127, velocity)) >> 1] - 239
    return max(0, level + (((op.velocity_sens * vel + 7) >> 3) << 4))


def _log_freq(op: Operator, note: int) -> float:
    """Hauteur de l'opérateur, en log2(Hz)."""
    if op.fixed:
        f = math.log2(10) * ((op.coarse & 3) + op.fine / 100)
        return f + max(0, op.detune - 7) * 13457 / UNIT
    f = math.log2(440) + (note - 69) / 12
    f += 0.0209 * math.exp(-0.396 * f) / 7 * f * (op.detune - 7)
    return f + math.log2(op.coarse or 0.5) + math.log2(1 + op.fine / 100)


# ── Enveloppes et LFO, un pas par bloc ───────────────────────────────────────
def _envelope(op: Operator, note: int, velocity: int, held: int, total: int) -> np.ndarray:
    """Niveau à chaque bloc, en octaves (2^24 par octave), relâché au bloc `held`."""
    outlevel = _out_level(op, note, velocity)
    scaling = (op.rate_scaling * min(31, max(0, note // 3 - 7))) >> 3
    level = 0
    stage = target = inc = hold = 0
    rising = False

    def advance(new):
        nonlocal stage, target, inc, hold, rising
        stage = new
        if new > 3:
            return
        wanted = op.levels[new]
        target = max(16, ((_scale_level(wanted) >> 1) << 6) + outlevel - 4256) << 16
        rising = target > level
        q = min(63, ((op.rates[new] * 41) >> 6) + scaling)
        inc = (4 + (q & 3)) << (8 + (q >> 2))
        hold = 0
        if target == level or (new == 0 and wanted == 0):
            r = min(99, op.rates[new] + scaling)
            hold = _HOLD[r] if r < 77 else 20 * (99 - r)
            if r < 77 and new == 0 and wanted == 0:
                hold //= 20

    out = np.empty(total)
    advance(0)
    for n in range(total):
        if n == held:
            advance(3)
        if hold:
            hold -= BLOCK
            if hold <= 0:
                hold = 0
                advance(stage + 1)
        if not hold and (stage < 3 or (stage == 3 and n >= held)):
            if rising:
                level = max(level, 1716 << 16)
                level += (((17 << 24) - level) >> 24) * inc
                done = level >= target
            else:
                level -= inc
                done = level <= target
            if done:
                level = target
                advance(stage + 1)
        out[n] = level
    return out


def _pitch_envelope(v: Voice, held: int, total: int) -> np.ndarray:
    """Décalage de hauteur à chaque bloc, en octaves."""
    if len(set(v.pitch_levels)) == 1:
        return np.full(total, _PITCH_LEVEL[v.pitch_levels[0]] / 32)
    unit = BLOCK / (21.3 * RATE)
    out = np.empty(total)
    level, stage = _PITCH_LEVEL[v.pitch_levels[3]] / 32, 0
    for n in range(total):
        if n == held:
            stage = 3
        if stage < 3 or (stage == 3 and n >= held):
            target = _PITCH_LEVEL[v.pitch_levels[stage]] / 32
            step = _PITCH_RATE[v.pitch_rates[stage]] * unit
            if abs(target - level) <= step:
                level, stage = target, stage + 1
            else:
                level += math.copysign(step, target - level)
        out[n] = level
    return out


def _lfo(v: Voice, total: int) -> tuple[np.ndarray, np.ndarray]:
    """Forme d'onde du LFO (0…1) et sa montée progressive (0…1), par bloc."""
    phase = 0.5 + _LFO_HZ[v.lfo_speed] / BLOCKS_PER_S * np.arange(1, total + 1)
    p = phase % 1
    if v.lfo_wave == 0:
        wave = 1 - np.abs(2 * p - 1)
    elif v.lfo_wave == 1:
        wave = (0.5 - p) % 1
    elif v.lfo_wave == 2:
        wave = (p + 0.5) % 1
    elif v.lfo_wave == 3:
        wave = (p < 0.5).astype(float)
    elif v.lfo_wave == 4:
        wave = 0.5 + 0.5 * np.sin(2 * np.pi * p)
    else:                                   # échantillonné-bloqué
        steps, state = [], 0
        for _ in range(int(phase[-1]) + 1):
            steps.append(((state ^ 0x80) + 1) / 256)
            state = (state * 179 + 17) & 0xFF
        wave = np.array(steps)[phase.astype(int)]

    a = 99 - v.lfo_delay
    if a == 99:
        return wave, np.ones(total)
    a = (16 + (a & 15)) << (1 + (a >> 4))
    unit = 25190424 / BLOCKS_PER_S / 2 ** 32
    n = np.arange(1, total + 1)
    wait = math.ceil(0.5 / (unit * a))      # silence, puis montée
    ramp = (n - wait) * unit * max(0x80, a & 0xFF80) * 2
    return wave, np.clip(ramp, 0, 1)


# ── Rendu ────────────────────────────────────────────────────────────────────
def _ramp(per_block: np.ndarray) -> np.ndarray:
    """Interpole une valeur par bloc en une valeur par échantillon."""
    prev = np.concatenate(([0.0], per_block[:-1]))
    t = np.arange(1, BLOCK + 1) / BLOCK
    return (prev[:, None] + (per_block - prev)[:, None] * t).ravel()


def _feedback_loop(chain, k: float) -> list[np.ndarray]:
    """Opérateurs pris dans la boucle de réaction, échantillon par échantillon.

    Seul endroit non vectorisable : chaque échantillon dépend des deux
    précédents. `chain` va de l'entrée de la boucle à sa sortie.
    """
    sin, tau = math.sin, 2 * math.pi
    y0 = y = 0.0
    if len(chain) == 1:                     # 30 algorithmes sur 32
        phase, gain = chain[0]
        out = []
        for p, g in zip(phase.tolist(), gain.tolist()):
            y0, y = y, sin(tau * (p + (y0 + y) * k)) * g
            out.append(y)
        return [np.array(out)]
    outs = [[] for _ in chain]
    rows = zip(*(a.tolist() for pair in chain for a in pair))
    for row in rows:
        x = (y0 + y) * k
        for i, out in enumerate(outs):
            x = sin(tau * (row[2 * i] + x)) * row[2 * i + 1]
            out.append(x)
        y0, y = y, x
    return [np.array(o) for o in outs]


@lru_cache(maxsize=128)
def render(voice: Voice, note: int = 60, velocity: int = 100,
           hold: float = 1.0) -> np.ndarray:
    """Joue une note et renvoie ses échantillons (mono, float32, −1…1).

    `note` est une note MIDI, tenue `hold` secondes puis relâchée. Le tableau
    est vide si la voix n'émet rien. Il est partagé par le cache : ne pas
    l'écrire.
    """
    note = note + voice.transpose - 24
    alg = ALGORITHMS[voice.algorithm - 1]
    held = max(1, round(hold * BLOCKS_PER_S))
    total = held + round(MAX_TAIL * BLOCKS_PER_S)

    levels = {i + 1: _envelope(op, note, velocity, held, total)
              for i, op in enumerate(voice.operators)}
    wave, fade = _lfo(voice, total)

    # Trémolo : le LFO retire du niveau aux opérateurs qui y sont sensibles.
    if voice.lfo_amp_depth:
        depth = ((voice.lfo_amp_depth * 165) >> 6) / 256 * fade * (1 - wave)
        for i, op in enumerate(voice.operators):
            if op.amp_mod_sens:
                x = depth * _AMP_MOD_SENS[op.amp_mod_sens]
                cut = np.exp(x * 64 * 0.07 + 12.2) / UNIT
                levels[i + 1] = levels[i + 1] * np.maximum(0, 1 - cut)

    gains = {i: np.exp2(lv / UNIT - 14) for i, lv in levels.items()}

    # On ne calcule que jusqu'au dernier bloc audible (−72 dB).
    loud = np.flatnonzero(np.max([gains[c] for c in alg.carriers], axis=0) > 2 ** -12)
    if not len(loud):
        return np.zeros(0, dtype=np.float32)
    total = min(total, int(loud[-1]) + 2)

    vibrato = (((voice.lfo_pitch_depth * 165) >> 6) / 256 * fade
               * _PITCH_MOD_SENS[voice.pitch_mod_sens] / 256 * (2 * wave - 1))
    bend = (_pitch_envelope(voice, held, len(wave)) + vibrato)[:total]

    phases, amps = {}, {}
    for i, op in enumerate(voice.operators, start=1):
        shift = np.zeros(total) if op.fixed else bend
        step = np.repeat(np.exp2(_log_freq(op, note) + shift) / RATE, BLOCK)
        phases[i] = np.cumsum(step) - step
        amps[i] = _ramp(gains[i][:total])

    out: dict[int, np.ndarray] = {}
    if voice.feedback:
        src, dst = alg.feedback
        chain = list(range(dst, src - 1, -1))       # 6→6, ou 6→5→4 (algo 4)
        rendered = _feedback_loop([(phases[i], amps[i]) for i in chain],
                                  2.0 ** (voice.feedback - 9))
        out.update(zip(chain, rendered))
    for i in range(6, 0, -1):                       # un modulateur précède sa cible
        if i not in out:
            mod = sum(out[m] for m in alg.modulators.get(i, ()))
            out[i] = np.sin(2 * np.pi * (phases[i] + mod)) * amps[i]

    # Niveau fixe, pour qu'une voix faible s'entende faible ; on ne rabat que
    # les mélanges à nombreuses porteuses qui satureraient.
    mix = sum(out[c] for c in alg.carriers) * 0.2
    mix *= min(1.0, 0.9 / max(1e-9, float(np.abs(mix).max())))
    end = min(len(mix), RATE // 50)                 # fondu : jamais de clic
    mix[-end:] *= np.linspace(1, 0, end)
    mix = mix.astype(np.float32)
    mix.flags.writeable = False
    return mix
