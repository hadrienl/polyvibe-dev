#!/usr/bin/env python3
"""Writes coloured lines up to a size, for the flood the interface proof's terminal reads (#503).

Usage: terminal-flood.py <bytes> <output file>
"""
import sys

size, path = int(sys.argv[1]), sys.argv[2]
written = 0
number = 0
with open(path, "wb") as output:
    while written < size:
        line = (
            b"\x1b[32m%08d\x1b[0m \x1b[1;34mlorem ipsum dolor sit amet\x1b[0m"
            b" consectetur adipiscing elit, sed do eiusmod tempor\n" % number
        )
        output.write(line)
        written += len(line)
        number += 1
