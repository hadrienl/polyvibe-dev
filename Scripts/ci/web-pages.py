"""The pages the web view's proof opens (#506), on two local ports: the site, and the other site
its sign-in window goes to and comes back from.

Usage: web-pages.py <port> <sign-in port>
"""

import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, other = int(sys.argv[1]), int(sys.argv[2])
site, provider = f"http://127.0.0.1:{port}", f"http://localhost:{other}"

MEDIA = """<h1>%(kind)s</h1><script>
navigator.mediaDevices.getUserMedia({%(kind)s: true})
  .then(s => { document.title = 'capture given: ' + s.getTracks().map(t => t.kind).join(); })
  .catch(e => { document.title = 'capture refused: ' + e.name; });
</script>"""

# What an agent's tools are called on (#507).
AGENT = """<h1>Tasks</h1><p>3 open</p>
<label for="task">New task</label><input id="task" type="text">
<label for="secret">Password</label><input id="secret" type="password">
<button id="save">Save</button> <span id="count">0</span>
<button id="delete" onclick="this.textContent = confirm('Sure?') ? 'Deleted' : 'Kept'">Delete</button>
<a id="new" href="/two" target="_blank">In a new tab</a><script>
const count = document.getElementById('count'), task = document.getElementById('task');
document.getElementById('save').onclick = () => {
  count.textContent = String(Number(count.textContent) + 1);
  console.error('saved ' + task.value);
};
console.log('ready');
setTimeout(() => { throw new Error('boom'); }, 0);</script>"""

PAGES = {
    "/agent": AGENT,
    "/one": "<h1>Page one</h1><p>The first page of the proof.</p>",
    "/two": "<h1>Page two</h1><p>The second page of the proof.</p>",
    # The way of « Sign in with… »: a window on the provider, sent back to this site, which tells
    # its opener and closes itself.
    "/sign-in": f"""<h1>Sign in</h1>
<button id="go" autofocus style="font-size:2em">Sign in with another site</button><script>
document.getElementById('go').onclick = () => window.open(
  '{provider}/authorize?back={site}/callback', 'sign-in', 'width=500,height=600');
addEventListener('message', e => {{
  if (e.origin === '{site}') document.title = 'sign-in signed-in ' + e.data;
}});</script>""",
    "/authorize": """<h1>The other site</h1><script>
setTimeout(() => {
  location.href = new URLSearchParams(location.search).get('back') + '?code=proof-code';
}, 1500);</script>""",
    "/callback": f"""<h1>Back</h1><script>
opener.postMessage(new URLSearchParams(location.search).get('code'), '{site}');
setTimeout(() => window.close(), 500);</script>""",
    "/media-audio": MEDIA % {"kind": "audio"},
    "/media-video": MEDIA % {"kind": "video"},
}


# Made before any request: nothing of a request is written in an answer.
ANSWERS = {
    path: f"<!doctype html><meta charset=utf-8><title>{path[1:]} page</title>{body}".encode()
    for path, body in PAGES.items()
}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        answer = ANSWERS.get(self.path.split("?")[0])
        self.send_response(404 if answer is None else 200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(answer or b"")


servers = [ThreadingHTTPServer(("127.0.0.1", p), Handler) for p in (port, other)]
threading.Thread(target=servers[1].serve_forever, daemon=True).start()
servers[0].serve_forever()
