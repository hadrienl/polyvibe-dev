"""Lab #905: where each minidump of a folder stopped: module, code, offset, and whether on the first thread."""
import collections, pathlib, struct, sys
seen = collections.Counter()
for path in sorted(pathlib.Path(sys.argv[1]).glob("*.dmp")):
    try:
        data = path.read_bytes()
        signature, _, count, directory = struct.unpack_from("<4sIII", data, 0)
        assert signature == b"MDMP"
        streams = {}
        for index in range(count):
            kind, size, offset = struct.unpack_from("<III", data, directory + 12 * index)
            streams[kind] = offset
        at = streams[6]
        thread, = struct.unpack_from("<I", data, at)
        code, _, _, address = struct.unpack_from("<IIQQ", data, at + 8)
        threads = streams[3]
        first, = struct.unpack_from("<I", data, threads + 4)
        modules, where = streams[4], hex(address)
        for index in range(struct.unpack_from("<I", data, modules)[0]):
            base, size, _, _, name = struct.unpack_from("<QIIII", data, modules + 4 + 108 * index)
            if base <= address < base + size:
                length, = struct.unpack_from("<I", data, name)
                where = data[name + 4:name + 4 + length].decode("utf-16-le").split("\\")[-1] + f"+{address - base:#x}"
        seen[f"{where} {code:#x} {'main thread' if thread == first else 'another thread'}"] += 1
    except Exception as error:
        seen[f"unreadable: {type(error).__name__}"] += 1
for where, count in seen.most_common():
    print(f"DUMP {count} x {where}")
print(f"DUMPS {sum(seen.values())}")
