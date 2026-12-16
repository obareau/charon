"""Le moteur de préécoute : lecture des paramètres, puis physique du son rendu."""
from dataclasses import replace

import numpy as np
import pytest

from charon import fm
from charon.audio import FADE, MAX_VOICES, Mixer
from charon.sysex import BULK_SIZE, EMPTY_VOICE, build_bank, voices

# La voix E.PIANO 1 telle que livrée avec music-synthesizer-for-android.
EPIANO = bytes([
    95, 29, 20, 50, 99, 95, 0, 0, 41, 0, 19, 0, 115, 24, 79, 2, 0,
    95, 20, 20, 50, 99, 95, 0, 0, 0, 0, 0, 0, 3, 0, 99, 2, 0,
    95, 29, 20, 50, 99, 95, 0, 0, 0, 0, 0, 0, 59, 24, 89, 2, 0,
    95, 20, 20, 50, 99, 95, 0, 0, 0, 0, 0, 0, 59, 8, 99, 2, 0,
    95, 50, 35, 78, 99, 75, 0, 0, 0, 0, 0, 0, 59, 28, 58, 28, 0,
    96, 25, 25, 67, 99, 75, 0, 0, 0, 0, 0, 0, 83, 8, 99, 2, 0,
    94, 67, 95, 60, 50, 50, 50, 50, 4, 6, 34, 33, 0, 0, 56, 24,
]) + b"E.PIANO 1 "

# Les 32 algorithmes selon Dexed (fm_core.cc), OP6 d'abord. Quartet haut : bus
# d'entrée et boucle (0x40 entre, 0x80 sort). Quartet bas : bus de sortie, 4 = ajoute.
DEXED = """
c1 11 11 14 01 14  01 11 11 14 c1 14  c1 11 14 01 11 14  c1 11 94 01 11 14
c1 14 01 14 01 14  c1 94 01 14 01 14  c1 11 05 14 01 14  01 11 c5 14 01 14
01 11 05 14 c1 14  01 05 14 c1 11 14  c1 05 14 01 11 14  01 05 05 14 c1 14
c1 05 05 14 01 14  c1 05 11 14 01 14  01 05 11 14 c1 14  c1 11 02 25 05 14
01 11 02 25 c5 14  01 11 11 c5 05 14  c1 14 14 01 11 14  01 05 14 c1 14 14
01 14 14 c1 14 14  c1 14 14 14 01 14  c1 14 14 01 14 04  c1 14 14 14 04 04
c1 14 14 04 04 04  c1 05 14 01 14 04  01 05 14 c1 14 04  04 c1 11 14 01 14
c1 14 01 14 04 04  04 c1 11 14 04 04  c1 14 04 04 04 04  c4 04 04 04 04 04
""".split()


def _op(level=0, **k) -> fm.Operator:
    """Opérateur à attaque instantanée, tenu plein tant que la note est jouée."""
    base = dict(rates=(99,) * 4, levels=(99, 99, 99, 0), break_point=0,
                left_depth=0, right_depth=0, left_curve=0, right_curve=0,
                rate_scaling=0, amp_mod_sens=0, velocity_sens=0,
                output_level=level, fixed=False, coarse=1, fine=0, detune=7)
    return fm.Operator(**{**base, **k})


def _voice(ops, **k) -> fm.Voice:
    """`ops` : {numéro d'opérateur: opérateur} ; les absents sont muets."""
    base = dict(name="T", operators=tuple(ops.get(i, _op()) for i in range(1, 7)),
                pitch_rates=(99,) * 4, pitch_levels=(50,) * 4, algorithm=32,
                feedback=0, key_sync=True, lfo_speed=35, lfo_delay=0,
                lfo_pitch_depth=0, lfo_amp_depth=0, lfo_sync=True, lfo_wave=0,
                pitch_mod_sens=0, transpose=24)
    return fm.Voice(**{**base, **k})


