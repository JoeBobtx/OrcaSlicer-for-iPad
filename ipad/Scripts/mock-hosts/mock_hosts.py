#!/usr/bin/env python3
"""Local mock print hosts for the core's host tests: never a real printer.

    mock_hosts.py <out-dir> [--base-port 7125]

Serves, on 127.0.0.1 (the iPad Simulator reaches the Mac's localhost):
  Moonraker  base+0  GET /server/info, /server/files/roots (config, logs, gcodes), /printer/objects/query; POST /server/files/upload, /printer/print/start
  OctoPrint  base+1  GET /api/version, /api/job; POST /api/files/local
  PrusaLink  base+2  GET /api/version, /api/v1/storage; PUT /api/v1/files/<storage>/<name>; POST /api/files/local; OPTIONS
  Duet (RRF) base+3  GET /rr_connect, /rr_disconnect, /rr_gcode, /rr_model; POST /rr_upload; GET /machine/status -> 404
  Repetier   base+4  GET /printer/info, /printer/list; GET|POST /printer/api/<slug>?a=listModelGroups; POST /printer/model|job/<slug>
  AstroBox   base+5  GET /api/version; POST /api/files/local
  ESP3D      base+6  GET /command?plain=<gcode>; POST /upload_serial (8.3 names)
  FlashAir   base+7  GET /command.cgi?op=118 ("1"), /upload.cgi?WRITEPROTECT|UPDIR ("SUCCESS"); POST /upload.cgi
  UltiMaker  base+8  POST /api/v1/auth/request (the "Generate API Key" button: {"id", "key"}; the form's fields listed by
                     GET /mock/auth); GET /api/v1/system/variant ("Ultimaker S5")
  CrealityK  base+9  GET /info ({"model": "F008", "mac": ...}: a K2 Plus, for the CrealityPrint Browse scan's probe);
                     its websocket (below) then answers nothing: "did not report any filament slots"
  CrealityCfs   base+10  GET /info (F008); the websocket then lists the CFS slots (CREALITY_BOXES: Ext PLA, box 1 ABS/ASA,
                         box 2 inactive)
  CrealityNoCfs base+11  GET /info (F008); the websocket then reports {"cfsConnect": 0}: "no CFS connected"
  MKS        base+12 POST /upload?X-Filename=<name> ({"err": 0}); its connection test and "start print" are G-code lines on a
                     plain socket at port 8080 (fixed: MKS::m_console_port), each answered "ok" and listed by GET /mock/console
  FilamentSystem base+13 a Moonraker printer whose filament system GET /mock/system?kind=<kind> chooses, for the filament sync
                     (MoonrakerPrinterAgent.cpp, SnapmakerPrinterAgent.cpp, QidiPrinterAgent.cpp, CrealityCfs.cpp):
                     lanes (the lane_data database), happyhare (mmu), box (a Creality CFS through Klipper), snapmaker, qidi,
                     empty (lanes without filament), none (no filament system), down (every answer is 500)
  Redirect   base+14 every GET answers 302 to the OctoPrint mock, under the host name GET /mock/to?host=<name> chose last:
                     127.0.0.1 (the same host), localhost (another name, the same address) or printer.example (another
                     host, which must never get the key). GET /mock/keys on the OctoPrint mock lists the keys it got.
  Creality websocket 9999  (fixed: upstream's CrealityPrint::ws_settings.port) answers the slot query
                     {"method": "get", "params": {"boxsInfo": 1}} as the last /info probe above chose
  Flashforge 8898    POST /detail (an IFS with 4 slots: 1 PLA, 2 PETG, 3 empty, 4 PLA), POST /uploadGcode (code 0); the
                     port is fixed because upstream's local API always uses it (Flashforge::make_http_url)
Every upload is saved to <out-dir>/<host>/<name> and listed by GET /mock/uploads on each port (JSON).
The answers follow what upstream's clients check (Utils/Moonraker.cpp, OctoPrint.cpp, Duet.cpp, Repetier.cpp, AstroBox.cpp,
ESP3D.cpp, FlashAir.cpp, UltiMaker.cpp), nothing more.
"""
import base64, email, hashlib, json, os, socketserver, struct, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OUT = sys.argv[1] if len(sys.argv) > 1 else "build/mock-hosts"
BASE = int(sys.argv[sys.argv.index("--base-port") + 1]) if "--base-port" in sys.argv else 7125
UPLOADS = {}          # host -> [{"name", "bytes", "print", "time"}]
STATE = {}            # host -> "idle" | "printing"

