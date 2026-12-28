"""The conversation the overview is tried on (#903): a transcript of Claude Code's shape, in French,
which the mock agent reads as its own, with what the overview marks — commits, tests that pass and
fail, a push, messages.

Usage: overview_conversation.py <exchanges>, written to the standard output
       overview_conversation.py more <answers>, those that arrive after (#913)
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
# The last answer: a command the user is given to run (#548).
TO_RUN = ANSWER + "\n\nPour vérifier toi-même :\n\n```\n! echo bonjour\n```"
COMMANDS = [
    ("git commit -am 'Arrondir le total une seule fois'",
     "[remise 1a2b3c4] Arrondir le total une seule fois\n 2 files changed, 9 insertions(+)", False),
    ("swift test", "✔ Test run with 42 tests passed after 1.2 seconds.", False),
    ("swift test", "✘ Test run with 42 tests failed after 1.4 seconds with 3 issues.", True),
    ("git push -u origin remise",
     "To github.com:exemple/panier.git\n * [new branch]      remise -> remise", False),
]


def main():
    arriving = sys.argv[1] == "more"
    exchanges = int(sys.argv[2 if arriving else 1])
    # Windows' own encoding has no "✔", and its lines end otherwise.
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    file = sys.stdout
    number = 100000 if arriving else 0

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
