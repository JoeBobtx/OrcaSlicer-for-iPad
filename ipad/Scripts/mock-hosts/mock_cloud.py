#!/usr/bin/env python3
"""A local mock of Orca Cloud for the core's cloud tests: never the real orcaslicer.com.

    mock_cloud.py <out-dir> [--port 7140]

One server on 127.0.0.1:<port> plays all three hosts (api, auth, cloud), as upstream OrcaCloudServiceAgent calls them:
  GoTrue  GET  /auth/v1/authorize?redirect_to&code_challenge&state  302 to redirect_to?code=..&state=.. (the provider)
          POST /auth/v1/token?grant_type=pkce {auth_code, code_verifier}   checks S256(verifier) == challenge
          POST /auth/v1/token?grant_type=refresh_token {refresh_token}     rotates; a reused token gets 400
          POST /auth/v1/logout
  API     GET  /api/v1/health
          GET  /api/v1/sync/pull[?cursor=N]       {upserts, deletes, next_cursor}
          POST /api/v1/sync/push                  create / update with the conflict codes -1, -2, -3 (HTTP 409)
          POST /api/v1/sync/force-push
          DELETE /api/v1/sync/delete?resource=profiles&id=..
          GET  /api/v1/subscriptions (ETag, 304), GET /api/v1/bundles/<id>, DELETE /api/v1/subscriptions/<id>
          POST /auth/v1/token?grant_type=password (the page's own email sign-in; any password but "wrong")
  Login   GET  /orcaslicer-login                  a page with the real page's host bridge (LOGIN_PAGE)
  Tests   GET  /__mock/state, POST /__mock/seed {clone, name} | {touch: id} | {bundle: {...}, from: id} | {auth_fail: bool}
          | {login_down: bool} (the login page answers 503) | {bad_body: bool} (every API call answers 500 with bytes that
          are not UTF-8; "bad_sent" counts them) | {slow: seconds} (every API call answers late), POST /__mock/reset
Access tokens live 60 s, so the agent refreshes (and rotates its refresh token) during a test.

Tripwire: the tests point https_proxy / http_proxy at this port with NO_PROXY=127.0.0.1,localhost. A proxied request
(CONNECT, or an absolute URL) would have left the machine: it is refused and counted in "leaks". The tests fail on any.
Every write (push, force push, delete, unsubscribe, logout) is appended to <out-dir>/cloud-writes.jsonl.
"""
import base64, hashlib, json, os, secrets, sys, threading, time, urllib.parse, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OUT = sys.argv[1] if len(sys.argv) > 1 else "build/mock-cloud"
PORT = int(sys.argv[sys.argv.index("--port") + 1]) if "--port" in sys.argv else 7140
USER = {"id": "mock-user-0001", "user_metadata": {"username": "mock_user", "display_name": "Mock User", "avatar_url": ""}}
LOCK = threading.RLock()

def fresh():
    return {"codes": {}, "access": set(), "refresh": set(), "used_refresh": set(), "profiles": {}, "tombstones": {},
            "subs": {}, "bundles": {}, "writes": [], "leaks": [], "refreshes": 0, "requests": 0, "clock": int(time.time())}
S = fresh()

def tick():   # seconds, as OrcaCloud sends them (the agent reads versions as 32-bit ints: milliseconds come out negative)
    S["clock"] = max(S["clock"] + 1, int(time.time()))
    return S["clock"]