PAGE_KEY = {}         # host -> the X-API-Key of the web page's last own request (GET /mock/key)

# The printer's web page (the Device tab): shows the API key its own requests carry, a link that opens a new window,
# a text field (is the page kept?) and what window.postMessage brought (ElegooLink's answers).
PAGE = """<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Mock printer</title></head><body style="font: 18px sans-serif; margin: 24px">
<h1>Mock printer: %s</h1><p>API key: <b id="key">...</b></p>
<p><a id="out" href="https://example.com/help" target="_blank">Help</a></p>
<p><input id="note" placeholder="Note"></p><pre id="got"></pre>
<script>window.got = [];
window.addEventListener('message', function (e) { window.got.push(e.data);
  document.getElementById('got').textContent = window.got.map(function (m) { return typeof m === 'string' ? m : JSON.stringify(m); }).join('\\n'); });
fetch('/mock/key').then(function (r) { return r.json(); }).then(function (j) { document.getElementById('key').textContent = j.key || 'none'; });
</script></body></html>"""

def save(host, name, data, start):
    d = os.path.join(OUT, host); os.makedirs(d, exist_ok=True)
    full = name
    name = os.path.basename(name) or "upload.gcode"
    open(os.path.join(d, name), "wb").write(data)
    UPLOADS.setdefault(host, []).append({"name": name, "path": full, "bytes": len(data), "print": bool(start), "time": time.time(),
                                         "head": data[:600].decode("latin-1")})
    if start: STATE[host] = "printing"
    return name

def multipart(handler, body):
    msg = email.message_from_bytes(b"Content-Type: " + handler.headers["Content-Type"].encode() + b"\r\n\r\n" + body)
    fields, files = {}, {}
    for part in msg.walk():
        if part.is_multipart(): continue
        name = part.get_param("name", header="content-disposition")
        if part.get_filename(): files[name] = (part.get_filename(), part.get_payload(decode=True))
        elif name: fields[name] = (part.get_payload(decode=True) or b"").decode(errors="replace").removesuffix("\r\n")
    return fields, files

class Mock(BaseHTTPRequestHandler):
    host = "?"
    def log_message(self, *a): pass
    def reply(self, code=200, obj=None, headers=None):
        data = json.dumps(obj if obj is not None else {}).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(data)
    def text(self, code, body):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain"); self.send_header("Content-Length", str(len(data)))
        self.end_headers(); self.wfile.write(data)
    def html(self, body):
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8"); self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers(); self.wfile.write(data)
    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""
    def path_query(self):
        u = urllib.parse.urlparse(self.path); return u.path, urllib.parse.parse_qs(u.query)
    def do_GET(self):
        p, q = self.path_query()
        if p == "/mock/uploads": return self.reply(200, {"uploads": UPLOADS.get(self.host, []), "state": STATE.get(self.host, "idle")})
        if p == "/mock/key":
            PAGE_KEY[self.host] = self.headers.get("X-API-Key", ""); return self.reply(200, {"key": PAGE_KEY[self.host]})
        if p in ("/", "/ui") and "text/html" in (self.headers.get("Accept") or ""): return self.html(PAGE % self.host)
        self.get(p, q)
    def do_POST(self): p, q = self.path_query(); self.post(p, q, self.body())
    def do_PUT(self): p, q = self.path_query(); self.put(p, q, self.body())
    def do_OPTIONS(self): self.reply(200, {}, {"Allow": "GET, PUT, POST, OPTIONS"})
    def get(self, p, q): self.reply(404, {"error": "not found"})
    def post(self, p, q, b): self.reply(404, {"error": "not found"})
    def put(self, p, q, b): self.reply(404, {"error": "not found"})

