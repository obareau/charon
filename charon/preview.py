"""Panneau de préécoute : un clavier, et la voix qu'on vient de toucher."""
from PySide6.QtCore import QRectF, QSettings, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QPainter, QPen
from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QHBoxLayout, QLabel, QPushButton, QSizePolicy,
    QSlider, QSpinBox, QVBoxLayout, QWidget,
)

from . import fm
from .audio import Player

BLACK = {1, 3, 6, 8, 10}


class Keyboard(QWidget):
    """Cinq octaves, de do1 à do6 (do3 = 60, la convention Yamaha)."""

    pressed = Signal(int)
    LOW, HIGH = 36, 96

    def __init__(self):
        super().__init__()
        self.note = 60
        self.setFixedHeight(58)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        self._whites = [n for n in range(self.LOW, self.HIGH + 1) if n % 12 not in BLACK]

    def _rect(self, note: int) -> QRectF:
        w = self.width() / len(self._whites)
        if note % 12 in BLACK:
            x = (self._whites.index(note - 1) + 1) * w
            return QRectF(x - w * .3, 0, w * .6, self.height() * .6)
        return QRectF(self._whites.index(note) * w, 0, w, self.height())

    def _at(self, pos) -> int | None:
        notes = range(self.LOW, self.HIGH + 1)
        # les touches noires sont posées par-dessus : elles répondent d'abord
        for n in sorted(notes, key=lambda n: n % 12 not in BLACK):
            if self._rect(n).contains(pos):
                return n
        return None

    def _press(self, pos, again: bool):
        n = self._at(pos)
        if n is not None and (again or n != self.note):
            self.note = n
            self.update()
            self.pressed.emit(n)

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton:
            self._press(e.position(), True)

    def mouseMoveEvent(self, e):
        if e.buttons() & Qt.LeftButton:
            self._press(e.position(), False)

    def paintEvent(self, _):
        p = QPainter(self)
        p.setPen(QPen(QColor("#2B2724"), 1))
        for n in self._whites:
            r = self._rect(n)
            p.setBrush(QColor("#C2551F" if n == self.note else "#E4DAC6"))
            p.drawRect(r)
            if n % 12 == 0:
                p.setPen(QColor("#FFF1E2" if n == self.note else "#7C7260"))
                font = p.font()
                font.setPixelSize(9)
                p.setFont(font)
                p.drawText(r.adjusted(0, 0, 0, -3), Qt.AlignHCenter | Qt.AlignBottom,
                           f"do{n // 12 - 2}")
                p.setPen(QPen(QColor("#2B2724"), 1))
        for n in range(self.LOW, self.HIGH + 1):
            if n % 12 in BLACK:
                p.setBrush(QColor("#C2551F" if n == self.note else "#1C1916"))
                p.drawRect(self._rect(n))


class PreviewPanel(QWidget):
    """Reçoit des voix décodées, les joue. Ne sait rien des fichiers."""

    log = Signal(str)

    def __init__(self):
        super().__init__()
        self.voice: fm.Voice | None = None
        self.player = Player()

        v = QVBoxLayout(self)
        v.setContentsMargins(0, 0, 0, 0)
        v.setSpacing(6)
        row = QHBoxLayout()
        row.addWidget(self._section("Préécoute"))
        self.label = QLabel("choisis une voix")
        self.label.setObjectName("subtitle")
        row.addWidget(self.label, 1)

        self.auto = QCheckBox("jouer à la sélection")
        self.auto.setChecked(True)
        row.addWidget(self.auto)

        row.addWidget(self._section("Tenue"))
        self.hold = QComboBox()
        for text, seconds in (("brève", .25), ("1 s", 1.0), ("3 s", 3.0)):
            self.hold.addItem(text, seconds)
        self.hold.setCurrentIndex(1)
        row.addWidget(self.hold)

        row.addWidget(self._section("Vélocité"))
        self.velocity = QSpinBox()
        self.velocity.setRange(1, 127)
        self.velocity.setValue(100)
        row.addWidget(self.velocity)

        row.addWidget(self._section("Volume"))
        self.volume = QSlider(Qt.Horizontal)
        self.volume.setRange(0, 100)
        self.volume.setFixedWidth(90)
        self.volume.valueChanged.connect(self.set_volume)
        saved = int(QSettings("robotariis", "charon").value("volume", 50))
        self.volume.setValue(saved)
        self.set_volume(saved)
        row.addWidget(self.volume)

        stop = QPushButton("Couper")
        stop.clicked.connect(self.stop)
        row.addWidget(stop)
        v.addLayout(row)

        self.keys = Keyboard()
        self.keys.pressed.connect(lambda _: self.play(cut=False))
        v.addWidget(self.keys)

        # Un clic émet à la fois « pressé » et « ligne courante changée » : on
        # attend un instant pour ne jouer qu'une fois. Flèche maintenue : idem,
        # seule la voix où l'on s'arrête est rendue.
        self._pending = QTimer(self)
        self._pending.setSingleShot(True)
        self._pending.setInterval(40)
        self._pending.timeout.connect(lambda: self.play(cut=True))
        self.auto.toggled.connect(lambda on: on or self._pending.stop())

        self._idle = QTimer(self)
        self._idle.timeout.connect(self.player.close_if_idle)
        self._idle.start(5000)

    @staticmethod
    def _section(text: str) -> QLabel:
        lab = QLabel(text)
        lab.setProperty("class", "section")
        return lab

    def show_voice(self, voice: fm.Voice):
        self.voice = voice
        self.label.setText(f"{voice.name} · algorithme {voice.algorithm}")
        if self.auto.isChecked():
            self._pending.start()

    def set_volume(self, value: int):
        """Courbe au carré : l'oreille entend le milieu du curseur comme un milieu."""
        self.player.mixer.volume = (value / 100) ** 2
        QSettings("robotariis", "charon").setValue("volume", value)

    def stop(self):
        self._pending.stop()        # un son en attente ne doit pas démarrer après
        self.player.stop()

    def clear(self, text: str):
        self.voice = None
        self.stop()
        self.label.setText(text)

    def play(self, cut: bool):
        if self.voice is None:
            return
        samples = fm.render(self.voice, self.keys.note, self.velocity.value(),
                            self.hold.currentData())
        name = f"{self.voice.name} · algorithme {self.voice.algorithm}"
        if not len(samples):
            self.player.stop()
            self.label.setText(f"{name} · muette")
            return
        self.label.setText(name)
        try:
            self.player.play(samples, cut)
        except RuntimeError as exc:
            self.auto.setChecked(False)     # une fois suffit, pas à chaque clic
            self.log.emit(f"✗ préécoute : {exc}")
