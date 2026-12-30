"""Extra pages for the slideshow web UI, served at /tools (after the login in auth.py).

Plugged into /opt/slideshow/app.py by patch_app.py (a Flask blueprint), so the
original app code stays as it was. Adds:
  - status (what's playing, CPU temperature, doctor log)
  - music: now playing + live stream / downloaded files switch
  - videos: library, schedule per date, add from link or file (converted to 540p)
  - a sound for one date (plays on a loop that day instead of the music)
  - Friday settings (seconds per photo, transition length)
  - test mode (act like a chosen date for an hour)
  - restart buttons
"""
import ipaddress
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
from datetime import date, datetime
from urllib.parse import urlparse

from flask import Blueprint, current_app, redirect, render_template_string, request, url_for

import auth

BASE = os.environ.get("SLIDESHOW_DIR", "/opt/slideshow")
VID = f"{BASE}/videos"
LIB = f"{VID}/library"
AUDIO = f"{BASE}/audio"
MUSIC = f"{BASE}/music"
JOBS = f"{BASE}/.jobs"
SETTINGS = f"{BASE}/settings.conf"
MODE = f"{BASE}/music_mode"
TEST = f"{BASE}/test_date"
DOCTOR_LOG = os.environ.get("DOCTOR_LOG", "/var/log/slideshow/doctor.log")
STREAM_API = "https://api.radioking.io/widget/radio/niggunei-chabad1/track/current"

NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,40}$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
AUDIO_EXT = {"m4a", "mp3", "aac", "ogg", "wav", "flac", "opus"}
VIDEO_EXT = {"mp4", "mkv", "mov", "webm", "m4v", "avi"}
DEFAULTS = {"FLIP_SECONDS": "3", "TRANSITION_SECONDS": "1.4"}

bp = Blueprint("extras", __name__)


# ── helpers ──────────────────────────────────────────────────────────────────
def _date_ok(s):
    if not s or not DATE_RE.match(s):
        return False
    try:
        datetime.strptime(s, "%Y-%m-%d")
        return True
    except ValueError:
        return False


def _url_ok(u):
    """https only, and the host must resolve to public addresses only."""
    p = urlparse(u or "")
    if p.scheme != "https" or not p.hostname:
        return False
    try:
        infos = socket.getaddrinfo(p.hostname, p.port or 443, proto=socket.IPPROTO_TCP)
    except OSError:
        return False
    return bool(infos) and all(ipaddress.ip_address(i[4][0]).is_global for i in infos)


def _ext(filename):
    return filename.rsplit(".", 1)[1].lower() if filename and "." in filename else ""


def _read(path, default=""):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def _restart(unit):
    cmd = ["systemctl", "restart", unit]
    if not os.environ.get("SLIDESHOW_NO_SUDO") and os.geteuid() != 0:
        cmd = ["sudo", "-n"] + cmd
    try:
        return subprocess.run(cmd, capture_output=True, timeout=60).returncode == 0
    except Exception:
        return False


def _back(msg, cat="ok"):
    return redirect(url_for("extras.tools", msg=msg, cat=cat))


def _settings():
    s = dict(DEFAULTS)
    for line in _read(SETTINGS).splitlines():
        m = re.match(r"^(FLIP_SECONDS|TRANSITION_SECONDS)=([0-9.]+)$", line.strip())
        if m:
            s[m.group(1)] = m.group(2)
    return s


def _temp():
    try:
        return int(_read("/sys/class/thermal/thermal_zone0/temp", "0")) // 1000
    except ValueError:
        return 0


def _test_active():
    try:
        if time.time() - os.path.getmtime(TEST) < 3600:
            d = _read(TEST)[:10]
            return d if _date_ok(d) else ""
    except OSError:
        pass
    return ""


def _library():
    out = []
    if os.path.isdir(LIB):
        for f in sorted(os.listdir(LIB)):
            if f.endswith(".mp4"):
                out.append({"name": f[:-4], "mb": round(os.path.getsize(f"{LIB}/{f}") / 1e6, 1)})
    return out


def _schedule():
    out = []
    if os.path.isdir(VID):
        for f in sorted(os.listdir(VID)):
            p = f"{VID}/{f}"
            d = f.rsplit(".", 1)[0]
            if _date_ok(d) and os.path.islink(p):
                out.append({"date": d, "video": os.path.basename(os.readlink(p)).rsplit(".", 1)[0]})
    return out


def _sounds():
    out = []
    if os.path.isdir(AUDIO):
        for f in sorted(os.listdir(AUDIO)):
            d = f.rsplit(".", 1)[0]
            if _date_ok(d):
                out.append({"date": d, "file": f, "mb": round(os.path.getsize(f"{AUDIO}/{f}") / 1e6, 1)})
    return out


def _jobs():
    out = []
    if os.path.isdir(JOBS):
        for f in sorted(os.listdir(JOBS)):
            if f.endswith(".status"):
                out.append({"name": f[:-7], "status": _read(f"{JOBS}/{f}", "?")})
    return out


def _today_plan():
    t = _test_active() or date.today().isoformat()
    if any(f.rsplit(".", 1)[0] == t for f in (os.listdir(VID) if os.path.isdir(VID) else [])):
        return "video day (silent, video plays)"
    if any(f.rsplit(".", 1)[0] == t for f in (os.listdir(AUDIO) if os.path.isdir(AUDIO) else [])):
        return "own sound on a loop"
    return "regular music"


