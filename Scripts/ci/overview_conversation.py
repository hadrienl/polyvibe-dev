"""The conversation the overview is tried on (#903): a transcript of Claude Code's shape, in French,
which the mock agent reads as its own, with what the overview marks — commits, tests that pass and
fail, a push, messages.

Usage: overview_conversation.py <exchanges>, written to the standard output
"""

import json
import sys
import time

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
COMMANDS = [
    ("git commit -am 'Arrondir le total une seule fois'",
     "[remise 1a2b3c4] Arrondir le total une seule fois\n 2 files changed, 9 insertions(+)", False),
    ("swift test", "✔ Test run with 42 tests passed after 1.2 seconds.", False),
    ("swift test", "✘ Test run with 42 tests failed after 1.4 seconds with 3 issues.", True),
    ("git push -u origin remise",
     "To github.com:exemple/panier.git\n * [new branch]      remise -> remise", False),
]


def main():
    exchanges = int(sys.argv[1])
    # Windows' own encoding has no "✔", and its lines end otherwise.
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    file = sys.stdout
    start = time.time() - exchanges * 60
    number = 0

    def line(kind, content, when, **more):
        nonlocal number
        number += 1
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(when))
        return json.dumps({
            "type": kind, "uuid": f"o-{number}", "timestamp": stamp,
            "message": {"role": kind, "content": content}, **more}, ensure_ascii=False) + "\n"

    for index in range(exchanges):
        when = start + index * 60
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
        file.write(line("assistant", [{"type": "text", "text": ANSWER}], when + 20))


if __name__ == "__main__":
    main()
