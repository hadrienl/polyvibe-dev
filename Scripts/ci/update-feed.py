"""Writes the feed of one update, for the proof of the updates (#515), as Packages/ReleaseTools writes
them for polyvibe.dev from the same item (its own tests hold its output).

Usage: update-feed.py <folder> <address of the archive's folder> [<Polyvibe-….update.json>]
Without an item, both feeds are empty.
"""

import json
import pathlib
import sys

folder, address = pathlib.Path(sys.argv[1]), sys.argv[2]
item = json.loads(pathlib.Path(sys.argv[3]).read_text("utf-8")) if len(sys.argv) > 3 else None
linux, windows = [], ""
if item:
    archive = f"{address}/{item['archive']}"
    keys = ("version", "build", "hostProtocol", "length", "sha256", "edSignature")
    linux = [{key: item[key] for key in keys} | {"archive": archive, "notes": "What is new."}]
    windows = f"""
    <item>
      <title>Polyvibe {item['version']}</title>
      <sparkle:version>{item['build']}</sparkle:version>
      <sparkle:shortVersionString>{item['version']}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>10.0.17763</sparkle:minimumSystemVersion>
      <description><![CDATA[<p>What is new.</p>]]></description>
      <enclosure url="{archive}" length="{item['length']}" type="application/octet-stream" sparkle:os="windows-x64" sparkle:edSignature="{item['edSignature']}"/>
    </item>"""
(folder / "appcast-linux.json").write_text(json.dumps({"items": linux}), encoding="utf-8")
(folder / "appcast-windows.xml").write_text(
    f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Polyvibe</title>{windows}
  </channel>
</rss>
""",
    encoding="utf-8",
)
