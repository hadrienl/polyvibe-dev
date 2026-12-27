"""Lab #905: the stacks of the handles left open, the most frequent first."""
import collections, re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
stacks = collections.Counter()
for block in re.split(r"-{10,}", text):
    if "Handle = " not in block or "OPEN" not in block: continue
    frames = re.findall(r"^\s*(?:0x)?[0-9a-fA-F`]{8,}:?\s+(\S+!.*|\S+\+0x[0-9a-fA-F]+.*)$", block, re.M)
    stacks[tuple(f.strip() for f in frames)] += 1
print("handles left open:", sum(stacks.values()), "in", len(stacks), "stacks")
for stack, count in stacks.most_common(12):
    print(f"--- {count}")
    print("\n".join(stack[:40]))
if not stacks: print(text[-6000:])
