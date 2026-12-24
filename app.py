import hmac
import ipaddress
import os
import re
import secrets
import sqlite3
import subprocess
import threading
import time
from datetime import datetime

from flask import Flask, redirect, render_template_string, request, session, abort
from werkzeug.security import check_password_hash, generate_password_hash

import fw

PI_IP = os.environ.get("PI_IP", "192.168.50.1")
GUEST_NET = ipaddress.ip_network(os.environ.get("NET", "192.168.50.0/24"))
DB_PATH = os.environ.get("DB_PATH", "/var/lib/captive-portal/portal.db")
ADMIN_PASSWORD = os.environ["ADMIN_PASSWORD"]
MAX_SESSION_SECONDS = 12 * 3600

app = Flask(__name__)
app.secret_key = os.environ["SECRET_KEY"]
app.config.update(SESSION_COOKIE_SAMESITE="Lax", SESSION_COOKIE_HTTPONLY=True)

DOMAIN_RE = re.compile(r"^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$")
TIME_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d-([01]\d|2[0-3]):[0-5]\d$")
fails = {}  # ip -> [timestamps] for login rate limiting


def db():
    c = sqlite3.connect(DB_PATH)
    c.row_factory = sqlite3.Row
    return c


def init_db():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    with db() as c:
        c.execute("""CREATE TABLE IF NOT EXISTS users(
            id INTEGER PRIMARY KEY, username TEXT UNIQUE NOT NULL, pw TEXT NOT NULL,
            blocked_sites TEXT NOT NULL DEFAULT '', blocked_times TEXT NOT NULL DEFAULT '')""")
        cols = [r[1] for r in c.execute("PRAGMA table_info(users)")]
        if "site_mode" not in cols:  # older installs: keep their blocklists
            c.execute("ALTER TABLE users ADD COLUMN site_mode TEXT NOT NULL DEFAULT 'block'")
        c.execute("""CREATE TABLE IF NOT EXISTS sessions(
            ip TEXT PRIMARY KEY, user_id INTEGER NOT NULL, started REAL NOT NULL)""")


def split(s):
    return [x.strip().lower() for x in re.split(r"[,\n]", s or "") if x.strip()]


def in_blocked_time(blocked_times, now=None):
    now = now or datetime.now()
    cur = now.hour * 60 + now.minute
    for rng in split(blocked_times):
        a, b = rng.split("-")
        s = int(a[:2]) * 60 + int(a[3:])
        e = int(b[:2]) * 60 + int(b[3:])
        if (s <= cur < e) if s <= e else (cur >= s or cur < e):
            return True
    return False


def sync_fw():
    with db() as c:
        users = {r["id"]: (r["site_mode"], split(r["blocked_sites"]))
                 for r in c.execute("SELECT * FROM users")}
        sess = [(r["ip"], r["user_id"]) for r in c.execute("SELECT * FROM sessions")]
    fw.sync(users, sess)


def neighbors_alive():
    """IPs with a complete ARP entry (works on Debian and OpenWrt, no 'ip' tool needed)."""
    alive = set()
    with open("/proc/net/arp") as f:
        next(f)
        for line in f:
            parts = line.split()
            if len(parts) >= 3 and parts[2] != "0x0":
                alive.add(parts[0])
    return alive


def enforcer():
    """Every 30s: drop sessions in blocked time, expired, or whose device left."""
    while True:
        time.sleep(30)
        try:
            if not fw.hooks_ok():  # e.g. Tailscale restarted and put its rules first
                fw.reapply_base()
                sync_fw()
            alive = neighbors_alive()
            with db() as c:
                changed = False
                for s in c.execute("SELECT s.ip, s.started, u.blocked_times FROM sessions s "
                                   "LEFT JOIN users u ON u.id = s.user_id").fetchall():
                    if (s["blocked_times"] is None or in_blocked_time(s["blocked_times"])
                            or time.time() - s["started"] > MAX_SESSION_SECONDS
                            or s["ip"] not in alive):
                        c.execute("DELETE FROM sessions WHERE ip=?", (s["ip"],))
                        changed = True
            if changed:
                sync_fw()
        except Exception as e:  # keep the loop alive
            print("enforcer error:", e)


def csrf_token():
    if "csrf" not in session:
        session["csrf"] = secrets.token_hex(16)
    return session["csrf"]


app.jinja_env.globals["csrf"] = csrf_token


@app.before_request
def check_csrf():
    if request.method == "POST":
        if not hmac.compare_digest(request.form.get("csrf", ""), session.get("csrf", "x")):
            abort(400)


