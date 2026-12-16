"""Le noyau Swift (macos/) doit faire exactement ce que fait le Python.

Deux moteurs à tenir d'accord : le Python sert de référence, et le Swift lui est
comparé échantillon par échantillon. S'ignore là où l'on ne peut pas compiler.
"""
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
import pytest

from charon import fm
from charon.sysex import Message, build_bank, voice_name, voices
from test_fm import EPIANO

MACOS = Path(__file__).parent.parent / "macos"

pytestmark = pytest.mark.skipif(
    sys.platform != "darwin" or not shutil.which("swift"),
    reason="le noyau Swift ne se compile que sur macOS")


@pytest.fixture(scope="module")
def check():
    build = ["swift", "build", "-c", "release", "--package-path", str(MACOS),
             "--product", "CharonCheck"]
    subprocess.run(build, check=True, capture_output=True, text=True)
    where = subprocess.run([*build, "--show-bin-path"], check=True,
                           capture_output=True, text=True).stdout.strip()

    def run(*args):
        r = subprocess.run([f"{where}/CharonCheck", *map(str, args)],
                           capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        return r.stdout
    return run


def _random_voice(rng, algorithm: int) -> bytes:
    """Voix aléatoire mais audible, aux paramètres dans leurs bornes."""
    v = bytearray()
    for _ in range(6):
        v += bytes(rng.integers(20, 100, 4).tolist())                   # vitesses
        v += bytes([*rng.integers(40, 100, 3).tolist(), int(rng.integers(0, 40))])
        v += bytes(rng.integers(0, 100, 3).tolist())                    # mise à l'échelle
        v += bytes([int(rng.integers(0, 16)),
                    int(rng.integers(0, 8) | rng.integers(0, 15) << 3),
                    int(rng.integers(0, 32)), int(rng.integers(60, 100)),
                    int((rng.random() < .15) | rng.integers(0, 32) << 1),
                    int(rng.integers(0, 100))])
    flat = rng.random() < .5
    v += bytes(rng.integers(20, 100, 4).tolist())
    v += bytes([50] * 4 if flat else rng.integers(35, 66, 4).tolist())
    v += bytes([algorithm, int(rng.integers(0, 16)), *rng.integers(0, 100, 4).tolist(),
                int(rng.integers(0, 2) | rng.integers(0, 6) << 1 | rng.integers(0, 8) << 4),
                int(rng.integers(12, 37))])
    return bytes(v) + f"ALEA {algorithm:02d}   ".encode()


def _single(p: bytes) -> bytes:
    """La même voix, en message de 163 octets."""
    d = bytearray()
    for i in range(6):
        o = p[i * 17:(i + 1) * 17]
        d += o[:11] + bytes([o[11] & 3, o[11] >> 2, o[12] & 7, o[13] & 3, o[13] >> 2,
                             o[14], o[15] & 1, o[15] >> 1, o[16], o[12] >> 3])
    d += p[102:111] + bytes([p[111] & 7, p[111] >> 3]) + p[112:116]
    d += bytes([p[116] & 1, (p[116] >> 1) & 7, p[116] >> 4]) + p[117:128]
    chk = -sum(d) & 0x7F
    return bytes([0xF0, 0x43, 0, 0, 1, 0x1B]) + bytes(d) + bytes([chk, 0xF7])


def _compare(check, tmp_path, blob, decoded, note, velocity, held=300):
    """Écart maximal, voix par voix, entre les deux rendus."""
    tail = round(fm.MAX_TAIL * fm.BLOCKS_PER_S)
    (tmp_path / "v.syx").write_bytes(blob)
    check("render", tmp_path / "v.syx", note, velocity, held, tail, tmp_path / "v.raw")
    swift = np.fromfile(tmp_path / "v.raw", dtype=np.float64).reshape(len(decoded), -1)
    ecarts, audibles = [], 0
    for v, s in zip(decoded, swift):
        ref = fm.render(v, note, velocity, held / fm.BLOCKS_PER_S)
        if not len(ref):
            assert np.abs(s).max() < 0.01, v.name
            ecarts.append(0.0)
            continue
        audibles += 1
        s = s[:len(ref)] * min(1, 0.9 / np.abs(s[:len(ref)]).max())     # limiteur du Python
        n = len(ref) - fm.RATE // 50                                    # et son fondu final
        ecarts.append(float(np.abs(s[:n] - ref[:n]).max()))
    return ecarts, audibles


@pytest.mark.parametrize("note,velocity", [(60, 100), (31, 127), (91, 40)])
def test_meme_son_que_le_python(check, tmp_path, note, velocity):
    rng = np.random.default_rng(note)
    packed = [_random_voice(rng, a) for a in range(32)]
    ecarts, audibles = _compare(check, tmp_path, build_bank(packed),
                                [fm.decode_packed(p) for p in packed], note, velocity)
    assert audibles >= 25, "des voix muettes ne prouveraient rien"
    assert max(ecarts) < 1e-5, [f"{i + 1}: {e:.1e}" for i, e in enumerate(ecarts) if e >= 1e-5]


def test_meme_son_pour_une_vraie_voix_et_une_voix_seule(check, tmp_path):
    msg = _single(EPIANO)
    ecarts, audibles = _compare(check, tmp_path, msg,
                                [fm.decode_single(msg)], 60, 100)
    assert audibles == 1 and ecarts[0] < 1e-5


def test_meme_lecture_des_fichiers(check, tmp_path):
    bank = build_bank([EPIANO, bytes(range(118)) + b"\x01 A\x7fB     "], channel=7)
    abime = bytearray(bank)
    abime[50] ^= 1
    blob = (b"\x00\x12" + bank + b"\xff" + bytes(abime) + _single(EPIANO)
            + bytes([0xF0, 0x41, 0x10, 0x02, 0xF7]) + bytes([0xF0, 0x43, 0x00]))
    (tmp_path / "f.syx").write_bytes(blob)
    lignes = [li.split("\t") for li in check("inspect", tmp_path / "f.syx").splitlines()]

    from charon.sysex import split_messages
    msgs = [Message(m) for m in split_messages(blob)]
    assert len(lignes) == len(msgs) == 4
    for ligne, m in zip(lignes, msgs):
        assert ligne[:3] == [m.format_name, m.status(), str(m.channel or "-")]
        if len(m.raw) == len(bank):
            assert ligne[3:] == [voice_name(v) for v in voices(m.raw)]
    assert lignes[2][3] == "E.PIANO 1"


def test_meme_bank_assemblee_octet_pour_octet(check, tmp_path):
    rng = np.random.default_rng(3)
    vs = [_random_voice(rng, a) for a in range(32)]
    (tmp_path / "a.syx").write_bytes(build_bank(vs))
    check("rebuild", tmp_path / "a.syx", 5, "31,0,7,7", tmp_path / "b.syx")
    attendu = build_bank([vs[31], vs[0], vs[7], vs[7]], channel=5)
    assert (tmp_path / "b.syx").read_bytes() == attendu


def test_polyphonie_temps_reel(check, tmp_path):
    """Durée, coupure, limiteur, concurrence, zéro allocation sur le fil audio."""
    (tmp_path / "a.syx").write_bytes(build_bank([EPIANO]))
    assert "3000 notes" in check("synth", tmp_path / "a.syx")


def test_envoi_midi_reel(check):
    """Vers une destination virtuelle : identité, interruption, débranchement."""
    sortie = check("midi")
    if "indisponible" in sortie:
        pytest.skip("pas de CoreMIDI ici")
    assert "port disparu" in sortie