class Moonraker(Mock):
    host = "moonraker"
    def get(self, p, q):
        if p == "/server/info": return self.reply(200, {"result": {"klippy_state": "ready", "moonraker_version": "mock"}})
        if p == "/server/files/roots":   # a real printer's order: config is writable and comes before gcodes
            return self.reply(200, {"result": [{"name": n, "path": "/home/mock/printer_data/" + n, "permissions": w}
                                               for n, w in (("config", "rw"), ("logs", "r"), ("gcodes", "rw"))]})
        if p == "/printer/objects/query":
            st = STATE.get(self.host, "idle")
            return self.reply(200, {"result": {"status": {"print_stats": {"state": "printing" if st == "printing" else "standby"},
                                                          "display_status": {"progress": 0.0}}}})
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/server/files/upload":
            f, files = multipart(self, b)
            name, data = files.get("file", ("upload.gcode", b""))
            root = f.get("root", "gcodes"); start = f.get("print") == "true" and root == "gcodes"   # only gcodes prints
            name = save(self.host, "/".join(x for x in (f.get("path", "").strip("/"), name) if x), data, start)
            UPLOADS[self.host][-1]["root"] = root
            return self.reply(201, {"item": {"path": name, "root": root}, "action": "create_file", "print_started": start})
        if p == "/printer/print/start":
            STATE[self.host] = "printing"; return self.reply(200, {"result": "ok"})
        super().post(p, q, b)

class OctoPrint(Mock):
    host = "octoprint"; text = "OctoPrint 1.10.0"; keys = []
    def get(self, p, q):
        if p == "/mock/keys": return self.reply(200, {"keys": OctoPrint.keys})
        if p == "/api/version": OctoPrint.keys.append(self.headers.get("X-Api-Key", ""))
        if p == "/api/version": return self.reply(200, {"api": "0.1", "server": "1.10.0", "text": self.text})
        if p == "/api/job": return self.reply(200, {"state": "Printing" if STATE.get(self.host) == "printing" else "Operational", "progress": {"completion": 0}})
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/api/files/local":
            f, files = multipart(self, b)
            name, data = files.get("file", ("upload.gcode", b""))
            name = save(self.host, "/".join(x for x in (f.get("path", "").strip("/"), name) if x), data, f.get("print") == "true")
            return self.reply(201, {"done": True, "files": {"local": {"name": name, "origin": "local"}}})
        super().post(p, q, b)

class Redirect(Mock):
    host = "redirect"; to = "127.0.0.1"
    def get(self, p, q):
        if p == "/mock/to":
            Redirect.to = q.get("host", ["127.0.0.1"])[0]; OctoPrint.keys = []
            return self.reply(200, {"to": Redirect.to})
        self.reply(302, {}, {"Location": f"http://{Redirect.to}:{BASE + 1}{p}"})

class PrusaLink(OctoPrint):
    host = "prusalink"; text = "PrusaLink"
    def get(self, p, q):
        if p == "/api/version": return self.reply(200, {"api": "2.0.0", "server": "2.1.2", "text": self.text, "capabilities": {"upload-by-put": True}})
        if p == "/api/v1/storage": return self.reply(200, {"storage_list": [{"path": "/usb", "name": "usb", "type": "USB", "read_only": False, "available": True},
                                                                                     {"path": "/sdcard", "name": "sdcard", "type": "SDCARD", "read_only": False, "available": True}]})
        super().get(p, q)
    def put(self, p, q, b):
        if p.startswith("/api/v1/files/"):
            save(self.host, urllib.parse.unquote(p[len("/api/v1/files/"):]), b, self.headers.get("Print-After-Upload", "?0") == "?1")
            return self.reply(201, {})
        super().put(p, q, b)

class Duet(Mock):
    host = "duet"
    def get(self, p, q):
        if p == "/rr_connect": return self.reply(200, {"err": 0, "sessionTimeout": 8000, "boardType": "mock"})
        if p == "/rr_disconnect": return self.reply(200, {"err": 0})
        if p == "/rr_gcode": STATE[self.host] = "printing"; return self.reply(200, {"buff": 255})
        if p == "/rr_model": return self.reply(200, {"key": "", "flags": "", "result": {"status": "processing" if STATE.get(self.host) == "printing" else "idle"}})
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/rr_upload":
            save(self.host, (q.get("name", ["upload.gcode"])[0]).split("/")[-1], b, False); return self.reply(200, {"err": 0})
        super().post(p, q, b)