def b64url(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

# The host bridge of the real sign-in page (cloud.orcaslicer.com/orcaslicer-login, read 2026-12-22): it is in a slicer
# when window.wx or webkit.messageHandlers.wx exists; 300 ms after its start it posts get_login_cmd {command, data: {}};
# it takes a window message {action: login_config, backend_url, apikey, pkce} from its own origin; the email form posts
# to <backend_url>/auth/v1/token?grant_type=password and hands the session over with user_login; a provider button posts
# thirdparty_login with the authorize URL, whose redirect_to is pkce.redirect_uri with orca_state=<pkce.state> added.
LOGIN_PAGE = """<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<style>body{font:17px -apple-system;margin:32px;color-scheme:light dark}button{font:inherit;padding:10px 16px;margin:8px 8px 8px 0}</style></head>
<body><h2>Mock sign-in page</h2><button id="email">Sign in with email</button><button id="github">GitHub</button><p id="status"></p>
<script>
var config = null, authorizeURL = '';
function inSlicer() { return !!(window.wx || (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.wx)); }
function send(command, data) {
  var m = JSON.stringify({command: command, data: data || {}});
  if (window.wx) { window.wx.postMessage(m); return true; }
  if (inSlicer()) { window.webkit.messageHandlers.wx.postMessage(m); return true; }
  return false;
}
function status(t) { document.getElementById('status').textContent = t; }
window.addEventListener('message', function (e) {
  if (e.source && e.source !== window) return;
  if (e.origin !== 'null' && e.origin !== window.location.origin) return;
  var d = e.data;
  if (typeof d === 'string') { try { d = JSON.parse(d); } catch (x) { return; } }
  if (!d || d.action !== 'login_config' || !d.backend_url || !d.pkce || d.pkce.code_challenge_method !== 'S256' || !d.pkce.state) return;
  config = d; status('ready');
});
if (inSlicer()) setTimeout(function () { send('get_login_cmd'); }, 300);
document.getElementById('email').onclick = function () {
  if (!config) { status('Configuration not loaded. Please try again.'); return; }
  fetch(config.backend_url + '/auth/v1/token?grant_type=password', {method: 'POST',
    headers: {'Content-Type': 'application/json', apikey: config.apikey || ''}, body: JSON.stringify({email: 'mock@example.com', password: 'mock'})})
    .then(function (r) { return r.json(); }).then(function (s) {
      var u = s.user, m = u.user_metadata;
      status(send('user_login', {token: s.access_token, refresh_token: s.refresh_token, user_id: u.id, username: m.username,
        name: m.display_name, nickname: m.display_name, avatar: m.avatar_url, state: config.pkce.state}) ? 'Signed in successfully' : 'bridge failed');
    }).catch(function (x) { status(String(x)); });
};
document.getElementById('github').onclick = function () {
  if (!config) { status('Configuration not loaded. Please try again.'); return; }
  var back = new URL(config.pkce.redirect_uri); back.searchParams.set('orca_state', config.pkce.state);
  var u = new URL('/auth/v1/authorize', config.backend_url);
  u.searchParams.append('provider', 'github');
  u.searchParams.append('code_challenge', config.pkce.code_challenge);
  u.searchParams.append('code_challenge_method', 'S256');
  u.searchParams.append('redirect_to', back.toString());
  authorizeURL = u.toString();
  status(send('thirdparty_login', {url: authorizeURL}) ? 'Browser opened.' : 'Failed to open secure sign-in.');
};
</script></body></html>"""

def jwt(exp):
    head = b64url(json.dumps({"alg": "none", "typ": "JWT"}).encode())
    body = b64url(json.dumps({"sub": USER["id"], "exp": exp}).encode())
    return f"{head}.{body}.mock"

def session():
    access, refresh = jwt(int(time.time()) + 60), secrets.token_urlsafe(24)
    S["access"].add(access); S["refresh"].add(refresh)
    return {"access_token": access, "token_type": "bearer", "expires_in": 60, "refresh_token": refresh, "user": USER}

def write(kind, **kw):
    entry = {"kind": kind, "t": time.time(), **kw}
    S["writes"].append(entry)
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "cloud-writes.jsonl"), "a") as f:
        f.write(json.dumps(entry) + "\n")

