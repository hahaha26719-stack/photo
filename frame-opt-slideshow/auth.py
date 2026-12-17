"""Login for the slideshow web page.

  * Site password   : needed to open any page, on a computer that isn't trusted.
  * Trust password  : needed to ADD or REMOVE a trusted computer.
  * Trusted computer: stays signed in for a year, no password asked.
Passwords are stored only as salted PBKDF2 hashes in /opt/slideshow/auth.json
(mode 600). Sign-in cookies are random tokens, kept server-side as hashes, so they
can be revoked, and they don't depend on Flask's secret key.

Set or change the passwords on the frame (as root):
    /opt/slideshow/venv/bin/python /opt/slideshow/auth.py set
Other commands:  revoke-all (sign everyone out, forget every trusted computer), list
"""
import getpass
import hashlib
import hmac
import json
import os
import re
import secrets
import sys
import threading
import time
from datetime import datetime

from flask import Blueprint, redirect, render_template_string, request, url_for

BASE = os.environ.get("SLIDESHOW_DIR", "/opt/slideshow")
AUTH_FILE = os.path.join(BASE, "auth.json")
ITERS = 120000
SESSION_HOURS = 12
DEVICE_DAYS = 365
SESSION_COOKIE = "ss_session"
DEVICE_COOKIE = "ss_device"
MAX_FAILS, LOCK_SECONDS = 5, 300

bp = Blueprint("auth", __name__)
_lock = threading.Lock()
_cache = {"mtime": None, "data": None}
_fails = {}          # ip -> [count, locked_until]


# ── storage ──────────────────────────────────────────────────────────────────
def _tok_hash(t):
    return hashlib.sha256(t.encode()).hexdigest()


def _hash_pw(pw, salt=None):
    salt = salt or secrets.token_bytes(16)
    h = hashlib.pbkdf2_hmac("sha256", pw.encode(), salt, ITERS)
    return {"salt": salt.hex(), "hash": h.hex(), "iters": ITERS}


def _verify(pw, rec):
    if not pw or not rec:
        return False
    h = hashlib.pbkdf2_hmac("sha256", pw.encode(), bytes.fromhex(rec["salt"]), rec.get("iters", ITERS))
    return hmac.compare_digest(h.hex(), rec["hash"])


def _load():
    try:
        m = os.path.getmtime(AUTH_FILE)
    except OSError:
        return None
    if _cache["mtime"] != m:
        with open(AUTH_FILE) as f:
            _cache["data"] = json.load(f)
        _cache["mtime"] = m
    return _cache["data"]


def _save(d):
    tmp = AUTH_FILE + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(d, f, indent=2)
    os.replace(tmp, AUTH_FILE)
    try:   # keep the file owned by whoever owns the app's other files
        st = os.stat(os.path.join(BASE, "state.json"))
        if os.geteuid() == 0:
            os.chown(AUTH_FILE, st.st_uid, st.st_gid)
    except OSError:
        pass
    _cache["mtime"] = None


def _now():
    return int(time.time())


# ── who is this request? ─────────────────────────────────────────────────────
def identify():
    """-> (kind, device_hash): kind is 'device', 'session' or None."""
    d = _load()
    if not d:
        return None, None
    tok = request.cookies.get(DEVICE_COOKIE)
    if tok:
        h = _tok_hash(tok)
        dev = d.get("devices", {}).get(h)
        if dev:
            if _now() - dev.get("last_seen", 0) > 3600:      # don't write on every request
                with _lock:
                    d2 = _load()
                    if h in d2["devices"]:
                        d2["devices"][h]["last_seen"] = _now()
                        _save(d2)
            return "device", h
    tok = request.cookies.get(SESSION_COOKIE)
    if tok:
        exp = d.get("sessions", {}).get(_tok_hash(tok))
        if exp and exp > _now():
            return "session", None
    return None, None


def devices():
    d = _load() or {}
    kind, mine = identify()
    out = []
    for h, v in sorted(d.get("devices", {}).items(), key=lambda kv: kv[1].get("added", 0)):
        out.append({"id": h[:12], "name": v.get("name", "?"), "this": h == mine,
                    "added": _fmt(v.get("added")), "seen": _fmt(v.get("last_seen"))})
    return out, kind


def _fmt(ts):
    return datetime.fromtimestamp(ts).strftime("%Y-%m-%d %H:%M") if ts else "-"


