#!/usr/bin/env python3
"""A local HTTPS server with a self-signed certificate, for the core's TLS tests: never a real host.

    mock_tls.py <cert.pem> <key.pem> [--port 7443]

Serves on 127.0.0.1 what upstream's Moonraker client checks in PrintHost::test (GET /server/info), and {} for anything
else. Signed by no public CA, so a verified client must refuse it unless it is given cert.pem as its CA file (a print
host's printhost_cafile). run-core-tests.sh makes the certificate fresh for each run (Scripts never commit it).
"""
import json, ssl, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CERT, KEY = sys.argv[1], sys.argv[2]
PORT = int(sys.argv[sys.argv.index("--port") + 1]) if "--port" in sys.argv else 7443

class H(BaseHTTPRequestHandler):
    def log_message(self, fmt, *a):
        sys.stderr.write("%s %s\n" % (self.command, self.path.split("?")[0]))
    def do_GET(self):
        body = {"result": {"klippy_state": "ready", "moonraker_version": "mock-tls"}} if self.path.startswith("/server/info") else {}
        raw = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(CERT, KEY)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
print(f"mock_tls on 127.0.0.1:{PORT}", flush=True)
srv.serve_forever()