def _spectrum(x):
    """Une seconde prise dans la partie stable : une case = un hertz."""
    x = x[fm.RATE // 2:fm.RATE // 2 + fm.RATE]
    return np.abs(np.fft.rfft(x * np.hanning(len(x)))) / len(x) * 4


# ── lecture ──────────────────────────────────────────────────────────────────
def test_tables_completes():
    assert len(fm._PITCH_LEVEL) == len(fm._PITCH_RATE) == len(fm._LFO_HZ) == 100
    assert fm._PITCH_LEVEL[50] == 0
    assert len(fm._HOLD) == 77 and len(fm._VELOCITY) == 64


def test_epiano_decode():
    v = fm.decode_packed(EPIANO)
    assert (v.name, v.algorithm, v.feedback, v.transpose) == ("E.PIANO 1", 5, 6, 24)
    op1, op2 = v.operators[0], v.operators[1]
    assert op1.rates == (96, 25, 25, 67) and op1.output_level == 99
    assert (op2.coarse, op2.output_level) == (14, 58), "la célèbre cloche à 14×"
    assert (op1.detune, op1.rate_scaling, op1.velocity_sens) == (10, 3, 2)


def test_voix_seule_et_voix_de_bank_disent_la_meme_chose():
    """Les deux encodages du même patch doivent donner la même voix."""
    p, d = EPIANO, bytearray()
    for i in range(6):
        o = p[i * 17:(i + 1) * 17]
        d += o[:11] + bytes([o[11] & 3, o[11] >> 2, o[12] & 7, o[13] & 3, o[13] >> 2,
                             o[14], o[15] & 1, o[15] >> 1, o[16], o[12] >> 3])
    d += p[102:111] + bytes([p[111] & 7, p[111] >> 3]) + p[112:116]
    d += bytes([p[116] & 1, (p[116] >> 1) & 7, p[116] >> 4]) + p[117:128]
    assert len(d) == 155
    msg = bytes([0xF0, 0x43, 0, 0, 1, 0x1B]) + bytes(d) + bytes([0, 0xF7])
    assert fm.decode_single(msg) == fm.decode_packed(EPIANO)
    with pytest.raises(ValueError):
        fm.decode_single(msg[:1] + b"\x41" + msg[2:])      # même taille, autre marque


def test_octets_abimes_sonnent_sans_planter():
    rng = np.random.default_rng(1)
    for _ in range(40):
        v = fm.decode_packed(rng.integers(0, 256, 128, dtype=np.uint8).tobytes())
        assert np.isfinite(fm.render(v, 60, 100, 0.1)).all()


def test_ecouter_ne_change_pas_la_bank():
    bank = build_bank([EPIANO])
    avant = bytes(bank)
    for v in voices(bank)[:2]:
        fm.render(fm.decode_packed(v), 60, 100, 0.1)
    assert bank == avant and len(bank) == BULK_SIZE and voices(bank)[0] == EPIANO


# ── algorithmes ──────────────────────────────────────────────────────────────
@pytest.mark.parametrize("n", range(32))
def test_algorithme_conforme_a_dexed(n):
    carriers, mods, bus, entree, sortie = set(), {}, {1: [], 2: []}, None, None
    for op, flags in zip(range(6, 0, -1), (int(f, 16) for f in DEXED[n * 6:n * 6 + 6])):
        if (flags >> 4) & 3:
            mods[op] = set(bus[(flags >> 4) & 3])
        if flags & 0x40:
            entree = op
        if flags & 0x80:
            sortie = op
        if flags & 3 == 0:
            carriers.add(op)
        elif flags & 4:
            bus[flags & 3].append(op)
        else:
            bus[flags & 3] = [op]
    a = fm.ALGORITHMS[n]
    assert set(a.carriers) == carriers
    assert {k: set(v) for k, v in a.modulators.items()} == mods
    assert a.feedback == (sortie, entree)


# ── son ──────────────────────────────────────────────────────────────────────
def test_la_440():
    s = _spectrum(fm.render(_voice({1: _op(99)}), 69, 100, 2.0))
    assert s.argmax() == 440
    assert s[[880, 1320]].max() < s[440] / 1000, "une sinusoïde pure, sans harmoniques"


def test_rapport_frequence_fixe_et_transposition():
    s = _spectrum(fm.render(_voice({1: _op(99, coarse=3)}), 69, 100, 2.0))
    assert s.argmax() == 1320
    s = _spectrum(fm.render(_voice({1: _op(99, fixed=True, coarse=3)}), 40, 100, 2.0))
    assert s.argmax() == 1000
    s = _spectrum(fm.render(_voice({1: _op(99)}, transpose=12), 69, 100, 2.0))
    assert s.argmax() == 220


@pytest.mark.parametrize("level", [60, 75, 85])
def test_bandes_laterales_selon_bessel(level):
    """La FM a une solution exacte : la raie k vaut J_k(indice)."""
    v = _voice({1: _op(99, fixed=True, coarse=3), 2: _op(level, fixed=True, coarse=2)},
               algorithm=1)                                 # 1000 Hz modulé à 100 Hz
    beta = 2 * np.pi * 2 ** ((99 - 99) / 8 + 1 - (99 - level) / 8)
    t = np.linspace(0, np.pi, 20001)
    ref = _spectrum(fm.render(_voice({1: _op(99, fixed=True, coarse=3)}), 60, 100, 2.0))
    s = _spectrum(fm.render(v, 60, 100, 2.0)) / ref[1000]
    for k in range(5):
        f = np.cos(k * t - beta * np.sin(t))
        bessel = abs(((f[1:] + f[:-1]) / 2).sum() * (t[1] - t[0]) / np.pi)
        assert s[1000 + 100 * k] == pytest.approx(bessel, abs=0.02)


def test_reaction_enrichit_le_son_meme_en_boucle_de_trois():
    for algo, ops in ((32, {6: _op(99)}), (4, {i: _op(80) for i in (4, 5, 6)}),
                      (6, {i: _op(80) for i in (5, 6)})):
        sec = fm.render(_voice(ops, algorithm=algo), 60, 100, 2.0)
        fb = fm.render(_voice(ops, algorithm=algo, feedback=7), 60, 100, 2.0)
        n = min(len(sec), len(fb))
        assert np.abs(sec[:n] - fb[:n]).max() > 0.01, f"algorithme {algo}"


def test_velocite_et_enveloppe():
    v = _voice({1: _op(90, velocity_sens=7, rates=(99, 99, 99, 50))})
    fort, doux = (fm.render(v, 60, vel, 0.5) for vel in (127, 30))
    assert np.abs(fort).max() > 2 * np.abs(doux).max()
    tenue = np.abs(fort[fm.RATE // 4:fm.RATE // 2]).max()
    fin = np.abs(fort[-fm.RATE // 20:]).max()
    assert fin < tenue / 20, "la note s'éteint après le relâchement"


def test_vibrato_et_tremolo():
    v = _voice({1: _op(99, amp_mod_sens=3)})
    plat = fm.render(v, 69, 100, 2.0)
    vib = fm.render(replace(v, lfo_pitch_depth=99, pitch_mod_sens=7), 69, 100, 2.0)
    assert _spectrum(vib)[440] < _spectrum(plat)[440] / 3, "l'énergie quitte la raie"
    trem = fm.render(replace(v, lfo_amp_depth=99), 69, 100, 2.0)
    creux = [np.abs(b).max() for b in np.split(trem[22050:22050 + 44100], 100)]
    assert min(creux) < max(creux) / 10


def test_toujours_borne_et_sans_clic():
    for algo in range(1, 33):
        v = _voice({i: _op(99) for i in range(1, 7)}, algorithm=algo, feedback=7)
        x = fm.render(v, 48, 127, 0.2)
        assert 0.1 < np.abs(x).max() <= 0.9001
        assert abs(x[-1]) < 1e-6


def test_une_voix_sans_fin_est_coupee():
    v = _voice({1: _op(99, levels=(99,) * 4)})
    assert len(fm.render(v, 60, 100, 1.0)) <= (1.1 + fm.MAX_TAIL) * fm.RATE


def test_voix_muette():
    assert len(fm.render(fm.decode_packed(EMPTY_VOICE))) == 0


def test_epiano_decroit_comme_un_piano():
    x = fm.render(fm.decode_packed(EPIANO), 60, 100, 3.0)
    a, b = np.abs(x[:22050]).max(), np.abs(x[2 * 44100:int(2.5 * 44100)]).max()
    assert a > 0.1 and b < a / 2


# ── mélangeur ────────────────────────────────────────────────────────────────
def test_melangeur_superpose_et_coupe():
    m, un = Mixer(), np.full(44100, 0.1, dtype=np.float32)
    assert m.volume <= 0.25, "au premier lancement, la préécoute reste discrète"
    m.volume = 1
    m.add(un)
    m.add(un)
    assert m.read(100) == pytest.approx(0.2)
    m.add(un * 2, cut=True)
    m.read(FADE)
    assert m.read(100) == pytest.approx(0.2), "seule la dernière reste"
    m.stop()
    m.read(FADE)
    assert not m.read(100).any() and m.idle > 0


def test_melangeur_limite_le_nombre_de_notes():
    m = Mixer()
    m.volume = 1
    for _ in range(MAX_VOICES * 2):
        m.add(np.full(44100, 0.01, dtype=np.float32))
    m.read(FADE)
    assert m.read(10) == pytest.approx(0.01 * MAX_VOICES)