PAGE = """<!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
<title>WiFi</title><style>body{font-family:sans-serif;max-width:640px;margin:2em auto;padding:0 1em}
input,textarea,select{width:100%;padding:.5em;margin:.2em 0 .8em;box-sizing:border-box}
button{padding:.5em 1em}table{width:100%}fieldset{margin:1em 0}.err{color:#b00}</style>
"""

LOGIN = PAGE + """<h2>WiFi sign in</h2>{% if err %}<p class=err>{{err}}</p>{% endif %}
<form method=post action="/login"><input type=hidden name=csrf value="{{csrf()}}">
Username<input name=username autocomplete=username required>
Password<input name=password type=password autocomplete=current-password required>
<button>Connect</button></form>"""

OK = PAGE + "<h2>Connected</h2><p>Signed in as {{u}}.</p><form method=post action='/logout'><input type=hidden name=csrf value='{{csrf()}}'><button>Sign out</button></form>"

ADMIN_LOGIN = PAGE + """<h2>Admin</h2>{% if err %}<p class=err>{{err}}</p>{% endif %}
<form method=post><input type=hidden name=csrf value="{{csrf()}}">
Password<input name=password type=password required><button>Sign in</button></form>"""

ADMIN = PAGE + """<h2>Admin</h2>
<form method=post action="/admin/logout"><input type=hidden name=csrf value="{{csrf()}}"><button>Log out</button></form>
{% if msg %}<p><b>{{msg}}</b></p>{% endif %}
<h3>Active sessions</h3><table>{% for s in sessions %}<tr><td>{{s.username}}</td><td>{{s.ip}}</td><td>{{'DNS ok' if s.dns else 'no DNS: internet cut'}}</td><td>
<form method=post action="/admin/kick"><input type=hidden name=csrf value="{{csrf()}}"><input type=hidden name=ip value="{{s.ip}}"><button>Kick</button></form></td></tr>
{% else %}<tr><td>none</td></tr>{% endfor %}</table>
<h3>New user</h3><form method=post action="/admin/user"><input type=hidden name=csrf value="{{csrf()}}">
Username<input name=username required>Password<input name=password type=password required>
Sites mode<select name=site_mode><option value=allow selected>Allow only these sites (everything else blocked)</option><option value=block>Block these sites (everything else allowed)</option></select>
Sites (one per line, e.g. wikipedia.org)<textarea name=blocked_sites rows=3></textarea>
Blocked times (comma separated, e.g. 22:00-07:00, 12:00-13:00)<input name=blocked_times>
<button>Create</button></form>
<h3>Users</h3>{% for u in users %}<fieldset><legend>{{u.username}}</legend>
<form method=post action="/admin/user/{{u.id}}"><input type=hidden name=csrf value="{{csrf()}}">
New password (leave empty to keep)<input name=password type=password>
Sites mode<select name=site_mode><option value=allow {{'selected' if u.site_mode=='allow'}}>Allow only these sites (everything else blocked)</option><option value=block {{'selected' if u.site_mode=='block'}}>Block these sites (everything else allowed)</option></select>
Sites<textarea name=blocked_sites rows=3>{{u.blocked_sites}}</textarea>
Blocked times<input name=blocked_times value="{{u.blocked_times}}">
<button>Save</button></form>
<form method=post action="/admin/user/{{u.id}}/delete" onsubmit="return confirm('Delete?')"><input type=hidden name=csrf value="{{csrf()}}"><button>Delete</button></form>
</fieldset>{% endfor %}"""


def rate_limited(ip):
    t = [x for x in fails.get(ip, []) if time.time() - x < 300]
    fails[ip] = t
    return len(t) >= 5


def clean_mode():
    m = request.form.get("site_mode", "allow")
    return m if m in ("allow", "block") else "allow"


def clean_fields(sites, times):
    sites, times = split(sites), split(times)
    for d in sites:
        if not DOMAIN_RE.match(d):
            return None, None, f"Invalid domain: {d}"
    for t in times:
        if not TIME_RE.match(t):
            return None, None, f"Invalid time range: {t} (use HH:MM-HH:MM)"
    return "\n".join(sites), ", ".join(times), None