def summary(p):
    return {"id": p["id"], "name": p["name"], "updated_time": p["updated_time"]}

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *a):   # method and path only: no tokens or bodies
        sys.stderr.write("%s %s\n" % (self.command, self.path.split("?")[0]))

    def send(self, code, obj=None, headers=None):
        body = b"" if obj is None else (obj if isinstance(obj, bytes) else json.dumps(obj).encode())
        self.send_response(code)
        for k, v in (headers or {}).items(): self.send_header(k, v)
        if obj is not None and "Content-Type" not in (headers or {}): self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body: self.wfile.write(body)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try: return json.loads(raw or b"{}")
        except ValueError: return {}

    def leak(self):
        # a proxied request: an absolute URL or CONNECT. Record the host only, refuse it.
        host = self.path.split("/")[2] if self.command != "CONNECT" else self.path
        with LOCK: S["leaks"].append({"method": self.command, "host": host.split(":")[0]})
        self.send(403, {"error": "mock_cloud: request would have left the machine"})

    def authed(self):
        auth = self.headers.get("Authorization", "")
        return auth.startswith("Bearer ") and auth[7:] in S["access"]

    def route(self):
        with LOCK: S["requests"] += 1
        # a proxy request has an absolute target ("GET http://host/..."); a query may carry a URL, so only the start counts
        if self.command == "CONNECT" or self.path.lower().startswith(("http://", "https://")): return self.leak()
        u = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        p, m = u.path, self.command
        if p.startswith("/api/") and S.get("slow"): time.sleep(S["slow"])   # outside the lock: the test control still answers
        with LOCK:
            # ---- test control
            if p == "/__mock/state":
                return self.send(200, {"profiles": {k: summary(v) for k, v in S["profiles"].items()}, "tombstones": S["tombstones"],
                                       "subscriptions": S["subs"], "writes": S["writes"], "leaks": S["leaks"],
                                       "refreshes": S["refreshes"], "requests": S["requests"],
                                       "sessions": len(S["access"]), "bad_sent": S.get("bad_sent", 0)})
            if p == "/__mock/reset" and m == "POST":
                S.clear(); S.update(fresh()); return self.send(200, {})
            if p == "/__mock/seed" and m == "POST":
                b = self.body()
                if "clone" in b:   # a cloud preset made from another one under a new name (as if saved on the desktop)
                    src = S["profiles"].get(b["clone"])
                    if not src: return self.send(404, {"error": "no such profile"})
                    pid = b.get("id") or str(uuid.uuid4())   # cloud ids are UUIDs (the agent skips a delete of anything else)
                    content = dict(src["content"], name=b["name"])
                    content.pop("setting_id", None)
                    S["profiles"][pid] = {"id": pid, "name": b["name"], "content": content, "updated_time": tick(), "created_time": S["clock"]}
                    return self.send(200, {"id": pid})
                if "touch" in b:   # a newer cloud version (as if edited on the desktop): the next update conflicts (-1)
                    pr = S["profiles"].get(b["touch"])
                    if not pr: return self.send(404, {"error": "no such profile"})
                    pr["updated_time"] = tick(); pr["content"] = dict(pr["content"], **b.get("set", {}))
                    return self.send(200, summary(pr))
                if "remove" in b:  # deleted in the cloud (as if from the desktop): the next update conflicts (-3)
                    if not S["profiles"].pop(b["remove"], None): return self.send(404, {"error": "no such profile"})
                    S["tombstones"][b["remove"]] = tick(); return self.send(200, {})
                if "login_down" in b: S["login_down"] = bool(b["login_down"]); return self.send(200, {})
                if "bad_body" in b: S["bad_body"] = bool(b["bad_body"]); return self.send(200, {})
                if "slow" in b: S["slow"] = float(b["slow"]); return self.send(200, {})
                if "auth_fail" in b:   # an expired login: every API call 401, every refresh rejected
                    S["auth_fail"] = bool(b["auth_fail"]); return self.send(200, {})
                if "bundle" in b:  # a shared bundle with one preset made from a profile, and a subscription to it
                    bd = b["bundle"]; src = S["profiles"].get(b.get("from"))
                    if not src: return self.send(404, {"error": "no such profile"})
                    content = dict(src["content"], name=bd["preset"]); content.pop("setting_id", None)
                    S["bundles"][bd["id"]] = {"id": bd["id"], "name": bd["name"], "version": bd.get("version", "1.0.0"),
                                              "description": "mock bundle", "author": "mock", "updated_time": tick(),
                                              "shared_profiles": [{"id": "bp-" + secrets.token_hex(6), "name": bd["preset"],
                                                                   "content": content, "updated_time": S["clock"]}]}
                    S["subs"][bd["id"]] = bd.get("version", "1.0.0")
                    return self.send(200, {"id": bd["id"]})
                return self.send(400, {"error": "unknown seed"})

            # ---- the login page placeholder
            if p == "/orcaslicer-login":
                if S.get("login_down"): return self.send(503, {"error": "mock_cloud: the login page is down"})
                return self.send(200, LOGIN_PAGE.encode(), {"Content-Type": "text/html; charset=utf-8"})

            # ---- GoTrue
            if p == "/auth/v1/authorize":
                code = secrets.token_urlsafe(16)
                S["codes"][code] = q.get("code_challenge", "")
                sep = "&" if "?" in q.get("redirect_to", "") else "?"
                loc = q.get("redirect_to", "") + sep + urllib.parse.urlencode({"code": code, "state": q.get("state", "")})
                return self.send(302, b"", {"Location": loc})
            if p == "/auth/v1/token" and m == "POST":
                b = self.body(); grant = q.get("grant_type")
                if grant == "pkce":
                    challenge = S["codes"].pop(b.get("auth_code", ""), None)
                    verifier = b.get("code_verifier", "")
                    if challenge is None or b64url(hashlib.sha256(verifier.encode()).digest()) != challenge:
                        return self.send(400, {"error_code": "bad_code_verifier"})
                    return self.send(200, session())
                if grant == "refresh_token":
                    if S.get("auth_fail"): return self.send(400, {"error_code": "refresh_token_not_found"})
                    tok = b.get("refresh_token", "")
                    if tok in S["used_refresh"]: return self.send(400, {"error_code": "refresh_token_already_used"})
                    if tok not in S["refresh"]: return self.send(400, {"error_code": "refresh_token_not_found"})
                    S["refresh"].discard(tok); S["used_refresh"].add(tok); S["refreshes"] += 1
                    return self.send(200, session())
                if grant == "password":
                    if b.get("password") == "wrong": return self.send(400, {"error_code": "invalid_credentials"})
                    return self.send(200, session())
                return self.send(400, {"error_code": "unsupported_grant_type"})
            if p == "/auth/v1/logout" and m == "POST":
                write("logout"); S["access"].clear(); S["refresh"].clear()
                return self.send(204)

            # ---- API (a valid access token needed, except the health check)
            if p == "/api/v1/health": return self.send(200, {"status": "ok"})
            if not p.startswith("/api/"): return self.send(404, {"error": "not found"})
            if S.get("bad_body"):   # a proxy's error page in another encoding
                S["bad_sent"] = S.get("bad_sent", 0) + 1
                return self.send(500, b"<html>Erreur \xe9\xff\xfe</html>", {"Content-Type": "text/html"})
            if not self.authed() or S.get("auth_fail"): return self.send(401, {"error": "unauthorized"})
            if p == "/api/v1/sync/pull":
                cursor = int(q.get("cursor", 0) or 0)
                ups = [dict(summary(v), created_time=v.get("created_time", v["updated_time"]), content=v["content"])
                       for v in S["profiles"].values() if v["updated_time"] > cursor]
                dels = [k for k, t in S["tombstones"].items() if t > cursor]
                return self.send(200, {"upserts": ups, "deletes": dels, "next_cursor": S["clock"]})
            if p in ("/api/v1/sync/push", "/api/v1/sync/force-push") and m == "POST":
                b = self.body(); pid, name = b.get("id", ""), b.get("name", "")
                force, orig = p.endswith("force-push"), b.get("original_updated_time")
                cur = S["profiles"].get(pid)
                if not force:
                    if pid in S["tombstones"]: return self.send(409, {"code": -3, "server_profile": None})
                    if orig in (None, "") and cur: return self.send(409, {"code": -2, "server_profile": summary(cur)})
                    if orig not in (None, "") and cur and str(cur["updated_time"]) != str(orig):
                        return self.send(409, {"code": -1, "server_profile": summary(cur)})
                S["tombstones"].pop(pid, None)
                S["profiles"][pid] = {"id": pid, "name": name, "content": b.get("content", {}), "updated_time": tick(),
                                      "created_time": cur.get("created_time", S["clock"]) if cur else S["clock"]}
                write("force_push" if force else ("update" if cur else "create"), id=pid, name=name)
                return self.send(200, {"id": pid, "updated_time": S["clock"]})
            if p == "/api/v1/sync/delete" and m == "DELETE":
                pid = q.get("id", "")
                if pid not in S["profiles"]: return self.send(404, {"status": "failed"})
                name = S["profiles"].pop(pid)["name"]; S["tombstones"][pid] = tick()
                write("delete", id=pid, name=name)
                return self.send(200, {"status": "ok"})
            if p == "/api/v1/subscriptions" and m == "GET":
                data = {"data": [{"id": k, "version": v} for k, v in sorted(S["subs"].items())], "not_found": [], "unauthorised": []}
                raw = json.dumps(data).encode(); etag = 'W/"%s"' % hashlib.sha1(raw).hexdigest()
                if self.headers.get("If-None-Match") == etag: return self.send(304, None, {"ETag": etag})
                return self.send(200, raw, {"ETag": etag})
            if p.startswith("/api/v1/subscriptions/") and m == "DELETE":
                bid = p.rsplit("/", 1)[1]; S["subs"].pop(bid, None); write("unsubscribe", id=bid)
                return self.send(200, {"status": "ok"})
            if p.startswith("/api/v1/bundles/") and m == "GET":
                bd = S["bundles"].get(p.rsplit("/", 1)[1])
                return self.send(200, bd) if bd else self.send(404, {"error": "not found"})
            return self.send(404, {"error": "not found"})

    do_GET = do_POST = do_PUT = do_DELETE = do_CONNECT = route

if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    open(os.path.join(OUT, "cloud-writes.jsonl"), "w").close()
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    print(f"mock_cloud on 127.0.0.1:{PORT}", flush=True)
    srv.serve_forever()
