#!/usr/bin/env python3
"""Plug extras.py into /opt/slideshow/app.py. Safe to run again (does nothing the second time).

  1. registers the login (auth.py) and the extras (the /tools page) just before `def _serve():`
  2. shows a "Tools" summary card on the main page, right before the Upload card
The original code is otherwise untouched. If extras.py or auth.py can't load, the page
is switched off (503) instead of being served without the login.
"""
import ast
import shutil
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "/opt/slideshow/app.py"
src = open(path).read()

REGISTER = '''try:
    from extras import bp as _extras_bp
    from auth import bp as _auth_bp
    app.register_blueprint(_auth_bp)      # login: must be registered, or nothing is served
    app.register_blueprint(_extras_bp)
except Exception as _e:                   # fail closed: never serve the pages without the login
    print("extras/auth not loaded:", _e, flush=True)

    @app.before_request
    def _locked_down():
        return ("The web page is switched off because its login failed to load. "
                "See /var/log/slideshow/web-error.log", 503)

'''
CARD = "{{ extras_card|safe }}\n\n<!-- UPLOAD -->"

changed = False
if "_extras_bp" not in src:
    if src.count("def _serve():") != 1:
        sys.exit("patch_app: couldn't find 'def _serve():' exactly once; nothing changed")
    src = src.replace("def _serve():", REGISTER + "def _serve():")
    changed = True
if "extras_card" not in src:
    if src.count("<!-- UPLOAD -->") != 1:
        sys.exit("patch_app: couldn't find '<!-- UPLOAD -->' exactly once; nothing changed")
    src = src.replace("<!-- UPLOAD -->", CARD)
    changed = True

ast.parse(src)                    # never write a file that doesn't compile
if changed:
    shutil.copy2(path, path + ".bak-before-tools")
    open(path, "w").write(src)
    print("app.py patched (backup: app.py.bak-before-tools)")
else:
    print("app.py already patched")
