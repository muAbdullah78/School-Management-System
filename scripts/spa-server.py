#!/usr/bin/env python3
"""Serve a built SPA with a history fallback, for local verification only.

    python3 scripts/spa-server.py web/dist 8801

Cloudflare Workers Static Assets serves index.html for an unknown path, which
is what makes client-side routes like /login work on a hard refresh. Python's
own http.server returns 404 instead, so without this a browser check of /login
tests a 404 page rather than the app. Used by scripts/check-cold-start.mjs.
"""
import http.server, os, socketserver, sys
os.chdir(sys.argv[1])
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        # ALWAYS THE FILE, NEVER "304 NOT MODIFIED". Python decides that from
        # the file's time to the second, so a file replaced within the second
        # it was last served was "not modified", and Chrome, told so, kept the
        # old one. The tests replace sw.js that quickly to stage a deploy, and
        # the browser then never saw it: check-blank-page.mjs failed its
        # upgrade check on some runs only. Cloudflare compares content, so a
        # changed file is always sent there.
        if 'If-Modified-Since' in self.headers:
            del self.headers['If-Modified-Since']
        p = self.translate_path(self.path)
        if not os.path.exists(p) or os.path.isdir(p):
            self.path = '/index.html'      # SPA fallback, like Workers
        return super().do_GET()
    def log_message(self, *a): pass
# THREADED, because a browser is not polite to a server that answers one
# connection at a time. Chrome opens connections it may never use, and a
# single-threaded server waits on such a connection for a request that never
# comes while every real request queues behind it. The service worker's install,
# which fetches four files at a time, hung check-blank-page.mjs that way.
class Server(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True
Server(('127.0.0.1', int(sys.argv[2])), H).serve_forever()
