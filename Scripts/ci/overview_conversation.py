"""The conversation the overview is tried on (#903): a transcript of Claude Code's shape, in French,
which the mock agent reads as its own, with what the overview marks — commits, tests that pass and
fail, a push, messages.

Usage: overview_conversation.py <exchanges>, written to the standard output
       overview_conversation.py more <answers>, those that arrive after (#913)
       overview_conversation.py picture, an image pasted and an answer with a wide table (#913)
"""

import base64
import json
import struct
import sys
import time
import zlib

QUESTIONS = [
    "Peux-tu vérifier le calcul de la remise du panier ?",
    "Et si le client ajoute un livre à un panier qui a déjà une remise ? Regarde aussi les arrondis, "
    "le total affiché est parfois décalé d'un centime.",
    "Ajoute un test pour ce cas.",
    "Merci. Publie la branche quand c'est vert.",
]
ANSWER = """J'ai relu `Sources/Panier/Remise.swift` : la remise était appliquée **deux fois**.

1. La première à l'ajout de l'article.
2. La seconde à l'affichage du total, par le [formateur](https://example.com/format).

```swift
func total(remise: Decimal) -> Decimal {
  guard remise > 0 else { return sousTotal }
  return (sousTotal * (1 - remise)).arrondi(2)
}
```

L'arrondi se fait maintenant une seule fois, à la fin."""
# The last answer: a command the user is given to run (#548).
TO_RUN = ANSWER + "\n\nPour vérifier toi-même :\n\n```\n! echo bonjour\n```"
# Too wide for a line: its cells wrap (#913).
TABLE = """Voici ce que montre ta capture :

| Étape | Ce qui se passe | Ce qui change |
|---|---|---|
| Ajout | La remise est calculée sur le prix de l'article, puis gardée avec lui dans le panier | Le total n'est plus arrondi à cet endroit, **une seule fois** à la fin |
| Total | Les articles sont additionnés avec leur remise, sans l'appliquer une seconde fois | Le `sousTotal` et le total ne diffèrent plus que des frais de port |
| Affichage | Le [formateur](https://example.com/format) écrit le montant dans la langue du navigateur | Rien |

Le graphique suit donc le total affiché."""


def picture():
    """Bars on a pale ground, as a PNG in base 64."""
    width, height = 640, 360
    bars = [120, 210, 160, 290, 240, 320]
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            bar, inside = divmod(x - 20, 100)
            filled = 0 <= bar < len(bars) and inside < 76 and height - y < bars[bar]
            rows += bytes((60, 110 + 20 * bar, 200) if filled else (236, 240, 246))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(
            ">I", zlib.crc32(kind + data))

    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(bytes(rows))) + chunk(b"IEND", b""))
    return base64.b64encode(png).decode("ascii")


COMMANDS = [
    ("git commit -am 'Arrondir le total une seule fois'",
     "[remise 1a2b3c4] Arrondir le total une seule fois\n 2 files changed, 9 insertions(+)", False),
    ("swift test", "✔ Test run with 42 tests passed after 1.2 seconds.", False),
    ("swift test", "✘ Test run with 42 tests failed after 1.4 seconds with 3 issues.", True),
    ("git push -u origin remise",
     "To github.com:exemple/panier.git\n * [new branch]      remise -> remise", False),
]


def main():
    pasted = sys.argv[1] == "picture"
    arriving = sys.argv[1] == "more"
    exchanges = 0 if pasted else int(sys.argv[2 if arriving else 1])
    # Windows' own encoding has no "✔", and its lines end otherwise.
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    file = sys.stdout
    number = 200000 if pasted else 100000 if arriving else 0

    def moment(index):
        """A minute between two exchanges, in three days: the last ones today, those before the day
        before, the first half three days ago."""
        days = 3 if index < exchanges // 2 else 1 if index < exchanges - 4 else 0
        return time.time() - (exchanges - index) * 60 - days * 86400

    def line(kind, content, when, **more):
        nonlocal number
        number += 1
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(when))
        return json.dumps({
            "type": kind, "uuid": f"o-{number}", "timestamp": stamp,
            "message": {"role": kind, "content": content}, **more}, ensure_ascii=False) + "\n"

    if pasted:
        file.write(line("user", [
            {"type": "text", "text": "Le graphique est-il juste, maintenant ?"},
            {"type": "image", "source": {
                "type": "base64", "media_type": "image/png", "data": picture()}}], time.time()))
        file.write(line("assistant", [{"type": "text", "text": TABLE}], time.time() + 1))
        return

    if arriving:
        for index in range(exchanges):
            file.write(line("assistant", [{
                "type": "text", "text": f"Vérification {index + 1} : tout est vert."}], time.time()))
        return

    for index in range(exchanges):
        when = moment(index)
        file.write(line("user", QUESTIONS[index % len(QUESTIONS)], when))
        if index % 5 == 2:
            command, output, failed = COMMANDS[index // 5 % len(COMMANDS)]
            call = f"call-{index}"
            file.write(line("assistant", [{
                "type": "tool_use", "id": call, "name": "Bash",
                "input": {"command": command}}], when + 5))
            file.write(line("user", [{
                "type": "tool_result", "tool_use_id": call, "content": output,
                "is_error": failed}], when + 9,
                toolUseResult={"stdout": output, "stderr": "", "interrupted": False}))
        file.write(line("assistant", [{
            "type": "text", "text": TO_RUN if index == exchanges - 1 else ANSWER}], when + 20))


if __name__ == "__main__":
    main()