# ── rate limit ───────────────────────────────────────────────────────────────
def _locked():
    f = _fails.get(request.remote_addr)
    return bool(f and f[1] > time.time())


def _failed():
    f = _fails.setdefault(request.remote_addr, [0, 0])
    f[0] += 1
    if f[0] >= MAX_FAILS:
        f[0], f[1] = 0, time.time() + LOCK_SECONDS
    time.sleep(1)


def _ok():
    _fails.pop(request.remote_addr, None)


# ── gate: every page needs a sign-in ─────────────────────────────────────────
@bp.before_app_request
def _gate():
    if request.endpoint in ("auth.login", "auth.logout"):
        return None
    if _load() is None:
        return ("Passwords aren't set yet. On the frame, as root, run: "
                "/opt/slideshow/venv/bin/python /opt/slideshow/auth.py set", 503)
    kind, _ = identify()
    if kind:
        return None
    nxt = request.full_path.rstrip("?") if request.method == "GET" else "/"
    return redirect(url_for("auth.login", next=nxt), 303)


# ── pages ────────────────────────────────────────────────────────────────────
LOGIN = """
<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Sign in</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:system-ui,sans-serif;background:#111;color:#eee;padding:20px}
.card{background:#1e293b;border-radius:10px;padding:20px;max-width:380px;margin:60px auto}
h1{font-size:1.3rem;color:#7dd3fc;margin-bottom:14px}
label{display:block;margin:10px 0 4px;font-size:.85rem;color:#94a3b8}
input[type=password],input[type=text]{width:100%;padding:9px 10px;border-radius:6px;border:1px solid #334155;background:#0f172a;color:#eee;font-size:1rem}
.chk{display:flex;gap:8px;align-items:center;margin-top:14px;color:#cbd5e1}
button{background:#3b82f6;color:#fff;border:none;padding:10px 18px;border-radius:6px;cursor:pointer;font-size:1rem;margin-top:16px}
.err{background:#7f1d1d;color:#fecaca;padding:9px 12px;border-radius:6px;margin-bottom:10px}
.hint{font-size:.8rem;color:#64748b;margin-top:6px}
#more{display:none;border-top:1px solid #334155;margin-top:12px;padding-top:2px}
</style></head><body><form class="card" method="post" action="/login">
<h1>📸 Slideshow</h1>
{% if error %}<div class="err">{{ error }}</div>{% endif %}
<input type="hidden" name="next" value="{{ nxt }}">
<label>Password</label><input type="password" name="password" autofocus>
<label class="chk"><input type="checkbox" name="trust" id="trust" onchange="document.getElementById('more').style.display=this.checked?'block':'none'">
Trust this computer (stay signed in)</label>
<div id="more">
<label>Name for this computer</label><input type="text" name="name" value="My computer" maxlength="40">
<label>Trust password</label><input type="password" name="trust_password">
<div class="hint">Needed to add a trusted computer. If it's the same as the password above you can leave this empty.</div>
</div>
<button>Sign in</button></form></body></html>
"""


def _safe_next(n):
    return n if n and n.startswith("/") and not n.startswith("//") and "\\" not in n else "/"


def _clean_name(n):
    n = re.sub(r"[^A-Za-z0-9 _.-]", "", (n or "").strip())[:40]
    return n or "My computer"


def _grant(resp, d, trust_name=None):
    """Add a session (and, if trust_name, a trusted-device) cookie to resp."""
    tok = secrets.token_urlsafe(32)
    now = _now()
    sess = {h: e for h, e in d.get("sessions", {}).items() if e > now}
    sess[_tok_hash(tok)] = now + SESSION_HOURS * 3600
    d["sessions"] = sess
    resp.set_cookie(SESSION_COOKIE, tok, httponly=True, samesite="Lax")
    if trust_name:
        dtok = secrets.token_urlsafe(32)
        d.setdefault("devices", {})[_tok_hash(dtok)] = {"name": trust_name, "added": now, "last_seen": now}
        resp.set_cookie(DEVICE_COOKIE, dtok, max_age=DEVICE_DAYS * 86400, httponly=True, samesite="Lax")


