"""Groups the handles opened while traced and still open by type and by who opened them."""
import collections, pathlib, re, sys
at = pathlib.Path(sys.argv[1])
types = dict(l.split(" ", 1) for l in (at / "types.txt").read_text().splitlines() if " " in l)
text = (at / "htrace.txt").read_text(errors="replace")
entries = re.split(r"-{20,}", text)
print(len(text), "characters,", len(entries), "entries")
print("\n".join(text.splitlines()[:30]))
opened, seen, counts = {}, set(), collections.Counter()
for entry in entries:  # The newest first.
    m = re.search(r"Handle = 0x0*([0-9a-fA-F]+) - (\w+)", entry)
    if not m: continue
    handle, kind = m[1].lower(), m[2]
    counts[kind] += 1
    if handle in seen: continue
    seen.add(handle)
    if kind == "OPEN" and handle in types:
        opened[handle] = tuple(re.sub(r"^0x[0-9a-f`]+: ", "", l.strip()) for l in entry.splitlines() if re.match(r"\s*0x[0-9a-f`]+: ", l))
print(dict(counts), len(opened), "still open:", collections.Counter(types[h] for h in opened).most_common())
groups = collections.Counter((types[h], tuple(re.sub(r"\+0x[0-9a-f]+$", "", f) for f in stack)) for h, stack in opened.items())
for (kind, stack), count in groups.most_common(14):
    print(f"\n=== {count} x {kind}")
    for frame in stack: print("   ", frame[:200])
