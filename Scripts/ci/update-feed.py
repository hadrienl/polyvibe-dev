"""Writes the feed of one update in the current folder, for the proof of the updates (#515), as
Packages/ReleaseTools writes them for polyvibe.dev from the same item (its own tests hold its output).

Usage: update-feed.py <address of the archive's folder> < Polyvibe-….update.json
With nothing on its standard input, both feeds are empty.
"""

import json
import sys

address = sys.argv[1]
text = sys.stdin.buffer.read()
item = json.loads(text) if text.strip() else None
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
with open("appcast-linux.json", "w", encoding="utf-8") as file:
    json.dump({"items": linux}, file)
with open("appcast-windows.xml", "w", encoding="utf-8") as file:
    file.write(
        f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Polyvibe</title>{windows}
  </channel>
</rss>
"""
    )