class Repetier(Mock):
    host = "repetier"; slug = "mock"
    def get(self, p, q):
        if p == "/printer/info": return self.reply(200, {"name": "Repetier-Server mock", "software": "Repetier-Server", "version": "1.4.0"})
        if p == "/printer/list": return self.reply(200, {"data": [{"slug": self.slug, "name": "Mock", "online": 1}]})
        if p == "/printer/api/" + self.slug: return self.reply(200, {"groupNames": ["#", "mock group"]})
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/printer/api/" + self.slug: return self.reply(200, {"groupNames": ["#", "mock group"]})
        if p in ("/printer/model/" + self.slug, "/printer/job/" + self.slug):
            f, files = multipart(self, b)
            name, data = files.get("filename", ("upload.gcode", b""))
            save(self.host, f.get("name") or name, data, p.startswith("/printer/job/"))
            UPLOADS[self.host][-1]["group"] = f.get("group", "")
            return self.reply(200, {})
        super().post(p, q, b)

class AstroBox(Mock):
    host = "astrobox"
    def get(self, p, q):
        if p == "/api/version": return self.reply(200, {"api": "0.1", "server": "1.0.0", "text": "AstroBox 1.0.0"})
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/api/files/local":
            f, files = multipart(self, b)
            name, data = files.get("file", ("upload.gcode", b""))
            save(self.host, name, data, f.get("print") == "true")
            return self.reply(201, {"done": True})
        super().post(p, q, b)

class ESP3D(Mock):
    host = "esp3d"
    def get(self, p, q):
        if p == "/command":
            if q.get("plain", [""])[0] == "M24": STATE[self.host] = "printing"
            return self.text(200, "ok")
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/upload_serial":
            f, files = multipart(self, b)
            name, data = files.get("file", ("upload.gco", b""))
            save(self.host, name, data, False)
            return self.text(200, "ok")
        super().post(p, q, b)

class FlashAir(Mock):
    host = "flashair"
    def get(self, p, q):
        if p == "/command.cgi" and q.get("op") == ["118"]: return self.text(200, "1")
        if p == "/upload.cgi" and ("WRITEPROTECT" in q or "UPDIR" in q): return self.text(200, "SUCCESS")
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/upload.cgi":
            f, files = multipart(self, b)
            name, data = files.get("file", ("upload.gcode", b""))
            save(self.host, name, data, False)
            return self.text(200, "<html><body>SUCCESS</body></html>")
        super().post(p, q, b)

AUTH = []            # UltiMaker auth requests: the form fields of each

class UltiMaker(Mock):
    host = "ultimaker"
    def get(self, p, q):
        if p == "/api/v1/system/variant": return self.reply(200, "Ultimaker S5")
        if p == "/mock/auth": return self.reply(200, AUTH)
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/api/v1/auth/request":
            f, files = multipart(self, b)
            AUTH.append(f)
            return self.reply(200, {"id": "mock-ultimaker-id", "key": "mock-ultimaker-key"})
        super().post(p, q, b)

class CrealityK(Mock):
    host = "crealityk"
    ws_mode = "none"
    def get(self, p, q):
        if p == "/info":
            WS_MODE[0] = self.ws_mode
            return self.reply(200, {"model": "F008", "mac": "00:00:5E:00:53:01"})   # RFC 7042 documentation MAC
        super().get(p, q)

class CrealityCfs(CrealityK): host = "crealitycfs"; ws_mode = "slots"
class CrealityNoCfs(CrealityK): host = "crealitynocfs"; ws_mode = "nocfs"

SYSTEM = ["none"]
SYSTEM_STATUS = {
    "happyhare": {"mmu": {"num_gates": 3, "gate_status": [1, 0, 2], "gate_material": ["PLA", "ABS", "PETG"],
                          "gate_color": ["ff0000", "00ff00", "0000ff"], "gate_temperature": [215, 240, 245]}},
    "box": {"box": {"T1": {"state": "connect", "material_type": ["000001", "-1", "000003", "-1"],
                           "color_value": ["0FF0000", "-1", "000FF00", "-1"]},
                    "T2": {"state": "None"}}},
    "snapmaker": {"print_task_config": {"filament_exist": [True, False, True, True], "filament_type": ["PLA", "", "PETG", "TPU"],
                                        "filament_sub_type": ["", "", "", ""], "filament_vendor": ["Generic", "", "Generic", "Generic"],
                                        "filament_color_rgba": ["FF0000FF", "", "00FF00FF", "0000FFFF"]}},
    "qidi": {"save_variables": {"variables": {"box_count": 1, "color_slot0": 1, "color_slot1": 2, "filament_slot0": 1, "filament_slot1": 11,
                                              "vendor_slot0": 0, "vendor_slot1": 0}},
             "box_stepper slot0": {"runout_button": 0}, "box_stepper slot1": {"runout_button": 0},
             "box_stepper slot2": {"runout_button": 1}, "box_stepper slot3": {"runout_button": 1}}}
