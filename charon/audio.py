"""Sortie son de la préécoute. N'importe jamais Qt.

`sounddevice` s'importe au premier son, pas au lancement : sur un Linux sans
PortAudio l'import lève, et l'absence de préécoute ne doit pas empêcher
d'envoyer un SysEx.
"""
import threading

import numpy as np

from .fm import RATE

MAX_VOICES = 8
FADE = RATE // 100          # 10 ms : couper une note net ferait un clic
IDLE = RATE * 10            # flux refermé après 10 s de silence


class Mixer:
    """Superpose les notes en cours. Sans périphérique, donc testable."""

    def __init__(self):
        self._lock = threading.Lock()
        self._notes: list[list] = []        # [échantillons, position]
        self.idle = 0
        self.volume = 0.25          # −12 dB : une note seule atteint presque le plein

    def add(self, samples: np.ndarray, cut: bool = False):
        with self._lock:
            if cut:
                self._release(self._notes)
            else:
                self._release(self._notes[:-(MAX_VOICES - 1)])
            self._notes.append([samples, 0])
            self.idle = 0

    def stop(self):
        with self._lock:
            self._release(self._notes)

    def clear(self):
        with self._lock:
            self._notes = []

    @staticmethod
    def _release(notes):
        for n in notes:
            tail = n[0][n[1]:n[1] + FADE]
            n[0], n[1] = tail * np.linspace(1, 0, len(tail), dtype=np.float32), 0

    def read(self, frames: int) -> np.ndarray:
        out = np.zeros(frames, dtype=np.float32)
        with self._lock:
            for n in self._notes:
                part = n[0][n[1]:n[1] + frames]
                out[:len(part)] += part
                n[1] += frames
            self._notes = [n for n in self._notes if n[1] < len(n[0])]
            self.idle = 0 if self._notes else self.idle + frames
        return np.clip(out, -1, 1, out=out) * np.float32(self.volume)


class Player:
    def __init__(self):
        self.mixer = Mixer()
        self._stream = None

    def play(self, samples: np.ndarray, cut: bool = False):
        """Joue, en ouvrant la sortie au besoin. Lève RuntimeError si impossible."""
        self.mixer.add(samples, cut)
        if self._stream is not None and self._stream.active:
            return
        try:
            import sounddevice as sd
            if self._stream is not None:
                self._stream.close()
                self._stream = None
            # PortAudio fige la liste des sorties à son démarrage : on la
            # relit, sinon un casque branché entre-temps reste muet.
            sd._terminate()
            sd._initialize()

            def callback(outdata, frames, _time, _status):
                outdata[:, 0] = self.mixer.read(frames)

            self._stream = sd.OutputStream(
                samplerate=RATE, channels=1, dtype="float32",
                latency="high", callback=callback)
            self._stream.start()
        except Exception as exc:                    # noqa: BLE001
            self._stream = None
            self.mixer.clear()
            raise RuntimeError(f"pas de sortie audio ({exc})") from exc

    def stop(self):
        self.mixer.stop()

    def close_if_idle(self):
        """Rend la sortie son. À appeler depuis le même fil que `play` : décidé
        dans le rappel audio, l'arrêt pourrait avaler une note qui arrive."""
        if self._stream is not None and self.mixer.idle > IDLE:
            self._stream.close()
            self._stream = None