_song = {"at": 0.0, "text": ""}


def _song_name():
    """Song title from the radio's public page. Cached for 20 s, so opening the web page
    doesn't wait on the internet every time."""
    if time.time() - _song["at"] < 20:
        return _song["text"]
    try:
        with urllib.request.urlopen(STREAM_API, timeout=2) as r:
            t = json.load(r)
        text = t.get("title", "") + (" - " + t["artist"] if t.get("artist") else "")
    except Exception:
        text = "(couldn't look up the song name)"
    _song["at"], _song["text"] = time.time(), text
    return text


def music_now():
    """What the music player is doing: dict(kind, text, detail)."""
    for pid in (p for p in os.listdir("/proc") if p.isdigit()):
        try:
            if _read(f"/proc/{pid}/comm") != "mpv":
                continue
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                args = f.read().decode("utf-8", "replace").replace("\0", " ")
        except OSError:
            continue
        if "--no-video" not in args:
            continue
        if f"{AUDIO}/" in args:
            m = re.search(re.escape(AUDIO) + r"/(\S+)", args)
            return {"kind": "sound", "text": "Today's own sound, on a loop", "detail": m.group(1) if m else ""}
        try:
            fds = [os.readlink(f"/proc/{pid}/fd/{n}") for n in os.listdir(f"/proc/{pid}/fd")]
        except OSError:
            fds = []
        local = [x for x in fds if x.startswith(MUSIC + "/")]
        if local:
            return {"kind": "backup", "text": "Downloaded music", "detail": os.path.basename(local[0])}
        if "radioking" in args:
            detail = _song_name()
            return {"kind": "stream", "text": "Live: Niggunei Chabad Radio", "detail": detail}
        return {"kind": "backup", "text": "Downloaded music", "detail": ""}
    return {"kind": "off", "text": "Nothing playing", "detail": "video day, or the music service is stopped"}


# ── background jobs (survive the web app's idle shutdown) ────────────────────
VIDEO_JOB = r'''
NAME="$1"; KIND="$2"; SRC="$3"; DATES="$4"; B="$5"
S="$B/.jobs/$NAME.status"; T="$B/.jobs/$NAME.work"; L="$B/videos/library"; V="$B/videos"
fail(){ echo "failed: $1" > "$S"; rm -rf "$T"; exit 1; }
mkdir -p "$T" "$L"; echo "starting" > "$S"
if [ "$KIND" = url ]; then
  echo "downloading" > "$S"
  curl -fsS --proto '=https' --max-redirs 0 --max-time 3600 --max-filesize 700000000 -o "$T/in" "$SRC" \
    || fail "download (link expired, or it redirects: use the direct link)"
else
  mv "$SRC" "$T/in" || fail "could not read the uploaded file"
fi
[ "$(stat -c %s "$T/in")" -ge 500000 ] || fail "file too small (probably an error page)"
H=$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$T/in" 2>/dev/null | head -n1)
[ -n "$H" ] || fail "not a video file"
if [ "$H" -gt 540 ]; then
  echo "converting to 540p (10-25 min)" > "$S"
  nice -n 10 ffmpeg -nostdin -y -loglevel error -i "$T/in" -vf scale=-2:540 -c:v libx264 -preset veryfast \
    -tune fastdecode -crf 23 -c:a aac -b:a 128k -movflags +faststart "$T/out.mp4" || fail "conversion"
  mv "$T/out.mp4" "$L/$NAME.mp4"
else
  mv "$T/in" "$L/$NAME.mp4"
fi
for d in $(echo "$DATES" | tr ',' ' '); do rm -f "$V/$d".*; ln -s "library/$NAME.mp4" "$V/$d.mp4"; done
echo "done" > "$S"; rm -rf "$T"
'''

SOUND_JOB = r'''
NAME="$1"; URL="$2"; DEST="$3"; B="$4"
S="$B/.jobs/$NAME.status"
mkdir -p "$B/.jobs" "$B/audio"; echo "downloading" > "$S"
curl -fsS --proto '=https' --max-redirs 0 --max-time 3600 --max-filesize 400000000 -o "$DEST.part" "$URL" \
  || { echo "failed: download (link expired, or it redirects: use the direct link)" > "$S"; rm -f "$DEST.part"; exit 1; }
[ "$(stat -c %s "$DEST.part")" -ge 50000 ] || { echo "failed: file too small (probably an error page)" > "$S"; rm -f "$DEST.part"; exit 1; }
mv "$DEST.part" "$DEST"; echo "done" > "$S"
'''


