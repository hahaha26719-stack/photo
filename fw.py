"""Firewall sync: rebuilds per-user chains and the 'authed' ipset from the DB."""
import os
import subprocess
import threading

_lock = threading.Lock()
RULES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "rules.sh")


def _run(*args):
    return subprocess.run(args, check=False, capture_output=True, text=True)


def hooks_ok():
    """True if our jumps are still first (Tailscale can re-insert its own above them)."""
    checks = [("filter", "INPUT"), ("filter", "FORWARD"), ("nat", "PREROUTING")]
    for table, chain in checks:
        lines = [l for l in _run("iptables", "-t", table, "-S", chain).stdout.splitlines()
                 if l.startswith("-A")]
        if not lines or "PORTAL_" not in lines[0]:
            return False
    return True


def reapply_base():
    with _lock:
        _run("bash", RULES)


def sync(users, sessions):
    """users: {user_id: [blocked domains]}; sessions: [(ip, user_id)]."""
    with _lock:
        _run("ipset", "flush", "authed")
        _run("iptables", "-F", "PORTAL_USERS")
        for line in _run("iptables", "-S").stdout.splitlines():
            if line.startswith("-N pu_"):
                uid = line.split()[1][3:]
                if uid.isdigit() and int(uid) not in users:
                    _run("iptables", "-F", f"pu_{uid}")
                    _run("iptables", "-X", f"pu_{uid}")
        for uid, domains in users.items():
            chain = f"pu_{uid}"
            _run("iptables", "-N", chain)
            _run("iptables", "-F", chain)
            for d in domains:
                for port in ("80", "443"):
                    _run("iptables", "-A", chain, "-p", "tcp", "--dport", port,
                         "-m", "string", "--algo", "bm", "--string", d,
                         "-j", "REJECT", "--reject-with", "tcp-reset")
        for ip, uid in sessions:
            if uid in users:
                _run("ipset", "add", "authed", ip, "-exist")
                _run("iptables", "-A", "PORTAL_USERS", "-s", ip, "-j", f"pu_{uid}")
