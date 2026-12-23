"""Firewall sync: rebuilds per-user chains and the 'authed' ipset from the DB."""
import subprocess
import threading

_lock = threading.Lock()


def _run(*args):
    subprocess.run(args, check=False, capture_output=True)


def sync(users, sessions):
    """users: {user_id: [blocked domains]}; sessions: [(ip, user_id)]."""
    with _lock:
        _run("ipset", "flush", "authed")
        _run("iptables", "-F", "USERS")
        # Remove chains of users that no longer exist.
        out = subprocess.run(["iptables", "-S"], capture_output=True, text=True).stdout
        for line in out.splitlines():
            if line.startswith("-N u_"):
                uid = line.split()[1][2:]
                if uid.isdigit() and int(uid) not in users:
                    _run("iptables", "-F", f"u_{uid}")
                    _run("iptables", "-X", f"u_{uid}")
        for uid, domains in users.items():
            chain = f"u_{uid}"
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
                _run("iptables", "-A", "USERS", "-s", ip, "-j", f"u_{uid}")