def _spawn(script, *args):
    os.makedirs(JOBS, exist_ok=True)
    subprocess.Popen(["/bin/bash", "-c", script, "job", *args], start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def _busy():
    return any(j["status"].startswith(("starting", "downloading", "converting")) for j in _jobs())


# ── page ─────────────────────────────────────────────────────────────────────
PAGE = """
<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Slideshow tools</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:system-ui,sans-serif;background:#111;color:#eee;padding:20px;max-width:900px;margin:auto}
h1{font-size:1.6rem;margin-bottom:6px;color:#7dd3fc} a{color:#7dd3fc}
h2{font-size:1.1rem;margin:0 0 10px;color:#93c5fd}
.card{background:#1e293b;border-radius:10px;padding:16px;margin:16px 0}
label{display:block;margin:8px 0 4px;font-size:.85rem;color:#94a3b8}
input,select{width:100%;padding:8px 10px;border-radius:6px;border:1px solid #334155;background:#0f172a;color:#eee;font-size:.95rem}
button{background:#3b82f6;color:#fff;border:none;padding:9px 18px;border-radius:6px;cursor:pointer;font-size:.95rem;margin-top:10px}
button:hover{background:#2563eb} .danger{background:#ef4444} .danger:hover{background:#dc2626}
.small{padding:4px 10px;font-size:.8rem;margin:0}
.flash{padding:10px 14px;border-radius:6px;margin:12px 0;background:#166534;color:#bbf7d0}
.flash.err{background:#7f1d1d;color:#fecaca}
table{width:100%;border-collapse:collapse;font-size:.9rem;margin-top:8px}
th,td{padding:7px 8px;text-align:left;border-bottom:1px solid #0f172a} th{color:#64748b}
.big{font-size:1.2rem;font-weight:700;color:#7dd3fc} .muted{color:#94a3b8;font-size:.85rem}
.row{display:grid;grid-template-columns:1fr 1fr;gap:12px}
</style></head><body>
<p><a href="/">&larr; Photos &amp; skips</a></p>
<h1>Slideshow tools</h1>
<p><a href="/tools/sponsors"><button>Edit sponsors (daily, weekly, monthly, yearly) &rarr;</button></a></p>
{% if msg %}<div class="flash {% if cat=='error' %}err{% endif %}">{{ msg }}</div>{% endif %}

<div class="card"><h2>Status</h2>
 <div class="row">
  <div><div class="muted">Today ({{ today }}) plays</div><div class="big">{{ plan }}</div></div>
  <div><div class="muted">CPU temperature</div><div class="big">{{ temp }}°C</div></div>
 </div>
 {% if test %}<p class="muted" style="margin-top:8px">⚠ Test mode: acting like {{ test }} (ends by itself after an hour).</p>{% endif %}
 {% if doctor %}<p class="muted" style="margin-top:8px">Doctor's last notes:<br>{% for l in doctor %}{{ l }}<br>{% endfor %}</p>{% endif %}
 <form method="post" action="/tools/restart" style="display:inline"><input type="hidden" name="what" value="display"><button class="small">Restart slideshow</button></form>
 <form method="post" action="/tools/restart" style="display:inline"><input type="hidden" name="what" value="music"><button class="small">Restart music</button></form>
</div>

<div class="card"><h2>Music</h2>
 <div class="big">{{ now.text }}</div><div class="muted">{{ now.detail }}</div>
 <form method="post" action="/tools/music/mode">
  <label>Everyday music</label>
  <select name="mode">
   <option value="stream" {% if mode=='stream' %}selected{% endif %}>Live Niggunei Chabad Radio (downloaded music is the backup)</option>
   <option value="local" {% if mode=='local' %}selected{% endif %}>Only the downloaded music</option>
  </select><button>Save</button>
 </form>
</div>

<div class="card"><h2>Videos</h2>
 <p class="muted">A video plays on its date, then that day's photo shows for as long as the video lasted, repeating all day. The music is off that day. Videos are converted to 540p so the board can play them (10–25 minutes).</p>
 {% if jobs %}<table><tr><th>Working on</th><th>Status</th><th></th></tr>
 {% for j in jobs %}<tr><td>{{ j.name }}</td><td>{{ j.status }}</td><td>
  {% if j.status.startswith('done') or j.status.startswith('failed') %}<form method="post" action="/tools/job/clear"><input type="hidden" name="name" value="{{ j.name }}"><button class="small">Clear</button></form>{% endif %}</td></tr>{% endfor %}</table>{% endif %}
 <form method="post" action="/tools/video/add" enctype="multipart/form-data">
  <label>Add a new video: name it (letters, numbers, - _)</label><input name="name" placeholder="nigun" required>
  <label>Link (https, a direct download link)</label><input name="url" placeholder="https://...">
  <label>...or a file from this device</label><input type="file" name="file" accept="video/*">
  <label>Play it on this date (optional, you can schedule later)</label><input type="date" name="date">
  <button>Add video</button>
 </form>
 {% if library %}<h2 style="margin-top:18px">Saved videos</h2><table><tr><th>Name</th><th>Size</th><th>Schedule on a date</th><th></th></tr>
 {% for v in library %}<tr><td>{{ v.name }}</td><td>{{ v.mb }} MB</td>
  <td><form method="post" action="/tools/video/schedule" style="display:flex;gap:6px"><input type="hidden" name="name" value="{{ v.name }}"><input type="date" name="date" required><button class="small">Schedule</button></form></td>
  <td><form method="post" action="/tools/video/delete" onsubmit="return confirm('Delete this video and all its dates?')"><input type="hidden" name="name" value="{{ v.name }}"><button class="small danger">Delete</button></form></td></tr>{% endfor %}</table>{% endif %}
 {% if schedule %}<h2 style="margin-top:18px">Video days</h2><table><tr><th>Date</th><th>Video</th><th></th></tr>
 {% for s in schedule %}<tr><td>{{ s.date }}</td><td>{{ s.video }}</td>
  <td><form method="post" action="/tools/video/unschedule"><input type="hidden" name="date" value="{{ s.date }}"><button class="small danger">Remove</button></form></td></tr>{% endfor %}</table>{% endif %}
</div>

<div class="card"><h2>Own sound for a day</h2>
 <p class="muted">On that date this sound plays on a loop instead of the music. The photo shows as usual.</p>
 <form method="post" action="/tools/sound/add" enctype="multipart/form-data">
  <label>Date</label><input type="date" name="date" required>
  <label>Link (https, a direct download link)</label><input name="url" placeholder="https://...">
  <label>...or a sound file from this device</label><input type="file" name="file" accept="audio/*">
  <button>Add sound</button>
 </form>
 {% if sounds %}<table><tr><th>Date</th><th>File</th><th></th></tr>
 {% for s in sounds %}<tr><td>{{ s.date }}</td><td>{{ s.file }} ({{ s.mb }} MB)</td>
  <td><form method="post" action="/tools/sound/delete"><input type="hidden" name="date" value="{{ s.date }}"><button class="small danger">Remove</button></form></td></tr>{% endfor %}</table>{% endif %}
</div>

<div class="card"><h2>Friday settings</h2>
 <p class="muted">On Fridays the photos for Friday, Shabbos and Sunday take turns.</p>
 <form method="post" action="/tools/settings"><div class="row">
  <div><label>Seconds each photo stays up (1–60)</label><input name="flip" value="{{ cfg.FLIP_SECONDS }}" required></div>
  <div><label>Transition seconds (0 = instant, max 5)</label><input name="trans" value="{{ cfg.TRANSITION_SECONDS }}" required></div>
 </div><button>Save and restart slideshow</button></form>
</div>

<div class="card"><h2>Trusted computers</h2>
 <p class="muted">A trusted computer opens this page without a password (for a year). Adding or removing one needs the trust password.</p>
 {% if devs %}<table><tr><th>Name</th><th>Added</th><th>Last used</th><th></th></tr>
 {% for v in devs %}<tr><td>{{ v.name }}{% if v.this %} <span class="muted">(this computer)</span>{% endif %}</td><td>{{ v.added }}</td><td>{{ v.seen }}</td>
  <td><form method="post" action="/trust/revoke" style="display:flex;gap:6px"><input type="hidden" name="id" value="{{ v.id }}"><input type="password" name="trust_password" placeholder="trust password" required><button class="small danger">Remove</button></form></td></tr>{% endfor %}</table>
 {% else %}<p class="muted">No trusted computers yet.</p>{% endif %}
 {% if auth_kind != 'device' %}
 <form method="post" action="/trust"><div class="row">
  <div><label>Name for this computer</label><input name="name" value="My computer" maxlength="40"></div>
  <div><label>Trust password</label><input type="password" name="trust_password" required></div></div>
  <button>Trust this computer</button></form>
 {% endif %}
 {% if auth_kind == 'session' %}<form method="post" action="/logout" style="margin-top:8px"><button class="small danger">Sign out</button></form>{% endif %}
</div>

<div class="card"><h2>Test a date</h2>
 <p class="muted">Makes the frame act like another date for one hour (e.g. a Friday), then goes back by itself. Takes up to a minute to show.</p>
 <form method="post" action="/tools/test" style="display:inline"><label>Date to pretend</label><input type="date" name="date" required><button>Start test</button></form>
 {% if test %}<form method="post" action="/tools/test/end" style="display:inline"><button class="danger">End test now</button></form>{% endif %}
</div>
</body></html>
"""


@bp.route("/tools")
def tools():
    doc = [l for l in _read(DOCTOR_LOG).splitlines() if l][-4:]
    devs, auth_kind = auth.devices()
    return render_template_string(
        PAGE, msg=request.args.get("msg", ""), cat=request.args.get("cat", "ok"),
        today=date.today().isoformat(), plan=_today_plan(), temp=_temp(), test=_test_active(),
        doctor=doc, now=music_now(), mode=_read(MODE, "stream") or "stream",
        jobs=_jobs(), library=_library(), schedule=_schedule(), sounds=_sounds(), cfg=_settings(),
        devs=devs, auth_kind=auth_kind)


CARD = """
<div class="card"><h2>Tools</h2>
 <p style="color:#94a3b8;font-size:.9rem">🎵 {{ now.text }}{% if now.detail %}: {{ now.detail }}{% endif %}<br>
 Today: {{ plan }} &middot; CPU {{ temp }}°C</p>
 <a href="/tools"><button style="margin-top:10px">Videos, sounds, music &amp; settings &rarr;</button></a>
</div>
"""


@bp.app_context_processor
def _inject():
    """Adds the Tools card to the main photos page only. The card is rendered straight
    with Jinja, which doesn't run context processors, so this can't call itself."""
    if request.endpoint != "index":
        return {}
    try:
        card = current_app.jinja_env.from_string(CARD).render(now=music_now(), plan=_today_plan(), temp=_temp())
        return {"extras_card": card}
    except Exception:
        return {"extras_card": ""}


# ── actions ──────────────────────────────────────────────────────────────────
@bp.route("/tools/video/add", methods=["POST"])
def video_add():
    name = request.form.get("name", "").strip()
    url = request.form.get("url", "").strip()
    d = request.form.get("date", "").strip()
    f = request.files.get("file")
    if not NAME_RE.match(name):
        return _back("Name: use letters, numbers, - and _ (max 40).", "error")
    if os.path.exists(f"{LIB}/{name}.mp4") or os.path.exists(f"{JOBS}/{name}.status"):
        return _back(f"There is already a video or job called '{name}'.", "error")
    if d and not _date_ok(d):
        return _back("Bad date.", "error")
    if not (shutil.which("ffmpeg") and shutil.which("ffprobe")):
        return _back("ffmpeg isn't installed. Run as root on the frame: apt-get install ffmpeg", "error")
    if _busy():
        return _back("Another video is still being prepared. Wait until it says done.", "error")
    os.makedirs(JOBS, exist_ok=True)
    if f and f.filename:
        if _ext(f.filename) not in VIDEO_EXT:
            return _back("That doesn't look like a video file.", "error")
        src = f"{JOBS}/{name}.upload"
        f.save(src)
        _spawn(VIDEO_JOB, name, "file", src, d, BASE)
    elif url:
        if not _url_ok(url):
            return _back("The link must start with https:// and point to a public website.", "error")
        _spawn(VIDEO_JOB, name, "url", url, d, BASE)
    else:
        return _back("Give a link or choose a file.", "error")
    return _back(f"Started '{name}'. Watch its status below; it's safe to leave this page.")


@bp.route("/tools/video/schedule", methods=["POST"])
def video_schedule():
    name, d = request.form.get("name", ""), request.form.get("date", "")
    if not NAME_RE.match(name) or not os.path.exists(f"{LIB}/{name}.mp4"):
        return _back("No saved video with that name.", "error")
    if not _date_ok(d):
        return _back("Bad date.", "error")
    for f in os.listdir(VID):
        if f.rsplit(".", 1)[0] == d:
            os.remove(f"{VID}/{f}")
    os.symlink(f"library/{name}.mp4", f"{VID}/{d}.mp4")
    return _back(f"{name} will play on {d}.")


@bp.route("/tools/video/unschedule", methods=["POST"])
def video_unschedule():
    d = request.form.get("date", "")
    if _date_ok(d):
        for f in os.listdir(VID):
            if f.rsplit(".", 1)[0] == d and os.path.islink(f"{VID}/{f}"):
                os.remove(f"{VID}/{f}")
    return _back(f"{d} is a regular day again (the video stays saved).")


@bp.route("/tools/video/delete", methods=["POST"])
def video_delete():
    name = request.form.get("name", "")
    if not NAME_RE.match(name) or not os.path.exists(f"{LIB}/{name}.mp4"):
        return _back("No saved video with that name.", "error")
    for s in _schedule():
        if s["video"] == name:
            os.remove(f"{VID}/{s['date']}.mp4")
    os.remove(f"{LIB}/{name}.mp4")
    return _back(f"Deleted {name} and its dates.")


@bp.route("/tools/job/clear", methods=["POST"])
def job_clear():
    name = request.form.get("name", "")
    if NAME_RE.match(name) or re.match(r"^sound-\d{4}-\d{2}-\d{2}$", name):
        try:
            os.remove(f"{JOBS}/{name}.status")
        except OSError:
            pass
    return redirect(url_for("extras.tools"))


@bp.route("/tools/sound/add", methods=["POST"])
def sound_add():
    d = request.form.get("date", "").strip()
    url = request.form.get("url", "").strip()
    f = request.files.get("file")
    if not _date_ok(d):
        return _back("Pick a date.", "error")
    os.makedirs(AUDIO, exist_ok=True)
    if f and f.filename:
        ext = _ext(f.filename)
        if ext not in AUDIO_EXT:
            return _back("That doesn't look like a sound file (m4a, mp3, aac, ogg, wav, flac, opus).", "error")
        for old in os.listdir(AUDIO):
            if old.rsplit(".", 1)[0] == d:
                os.remove(f"{AUDIO}/{old}")
        f.save(f"{AUDIO}/{d}.{ext}")
        return _back(f"Sound saved for {d}.")
    if url:
        if not _url_ok(url):
            return _back("The link must start with https:// and point to a public website.", "error")
        for old in os.listdir(AUDIO):
            if old.rsplit(".", 1)[0] == d:
                os.remove(f"{AUDIO}/{old}")
        ext = _ext(urlparse(url).path)
        ext = ext if ext in AUDIO_EXT else "m4a"
        _spawn(SOUND_JOB, f"sound-{d}", url, f"{AUDIO}/{d}.{ext}", BASE)
        return _back(f"Downloading the sound for {d}. Watch the status under Videos.")
    return _back("Give a link or choose a file.", "error")


@bp.route("/tools/sound/delete", methods=["POST"])
def sound_delete():
    d = request.form.get("date", "")
    if _date_ok(d) and os.path.isdir(AUDIO):
        for f in os.listdir(AUDIO):
            if f.rsplit(".", 1)[0] == d:
                os.remove(f"{AUDIO}/{f}")
    return _back(f"Removed the sound for {d}.")


@bp.route("/tools/music/mode", methods=["POST"])
def music_mode():
    mode = request.form.get("mode", "")
    if mode not in ("stream", "local"):
        return _back("Bad choice.", "error")
    with open(MODE, "w") as f:
        f.write(mode + "\n")
    return _back("Saved. The music changes within about 20 seconds.")


@bp.route("/tools/settings", methods=["POST"])
def save_settings():
    try:
        flip = float(request.form.get("flip", ""))
        trans = float(request.form.get("trans", ""))
    except ValueError:
        return _back("Numbers only.", "error")
    if not (1 <= flip <= 60 and 0 <= trans <= 5):
        return _back("Seconds per photo: 1–60. Transition: 0–5.", "error")
    with open(SETTINGS, "w") as f:
        f.write(f"FLIP_SECONDS={flip:g}\nTRANSITION_SECONDS={trans:g}\n")
    ok = _restart("slideshow-display.service")
    return _back("Saved." + ("" if ok else " (Couldn't restart the slideshow; press 'Restart slideshow' or wait for the next reboot.)"),
                 "ok" if ok else "error")


@bp.route("/tools/test", methods=["POST"])
def test_start():
    d = request.form.get("date", "")
    if not _date_ok(d):
        return _back("Pick a date.", "error")
    with open(TEST, "w") as f:
        f.write(d + "\n")
    return _back(f"Test mode: acting like {d} for the next hour. It shows within a minute.")


@bp.route("/tools/test/end", methods=["POST"])
def test_end():
    try:
        os.remove(TEST)
    except OSError:
        pass
    return _back("Test mode ended. Back to the real date within a minute.")


@bp.route("/tools/restart", methods=["POST"])
def restart():
    what = request.form.get("what", "")
    unit = {"display": "slideshow-display.service", "music": "slideshow-music.service"}.get(what)
    if not unit:
        return _back("Unknown service.", "error")
    ok = _restart(unit)
    return _back(f"Restarted the {what}." if ok else "Couldn't restart (permission). Re-run the web installer.", "ok" if ok else "error")


@bp.after_app_request
def _cache_photos(resp):
    """The photo list shows every photo as a thumbnail (the full image). Let the browser
    keep them for 5 minutes instead of loading them all again on every visit."""
    if request.path.startswith("/image/") and resp.status_code == 200:
        resp.headers["Cache-Control"] = "private, max-age=300"
    return resp


# ── Sponsors editor (/tools/sponsors): edits slides/sponsors.json ─────────────
SLIDES = f"{BASE}/slides"
SPONSORS = f"{SLIDES}/sponsors.json"
HEB_MONTHS = ["Tishrei", "Cheshvan", "Kislev", "Teves", "Shvat", "Adar", "Adar I", "Adar II",
              "Nissan", "Iyar", "Sivan", "Tammuz", "Av", "Elul"]
MAX_TXT = 300
_MS = None


def _ms():
    """The frame's slide builder (for Hebrew dates), loaded from slides/make_slides.py."""
    global _MS
    if _MS is None:
        import importlib.util
        spec = importlib.util.spec_from_file_location("make_slides", f"{SLIDES}/make_slides.py")
        _MS = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(_MS)
    return _MS


def _clean(t, n=MAX_TXT):
    return " ".join(str(t or "").split())[:n]


def _lines(t, n=8):
    return [l for l in (_clean(x) for x in str(t or "").splitlines()) if l][:n]


def _sp_load():
    try:
        with open(SPONSORS) as f:
            d = json.load(f)
    except (OSError, ValueError):
        d = {}
    for k in ("days", "dates", "heb_days", "weeks", "heb_weeks", "months"):
        d.setdefault(k, {})
    d.setdefault("unassigned", []); d.setdefault("ads", [])
    d.setdefault("year", {"title": "Sponsors of the Year", "names": []})
    return d


def _sp_save(d):
    os.makedirs(SLIDES, exist_ok=True)
    if os.path.exists(SPONSORS):
        shutil.copy2(SPONSORS, SPONSORS + ".bak")     # one step of undo
    tmp = SPONSORS + ".tmp"
    with open(tmp, "w") as f:
        json.dump(d, f, indent=1, ensure_ascii=False)
    os.replace(tmp, SPONSORS)


def _sp_back(msg, cat="ok", day=""):
    return redirect(url_for("extras.sponsors", msg=msg, cat=cat, date=day))


def _heb_ok(k):
    return bool(re.match(r"^\d{1,2} [A-Za-z]+( I{1,2})?$", k or "")) and k.split(" ", 1)[1] in HEB_MONTHS


SP_PAGE = """
<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Sponsors</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:system-ui,sans-serif;background:#111;color:#eee;padding:20px;max-width:980px;margin:auto}
h1{font-size:1.6rem;margin-bottom:6px;color:#7dd3fc} a{color:#7dd3fc}
h2{font-size:1.1rem;margin:0 0 10px;color:#93c5fd}
.card{background:#1e293b;border-radius:10px;padding:16px;margin:16px 0}
label{display:block;margin:10px 0 4px;font-size:.85rem;color:#94a3b8}
input,textarea,select{width:100%;padding:8px 10px;border-radius:6px;border:1px solid #334155;background:#0f172a;color:#eee;font-size:.95rem;font-family:inherit}
textarea{min-height:60px}
button{background:#3b82f6;color:#fff;border:none;padding:9px 18px;border-radius:6px;cursor:pointer;font-size:.95rem;margin-top:10px}
.danger{background:#ef4444} .small{padding:4px 10px;font-size:.8rem;margin:0}
.flash{padding:10px 14px;border-radius:6px;margin:12px 0;background:#166534;color:#bbf7d0}
.flash.err{background:#7f1d1d;color:#fecaca}
table{width:100%;border-collapse:collapse;font-size:.9rem} td,th{padding:6px;border-bottom:1px solid #0f172a;text-align:left;vertical-align:top}
.muted{color:#94a3b8;font-size:.85rem} img.prev{width:100%;border-radius:8px;margin-top:10px}
</style></head><body>
<p><a href="/tools">&larr; Tools</a></p>
<h1>Sponsors</h1>
<p class="muted">The frame builds each day's slide from these. Changes show on the screen within a minute.
{% if not ready %}<br>⚠ The slide builder isn't installed on the frame yet.{% endif %}</p>
{% if msg %}<div class="flash {% if cat=='error' %}err{% endif %}">{{ msg }}</div>{% endif %}

<div class="card"><h2>A day</h2>
 <form method="get" action="/tools/sponsors"><label>Date</label>
  <div style="display:flex;gap:8px"><input type="date" name="date" value="{{ day }}" required><button class="small" style="margin:0">Open</button></div></form>
 {% if day %}
 <p class="muted" style="margin-top:8px">{{ day_label }} is <b>{{ heb }}</b>. One honor per line, e.g. "Yahrzeit of …", "Birthday of …", "In memory of …".
 With nothing in any box the slide says "in honor of Ohr Temimim students".</p>
 <form method="post" action="/tools/sponsors/day">
  <input type="hidden" name="date" value="{{ day }}">
  {% for k, txt in heb_boxes %}
  <label>Every year on <b>{{ k }}</b> (Hebrew date)</label><textarea name="heb::{{ k }}">{{ txt }}</textarea>
  {% endfor %}
  <label>Every year on <b>{{ md_label }}</b> (English date, for honors without a Hebrew date)</label><textarea name="md">{{ md_txt }}</textarea>
  <label>Only on <b>{{ day_label }}</b></label><textarea name="once">{{ once_txt }}</textarea>
  <button>Save day</button>
 </form>
 {% for i in range(n_pages) %}<img class="prev" src="/tools/sponsors/preview?date={{ day }}&page={{ i + 1 }}&v={{ stamp }}" alt="preview">{% endfor %}
 <p class="muted">Preview{% if n_pages > 1 %} ({{ n_pages }} slides, shown in turn){% endif %}. Takes a few seconds.</p>
 {% endif %}
</div>

<div class="card"><h2>Sponsors of the Year</h2>
 <form method="post" action="/tools/sponsors/year">
  <label>Heading</label><input name="title" value="{{ year.title }}" maxlength="60">
  <label>Names (one per line)</label><textarea name="names">{{ year.names|join('\\n') }}</textarea>
  <button>Save</button></form>
</div>

<div class="card"><h2>Sponsors of the Month (Hebrew months, every year)</h2>
 <p class="muted">"Adar" also covers Adar I and Adar II in a leap year, unless they have their own.</p>
 <table>{% for m in heb_months %}<tr><td style="width:110px">{{ m }}</td><td>
  <form method="post" action="/tools/sponsors/month" style="display:flex;gap:8px">
   <input type="hidden" name="name" value="{{ m }}">
   <input name="message" value="{{ months.get(m, {}).get('message', '') }}" placeholder="(no sponsor)" maxlength="300">
   <button class="small">Save</button></form></td></tr>{% endfor %}</table>
</div>

<div class="card"><h2>Sponsors of the Week</h2>
 <p class="muted">A week runs 7 days from its start, every year.</p>
 {% if weeks %}<table><tr><th>Starts every year on</th><th>Message</th><th></th></tr>
 {% for kind, k, label, v in weeks %}<tr><td>{{ label }}</td><td>{{ v.message }}</td><td>
  <form method="post" action="/tools/sponsors/week/delete"><input type="hidden" name="kind" value="{{ kind }}"><input type="hidden" name="key" value="{{ k }}"><button class="small danger">Remove</button></form></td></tr>{% endfor %}</table>{% endif %}
 <form method="post" action="/tools/sponsors/week">
  <label>Week starts on (pick this year's date)</label><input type="date" name="start" required>
  <label>Repeat every year by</label>
  <select name="by"><option value="heb">the Hebrew date</option><option value="md">the English date</option></select>
  <label>Message</label><input name="message" required maxlength="300">
  <button>Add / update week</button></form>
</div>

{% if unassigned or ads %}<div class="card"><h2>Not on a date yet</h2>
 <p class="muted">From the sheet's "Any dates" and "Advertisements". To show one, copy it into a day above.</p>
 <ul style="margin:8px 0 0 18px">{% for u in unassigned %}<li>{{ u }}</li>{% endfor %}{% for a in ads %}<li>Ad: {{ a }}</li>{% endfor %}</ul>
</div>{% endif %}
<p class="muted">The previous version is kept as sponsors.json.bak on the frame.</p>
</body></html>
"""


@bp.route("/tools/sponsors")
def sponsors():
    d = _sp_load()
    day = request.args.get("date", "") if _date_ok(request.args.get("date", "")) else ""
    ctx = dict(day=day, day_label="", heb="", heb_boxes=[], md_label="", md_txt="", once_txt="", n_pages=1)
    ready = os.path.exists(f"{SLIDES}/make_slides.py") and os.path.exists(f"{SLIDES}/template_blank.jpg")
    if day and ready:
        dd = datetime.strptime(day, "%Y-%m-%d").date()
        ms = _ms()
        keys = ms.heb_keys(dd)
        boxes = [(k, "\n".join(d["heb_days"].get(k, {}).get("honors", []))) for k in keys
                 if k == keys[0] or d["heb_days"].get(k)]
        md = dd.strftime("%m-%d")
        try:
            data = dict(d)
            s, w = ms.week_for(dd, data)
            n_pages = len(ms.pages(ms.honors_for(dd, data), bool(w or ms.month_entry(d["months"], ms.heb_month(dd)[0]))))
        except Exception:
            n_pages = 1
        ctx.update(day_label=f"{dd.strftime('%B')} {dd.day}, {dd.year}", heb=ms.heb_date(dd), heb_boxes=boxes,
                   md_label=f"{dd.strftime('%B')} {dd.day}",
                   md_txt="\n".join(d["days"].get(md, {}).get("honors", [])),
                   once_txt="\n".join(d["dates"].get(day, {}).get("honors", [])), n_pages=n_pages)
    try:
        stamp = int(os.path.getmtime(SPONSORS))
    except OSError:
        stamp = 0
    weeks = [("md", k, datetime.strptime("2000-" + k, "%Y-%m-%d").strftime("%B %-d"), v)
             for k, v in sorted(d["weeks"].items()) if re.match(r"^\d\d-\d\d$", k)]
    weeks += [("heb", k, k + " (Hebrew date)", v) for k, v in d["heb_weeks"].items()]
    return render_template_string(SP_PAGE, msg=request.args.get("msg", ""), cat=request.args.get("cat", "ok"),
                                  year=d["year"], months=d["months"], heb_months=HEB_MONTHS, weeks=weeks,
                                  unassigned=d["unassigned"], ads=d["ads"], stamp=stamp, ready=ready, **ctx)


@bp.route("/tools/sponsors/day", methods=["POST"])
def sponsors_day():
    day = request.form.get("date", "")
    if not _date_ok(day):
        return _sp_back("Pick a date.", "error")
    d = _sp_load()
    for name in request.form:
        if name.startswith("heb::"):
            k = name[5:]
            if not _heb_ok(k):
                continue
            hs = _lines(request.form.get(name))
            if hs:
                d["heb_days"][k] = {"honors": hs}
            else:
                d["heb_days"].pop(k, None)
    for box, table, key in (("md", "days", day[5:]), ("once", "dates", day)):
        hs = _lines(request.form.get(box))
        if hs:
            d[table][key] = {"honors": hs}
        else:
            d[table].pop(key, None)
    _sp_save(d)
    return _sp_back("Saved.", day=day)


@bp.route("/tools/sponsors/year", methods=["POST"])
def sponsors_year():
    names = [_clean(l, 100) for l in request.form.get("names", "").splitlines()]
    d = _sp_load()
    d["year"] = {"title": _clean(request.form.get("title", ""), 60) or "Sponsors of the Year",
                 "names": [n for n in names if n][:6]}
    _sp_save(d)
    return _sp_back("Saved the Sponsors of the Year.")


@bp.route("/tools/sponsors/month", methods=["POST"])
def sponsors_month():
    name = request.form.get("name", "")
    if name not in HEB_MONTHS:
        return _sp_back("Unknown month.", "error")
    msg = _clean(request.form.get("message", ""))
    d = _sp_load()
    if msg:
        d["months"][name] = {"donor": "", "message": msg}
    else:
        d["months"].pop(name, None)
    _sp_save(d)
    return _sp_back(f"Saved {name}.")


@bp.route("/tools/sponsors/week", methods=["POST"])
def sponsors_week():
    start = request.form.get("start", "")
    msg = _clean(request.form.get("message", ""))
    if not _date_ok(start) or not msg:
        return _sp_back("Give the start date and a message.", "error")
    d = _sp_load()
    if request.form.get("by") == "heb" and os.path.exists(f"{SLIDES}/make_slides.py"):
        k = _ms().heb_keys(datetime.strptime(start, "%Y-%m-%d").date())[0]
        d["heb_weeks"][k] = {"donor": "", "message": msg}
    else:
        k = start[5:]
        d["weeks"][k] = {"donor": "", "message": msg}
    _sp_save(d)
    return _sp_back(f"Saved the week starting {k}.")


@bp.route("/tools/sponsors/week/delete", methods=["POST"])
def sponsors_week_delete():
    kind, k = request.form.get("kind", ""), request.form.get("key", "")
    table = {"md": "weeks", "heb": "heb_weeks"}.get(kind)
    d = _sp_load()
    if table and k in d[table]:
        del d[table][k]
        _sp_save(d)
        return _sp_back(f"Removed the week starting {k}.")
    return _sp_back("Not found.", "error")


@bp.route("/tools/sponsors/preview")
def sponsors_preview():
    from flask import send_file
    day = request.args.get("date", "")
    try:
        page = max(1, min(9, int(request.args.get("page", "1"))))
    except ValueError:
        page = 1
    if not _date_ok(day) or not os.path.exists(f"{SLIDES}/make_slides.py"):
        return "", 404
    os.makedirs(JOBS, exist_ok=True)
    out = f"{JOBS}/preview.jpg"
    try:
        r = subprocess.run([sys.executable, f"{SLIDES}/make_slides.py", "--date", day, "--out", out],
                           capture_output=True, timeout=90)
    except subprocess.TimeoutExpired:
        return "preview took too long", 504
    files = [l for l in r.stdout.decode().splitlines() if l.strip()]
    if r.returncode != 0 or len(files) < page or not os.path.exists(files[page - 1]):
        return "couldn't build the preview: " + r.stderr.decode("utf-8", "replace")[-300:], 500
    resp = send_file(files[page - 1], mimetype="image/jpeg")
    resp.headers["Cache-Control"] = "no-store"
    return resp
