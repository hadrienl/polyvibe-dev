#!/usr/bin/env python3
"""Writes coloured lines up to a size on its output, for the flood the interface proof's terminal
reads (#503).

Usage: terminal-flood.py <bytes> > <file>
"""
import sys

size = int(sys.argv[1])
written = 0
number = 0
output = sys.stdout.buffer
while written < size:
    line = (
        f"\x1b[32m{number:08d}\x1b[0m \x1b[1;34mlorem ipsum dolor sit amet\x1b[0m"
        " consectetur adipiscing elit, sed do eiusmod tempor\n"
    ).encode()
    output.write(line)
    written += len(line)
    number += 1
