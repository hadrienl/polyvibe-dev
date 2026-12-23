"""Serves the current folder on this machine alone, for the proof of the updates (#515), telling who
asks to keep nothing: Windows would answer the second look at the feed from its cache.

Usage: update-server.py <port>
"""

import http.server
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
