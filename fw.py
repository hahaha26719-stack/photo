"""Firewall sync: rebuilds per-user chains and the 'authed' ipset from the DB."""
import os
import subprocess
import threading

_lock = threading.Lock()
RULES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "rules.sh")
ALLOWED_MARK = "0x100/0x100"
# Client packets let through before a connection must have shown an allowed site name.
# Covers SYN, ACK and a ClientHello split over 2-3 packets.
HELLO_PACKETS = "0:5"


def _run(*args):
    return subprocess.run(args, check=False, capture_output=True, text=True)


def hooks_ok():
    """True if our jumps are still first (Tailscale can re-insert its own above them)."""
    for table, chain in [("filter", "INPUT"), ("filter", "FORWARD"), ("nat", "PREROUTING")]:
        lines = [l for l in _run("iptables", "-t", table, "-S", chain).stdout.splitlines()
                 if l.startswith("-A")]
        if not lines or "PORTAL_" not in lines[0]:
            return False
    return True


def dns_ok(ip):
    """True if the device asked the portal DNS within DNS_GRACE."""
    return _run("ipset", "test", "dnsseen", ip).returncode == 0


def reapply_base():
    with _lock:
        _run("sh", RULES)


def _web(chain, *rest):
    _run("iptables", "-A", chain, "-p", "tcp", "-m", "multiport", "--dports", "80,443", *rest)


def _blocklist(chain, domains):
    for d in domains:
        _web(chain, "-m", "string", "--algo", "bm", "--string", d,
             "-j", "REJECT", "--reject-with", "tcp-reset")


def _allowlist(chain, domains):
    # Connection already showed an allowed site name -> allowed.
    _run("iptables", "-A", chain, "-m", "connmark", "--mark", ALLOWED_MARK, "-j", "RETURN")
    for d in domains:
        _web(chain, "-m", "string", "--algo", "bm", "--string", d,
             "-j", "CONNMARK", "--set-mark", ALLOWED_MARK)
    _run("iptables", "-A", chain, "-m", "connmark", "--mark", ALLOWED_MARK, "-j", "RETURN")
    # Let the handshake and site name through so it can be checked; nothing after that.
    _web(chain, "-m", "connbytes", "--connbytes", HELLO_PACKETS,
         "--connbytes-dir", "original", "--connbytes-mode", "packets", "-j", "RETURN")
    _run("iptables", "-A", chain, "-p", "tcp", "-j", "REJECT", "--reject-with", "tcp-reset")
    _run("iptables", "-A", chain, "-j", "REJECT")


def sync(users, sessions):
    """users: {user_id: (mode, [domains])}; sessions: [(ip, user_id)]."""
    with _lock:
        _run("ipset", "flush", "authed")
        _run("iptables", "-F", "PORTAL_USERS")
        for line in _run("iptables", "-S").stdout.splitlines():
            if line.startswith("-N pu_"):
                uid = line.split()[1][3:]
                if uid.isdigit() and int(uid) not in users:
                    _run("iptables", "-F", f"pu_{uid}")
                    _run("iptables", "-X", f"pu_{uid}")
        for uid, (mode, domains) in users.items():
            chain = f"pu_{uid}"
            _run("iptables", "-N", chain)
            _run("iptables", "-F", chain)
            (_allowlist if mode == "allow" else _blocklist)(chain, domains)
        for ip, uid in sessions:
            if uid in users:
                _run("ipset", "add", "authed", ip, "-exist")
                _run("iptables", "-A", "PORTAL_USERS", "-s", ip, "-j", f"pu_{uid}")