@app.route("/login", methods=["GET", "POST"])
def login():
    ip = request.remote_addr
    if ipaddress.ip_address(ip) not in GUEST_NET:
        return "Sign in from the guest WiFi. Admin panel: /admin", 403
    if request.method == "GET":
        return render_template_string(LOGIN)
    if rate_limited(ip):
        return render_template_string(LOGIN, err="Too many attempts. Wait 5 minutes."), 429
    with db() as c:
        u = c.execute("SELECT * FROM users WHERE username=?",
                      (request.form.get("username", "").strip(),)).fetchone()
        if not u or not check_password_hash(u["pw"], request.form.get("password", "")):
            fails.setdefault(ip, []).append(time.time())
            return render_template_string(LOGIN, err="Wrong username or password."), 401
        if in_blocked_time(u["blocked_times"]):
            return render_template_string(LOGIN, err="Access is not allowed at this time."), 403
        c.execute("INSERT OR REPLACE INTO sessions VALUES(?,?,?)", (ip, u["id"], time.time()))
    sync_fw()
    return render_template_string(OK, u=u["username"])


@app.post("/logout")
def logout():
    with db() as c:
        c.execute("DELETE FROM sessions WHERE ip=?", (request.remote_addr,))
    sync_fw()
    return redirect("/login")


@app.route("/admin", methods=["GET", "POST"])
def admin():
    if request.method == "POST" and not session.get("admin"):
        if rate_limited(request.remote_addr):
            return render_template_string(ADMIN_LOGIN, err="Too many attempts."), 429
        if hmac.compare_digest(request.form.get("password", ""), ADMIN_PASSWORD):
            session["admin"] = True
            return redirect("/admin")
        fails.setdefault(request.remote_addr, []).append(time.time())
        return render_template_string(ADMIN_LOGIN, err="Wrong password."), 401
    if not session.get("admin"):
        return render_template_string(ADMIN_LOGIN)
    with db() as c:
        users = c.execute("SELECT * FROM users ORDER BY username").fetchall()
        sess = [dict(r, dns=fw.dns_ok(r["ip"])) for r in
                c.execute("SELECT s.ip, u.username FROM sessions s JOIN users u ON u.id=s.user_id")]
    return render_template_string(ADMIN, users=users, sessions=sess, msg=request.args.get("msg"))


def need_admin():
    if not session.get("admin"):
        abort(403)


@app.post("/admin/logout")
def admin_logout():
    session.pop("admin", None)
    return redirect("/admin")


@app.post("/admin/user")
def admin_new():
    need_admin()
    name, pw = request.form.get("username", "").strip(), request.form.get("password", "")
    sites, times, err = clean_fields(request.form.get("blocked_sites"), request.form.get("blocked_times"))
    if err or not name or not pw:
        return redirect(f"/admin?msg={err or 'Username and password required'}")
    try:
        with db() as c:
            c.execute("INSERT INTO users(username,pw,blocked_sites,blocked_times,site_mode) "
                      "VALUES(?,?,?,?,?)", (name, generate_password_hash(pw), sites, times, clean_mode()))
    except sqlite3.IntegrityError:
        return redirect("/admin?msg=Username already exists")
    sync_fw()
    return redirect("/admin?msg=User created")


@app.post("/admin/user/<int:uid>")
def admin_edit(uid):
    need_admin()
    sites, times, err = clean_fields(request.form.get("blocked_sites"), request.form.get("blocked_times"))
    if err:
        return redirect(f"/admin?msg={err}")
    with db() as c:
        c.execute("UPDATE users SET blocked_sites=?, blocked_times=?, site_mode=? WHERE id=?",
                  (sites, times, clean_mode(), uid))
        if request.form.get("password"):
            c.execute("UPDATE users SET pw=? WHERE id=?",
                      (generate_password_hash(request.form["password"]), uid))
    sync_fw()
    return redirect("/admin?msg=Saved")


@app.post("/admin/user/<int:uid>/delete")
def admin_delete(uid):
    need_admin()
    with db() as c:
        c.execute("DELETE FROM sessions WHERE user_id=?", (uid,))
        c.execute("DELETE FROM users WHERE id=?", (uid,))
    sync_fw()
    return redirect("/admin?msg=Deleted")


@app.post("/admin/kick")
def admin_kick():
    need_admin()
    try:
        ip = str(ipaddress.ip_address(request.form.get("ip", "")))
    except ValueError:
        abort(400)
    with db() as c:
        c.execute("DELETE FROM sessions WHERE ip=?", (ip,))
    sync_fw()
    return redirect("/admin?msg=Kicked")


@app.route("/", defaults={"p": ""})
@app.route("/<path:p>")
def catch_all(p):
    # Captive-portal probes (Android/iOS/Windows) land here and get sent to login.
    return redirect(f"http://{PI_IP}:8080/login")


if __name__ == "__main__":
    init_db()
    sync_fw()
    threading.Thread(target=enforcer, daemon=True).start()
    # 0.0.0.0 so /admin also works from the home network (http://192.168.1.47:8080/admin)
    app.run(host="0.0.0.0", port=8080, threaded=True)