LANES = {"lane1": {"lane": "0", "color": "#FF0000", "material": "PLA", "bed_temp": 60, "nozzle_temp": 215},
         "lane2": {"lane": "1", "color": "#00FF00", "material": "PETG", "bed_temp": 80, "nozzle_temp": 245},
         "lane3": {"lane": "2", "color": "", "material": ""},
         "lane4": {"lane": "3", "color": "#0000FF", "material": "PLA", "bed_temp": 60, "nozzle_temp": 215}}
QIDI_LIST = """[colordict]
1 = #FF0000
2 = #00FF00

[fila1]
filament = PLA
min_temp = 190
max_temp = 230

[fila11]
filament = ABS
min_temp = 240
max_temp = 280
"""

class FilamentSystem(Mock):
    host = "filamentsystem"
    def get(self, p, q):
        if p == "/mock/system":
            if "kind" in q: SYSTEM[0] = q["kind"][0]
            return self.reply(200, {"kind": SYSTEM[0]})
        kind = SYSTEM[0]
        if kind == "down": return self.reply(500, {"error": "down"})
        if p == "/server/info":
            return self.reply(200, {"result": {"klippy_state": "ready", "moonraker_version": "mock", "machine_name": "Mock printer"}})
        if p == "/server/database/item" and q.get("namespace") == ["lane_data"] and kind in ("lanes", "empty"):
            lanes = LANES if kind == "lanes" else {k: {"lane": v["lane"], "color": "", "material": ""} for k, v in LANES.items()}
            return self.reply(200, {"result": {"namespace": "lane_data", "key": None, "value": lanes}})
        if p == "/server/files/config/officiall_filas_list.cfg" and kind == "qidi": return self.text(200, QIDI_LIST)
        if p == "/printer/objects/query":
            return self.reply(200, {"result": {"eventtime": 1.0, "status": SYSTEM_STATUS.get(kind, {})}})
        super().get(p, q)

# the CFS slots as CrealityPrint::query_boxes_info reads them ("#0RRGGBB" colours); box 0 (type 1) is the spool holder (Ext)
CREALITY_BOXES = {"boxsInfo": {"materialBoxs": [
    {"id": 0, "type": 1, "state": 0, "materials": [{"id": 0, "type": "PLA", "color": "#0000000"}]},
    {"id": 1, "type": 0, "state": 1, "materials": [{"id": 0, "type": "ABS", "color": "#0FF0000"}, {"id": 1, "type": "ASA", "color": "#000FF00"}]},
    {"id": 2, "type": 0, "state": 0, "materials": [{"id": 0, "type": "PLA", "color": "#0FFFFFF"}]}]}}
WS_MODE = ["none"]

class CrealityWs(socketserver.BaseRequestHandler):
    """A minimal RFC 6455 server: the opening handshake, unmasked text frames out, masked frames in."""
    def frame(self, text):
        b = text.encode()
        head = bytes([0x81, len(b)]) if len(b) < 126 else bytes([0x81, 126]) + struct.pack(">H", len(b))
        self.request.sendall(head + b)
    def read_frame(self):
        h = self.request.recv(2)
        if len(h) < 2: return None
        n = h[1] & 0x7F
        if n == 126: n = struct.unpack(">H", self.request.recv(2))[0]
        elif n == 127: n = struct.unpack(">Q", self.request.recv(8))[0]
        mask = self.request.recv(4) if h[1] & 0x80 else b"\0\0\0\0"
        data = b""
        while len(data) < n:
            chunk = self.request.recv(n - len(data))
            if not chunk: return None
            data += chunk
        return h[0] & 0x0F, bytes(c ^ mask[i % 4] for i, c in enumerate(data))
    def handle(self):
        mode = WS_MODE[0]
        if mode == "none": return   # no websocket answer: the handshake fails
        req = b""
        while b"\r\n\r\n" not in req:
            chunk = self.request.recv(4096)
            if not chunk: return
            req += chunk
        key = [l.split(b":", 1)[1].strip() for l in req.split(b"\r\n") if l.lower().startswith(b"sec-websocket-key:")][0]
        accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        self.request.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        while True:
            f = self.read_frame()
            if f is None: return
            op, data = f
            if op == 8: self.request.sendall(bytes([0x88, 2]) + struct.pack(">H", 1000)); return
            if op == 1 and b"boxsInfo" in data:
                self.frame(json.dumps(CREALITY_BOXES) if mode == "slots" else json.dumps({"cfsConnect": 0}))