@bp.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "GET":
        if identify()[0]:
            return redirect(_safe_next(request.args.get("next")))
        return render_template_string(LOGIN, error="", nxt=_safe_next(request.args.get("next")))
    nxt = _safe_next(request.form.get("next"))
    d = _load()
    if d is None:
        return "Passwords aren't set yet.", 503
    if _locked():
        return render_template_string(LOGIN, error="Too many wrong tries. Wait 5 minutes.", nxt=nxt), 429
    pw = request.form.get("password", "")
    if not (_verify(pw, d["site"]) or _verify(pw, d["trust"])):
        _failed()
        return render_template_string(LOGIN, error="Wrong password.", nxt=nxt), 401
    name = None
    if request.form.get("trust"):
        tpw = request.form.get("trust_password", "") or pw
        if not _verify(tpw, d["trust"]):
            _failed()
            return render_template_string(LOGIN, error="Wrong trust password.", nxt=nxt), 401
        name = _clean_name(request.form.get("name"))
    _ok()
    with _lock:
        d = _load()
        resp = redirect(nxt, 303)
        _grant(resp, d, name)
        _save(d)
    return resp


@bp.route("/logout", methods=["GET", "POST"])
def logout():
    d = _load()
    tok = request.cookies.get(SESSION_COOKIE)
    if d and tok:
        with _lock:
            d = _load()
            d.get("sessions", {}).pop(_tok_hash(tok), None)
            _save(d)
    resp = redirect(url_for("auth.login"), 303)
    resp.delete_cookie(SESSION_COOKIE)
    return resp


@bp.route("/trust", methods=["POST"])
def trust_this():
    """Make the computer you're on a trusted one (needs the trust password)."""
    if _locked():
        return _tools("Too many wrong tries. Wait 5 minutes.", "error")
    d = _load()
    if not _verify(request.form.get("trust_password", ""), d["trust"]):
        _failed()
        return _tools("Wrong trust password.", "error")
    _ok()
    name = _clean_name(request.form.get("name"))
    with _lock:
        d = _load()
        resp = _tools(f"This computer is now trusted as '{name}'. It stays signed in for a year.")
        _grant(resp, d, name)
        _save(d)
    return resp


@bp.route("/trust/revoke", methods=["POST"])
def trust_revoke():
    if _locked():
        return _tools("Too many wrong tries. Wait 5 minutes.", "error")
    d = _load()
    if not _verify(request.form.get("trust_password", ""), d["trust"]):
        _failed()
        return _tools("Wrong trust password.", "error")
    _ok()
    pid = request.form.get("id", "")
    with _lock:
        d = _load()
        gone = [h for h in d.get("devices", {}) if h.startswith(pid) and len(pid) >= 8]
        for h in gone:
            del d["devices"][h]
        _save(d)
    return _tools("Removed that trusted computer." if gone else "Not found.", "ok" if gone else "error")


def _tools(msg, cat="ok"):
    return redirect(url_for("extras.tools", msg=msg, cat=cat), 303)


# ── command line: set / revoke-all / list (run on the frame) ─────────────────
def _ask(label):
    while True:
        a = getpass.getpass(label + ": ")
        if len(a) < 6:
            print("  at least 6 characters, please")
            continue
        if getpass.getpass("  again: ") == a:
            return a
        print("  they didn't match")


def _have_tty():
    try:
        os.close(os.open("/dev/tty", os.O_RDWR))
        return True
    except OSError:
        return False


def cli(argv):
    cmd = argv[0] if argv else ""
    d = _load() or {"sessions": {}, "devices": {}}
    if cmd == "set":
        if _have_tty():
            site = _ask("Site password (to open the web page)")
            trust = _ask("Trust password (to add/remove trusted computers)")
        else:       # no keyboard (e.g. run from a script): make random ones and show them once
            site, trust = secrets.token_urlsafe(9), secrets.token_urlsafe(9)
            print("No keyboard available, so I made these. Write them down:")
            print("  Site password :", site)
            print("  Trust password:", trust)
        d["site"], d["trust"] = _hash_pw(site), _hash_pw(trust)
        d["sessions"] = {}                  # sign everyone out
        _save(d)
        print("Passwords saved. Everyone must sign in again; trusted computers stay trusted.")
    elif cmd == "revoke-all":
        d["sessions"], d["devices"] = {}, {}
        _save(d)
        print("Everyone is signed out and no computer is trusted any more.")
    elif cmd == "list":
        for v in d.get("devices", {}).values():
            print(f"{v.get('name','?'):25} added {_fmt(v.get('added'))}  last seen {_fmt(v.get('last_seen'))}")
        if not d.get("devices"):
            print("No trusted computers.")
    else:
        print(__doc__)


if __name__ == "__main__":
    cli(sys.argv[1:])