FF_SLOTS = [{"slotId": 1, "hasFilament": 1, "materialName": "PLA", "materialColor": "#FF0000"},
            {"slotId": 2, "hasFilament": 1, "materialName": "PETG", "materialColor": "#00FF00"},
            {"slotId": 3, "hasFilament": 0, "materialName": "", "materialColor": ""},
            {"slotId": 4, "hasFilament": 1, "materialName": "PLA", "materialColor": "#FFFFFF"}]

class Flashforge(Mock):
    host = "flashforge"
    def post(self, p, q, b):
        if p == "/detail":   # Flashforge::fetch_material_slots / parse_material_slots
            return self.reply(200, {"code": 0, "message": "Success", "detail": {
                "ipAddr": "192.0.2.41", "hasMatlStation": 1, "matlStationInfo": {"slotCnt": len(FF_SLOTS), "slotInfos": FF_SLOTS}}})
        if p == "/uploadGcode":
            UPLOADS.setdefault(self.host, []).append({"size": self.headers.get("fileSize"), "useMatlStation": self.headers.get("useMatlStation")})
            return self.reply(200, {"code": 0, "message": "Success"})
        super().post(p, q, b)

MKS_LINES = []        # the G-code lines the MKS console got

class Mks(Mock):
    host = "mks"
    def get(self, p, q):
        if p == "/mock/console": return self.reply(200, {"lines": MKS_LINES})
        super().get(p, q)
    def post(self, p, q, b):
        if p == "/upload":
            save(self.host, q.get("X-Filename", ["upload.gcode"])[0], b, False)
            return self.reply(200, {"err": 0})
        super().post(p, q, b)

class MksConsole(socketserver.StreamRequestHandler):
    """Utils/TCPConsole.cpp: one line per command, done when a line is exactly "ok"."""
    def handle(self):
        for line in self.rfile:
            MKS_LINES.append(line.decode(errors="replace").strip())
            self.wfile.write(b"T:25.0 /0.0 B:24.0 /0.0\nok\n"); self.wfile.flush()

if __name__ == "__main__":
    classes = (Moonraker, OctoPrint, PrusaLink, Duet, Repetier, AstroBox, ESP3D, FlashAir, UltiMaker, CrealityK, CrealityCfs, CrealityNoCfs, Mks, FilamentSystem, Redirect)
    servers = [ThreadingHTTPServer(("127.0.0.1", BASE + i), cls) for i, cls in enumerate(classes)]
    try: servers.append(ThreadingHTTPServer(("127.0.0.1", 8898), Flashforge))
    except OSError as ex: print(f"flashforge mock not started on 127.0.0.1:8898: {ex}", flush=True)
    try:
        socketserver.ThreadingTCPServer.allow_reuse_address = True
        servers.append(socketserver.ThreadingTCPServer(("127.0.0.1", 9999), CrealityWs))
    except OSError as ex: print(f"creality websocket mock not started on 127.0.0.1:9999: {ex}", flush=True)
    try: servers.append(socketserver.ThreadingTCPServer(("127.0.0.1", 8080), MksConsole))
    except OSError as ex: print(f"mks console mock not started on 127.0.0.1:8080: {ex}", flush=True)
    for s in servers: threading.Thread(target=s.serve_forever, daemon=True).start()
    print(f"mock hosts on 127.0.0.1:{BASE}-{BASE + len(classes) - 1} ({', '.join(c.host for c in classes)}), uploads in {OUT}", flush=True)
    try:
        while True: time.sleep(3600)
    except KeyboardInterrupt:
        pass
