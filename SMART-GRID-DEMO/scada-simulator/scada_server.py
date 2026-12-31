#!/usr/bin/env python3
"""
SCADA master simulator (IEC 60870-5-104 client) for one or more RTUs, with
application-level primary/backup link failover.

Network model
-------------
The SCADA has a single service IP (192.168.200.1) mounted on whichever NIC is
active (eth1 = primary via dc1, eth2 = backup via dc2). Every RTU has its own
address, reached through the PE gateway:

  RTU1  192.168.200.20  (ACCESS1-1)
  RTU2  192.168.200.10  (ACCESS1-3)

There is one TCP session, and one thread, per RTU. They all share the service
IP, so the active link is a common decision taken by class Link:

  1. A session detects loss-of-keepalive (TESTFR timeout, TCP reset, or send
     error) and retries.
  2. When it considers the active link lost it asks for a move. The move is
     refused while another RTU has a working session: that link is fine and the
     problem is on the side of the RTU that is asking.
  3. Otherwise ./failover.sh <new_iface> moves the service IP and emits a
     gratuitous ARP, and all the sessions reopen from there (SO_BINDTODEVICE).

This file is the SCADA side. rtu_responder.py and unoq/quadro/scada/rtu_quadro.py
are the RTU side. iec104.py has the framing.

Failover requirements (CAP_NET_ADMIN / root):
  - The script needs to run `ip addr {add,del}` and `arping`. In
    containerlab the default linux kind runs as root, so this is fine.
"""

import argparse
import errno
import os
import socket
import struct
import subprocess
import sys
import threading
import time

from iec104 import (
    U_STARTDT_ACT, U_STARTDT_CON,
    U_TESTFR_ACT, U_TESTFR_CON,
    build_s_frame, build_u_frame,
    parse_asdu_measured_float, parse_asdu_single_point, parse_frame,
)

# --- Defaults; override via CLI flags or env --------------------------------

# RTUs to poll: "NAME=IP,NAME=IP". SCADA_RTU_IP (a single RTU) is still accepted.
DEFAULT_RTUS       = (os.environ.get("SCADA_RTUS") or os.environ.get("SCADA_RTU_IP")
                      or "RTU1=192.168.200.20,RTU2=192.168.200.10")
DEFAULT_RTU_PORT   = int(os.environ.get("SCADA_RTU_PORT", "2404"))
DEFAULT_PRIMARY    = os.environ.get("SCADA_PRIMARY_IF",  "eth1")
DEFAULT_BACKUP     = os.environ.get("SCADA_BACKUP_IF",   "eth2")
DEFAULT_SVC_IP     = os.environ.get("SCADA_SVC_IP",      "192.168.200.1")
DEFAULT_SVC_CIDR   = int(os.environ.get("SCADA_SVC_CIDR", "29"))
DEFAULT_FAILOVER   = os.environ.get("SCADA_FAILOVER_SH",
                                    os.path.join(os.path.dirname(__file__), "failover.sh"))
# RTU subnet routes (comma separated): must point to the PE gateway that carries the L3VPN to the RTU.
# Applied at startup and again after every interface failover so the kernel
# routing table is always consistent regardless of which NIC is active.
DEFAULT_RTU_SUBNET = os.environ.get("SCADA_RTU_SUBNET", "192.168.200.16/29,192.168.200.8/29")
DEFAULT_GW         = os.environ.get("SCADA_GW",         "192.168.200.2")

# IEC 104 timers (defaults in seconds; spec defaults are t0=30, t1=15, t2=10, t3=20)
T1_TIMEOUT  = float(os.environ.get("SCADA_T1", "15"))  # ack/U-frame response timeout
T3_INTERVAL = float(os.environ.get("SCADA_T3", "20"))  # TESTFR keepalive interval
CONNECT_TIMEOUT = float(os.environ.get("SCADA_T0", "10"))


def log(msg: str, rtu: str = "") -> None:
    """One line per event. With an RTU name the line is tagged "[RTU1]": the
    dashboard (lib/scada.js) uses the tag to tell the sessions apart."""
    tag = f"[{rtu}] " if rtu else ""
    # single write: lines from different threads must not mix
    sys.stdout.write(f"[{time.strftime('%H:%M:%S')}] SCADA {tag}{msg}\n")
    sys.stdout.flush()


def parse_rtus(text: str) -> list:
    """"RTU1=192.168.200.20,RTU2=192.168.200.10" -> [(name, ip), ...].
    An entry without a name takes RTU<position>."""
    rtus = []
    for n, item in enumerate((x.strip() for x in text.split(",") if x.strip()), 1):
        name, sep, ip = item.partition("=")
        rtus.append((name.strip(), ip.strip()) if sep else (f"RTU{n}", item))
    if not rtus or any(not n or not ip for n, ip in rtus) or len({n for n, _ in rtus}) != len(rtus):
        raise ValueError(f"invalid RTU list: {text!r}")
    return rtus


def run_failover_script(script: str, iface: str) -> bool:
    """Invoke failover.sh <iface>. Returns True on success."""
    try:
        result = subprocess.run(
            [script, iface],
            capture_output=True, text=True, timeout=10,
        )
    except (FileNotFoundError, subprocess.TimeoutExpired) as e:
        log(f"failover.sh failed: {e}")
        return False
    if result.returncode != 0:
        log(f"failover.sh rc={result.returncode} stderr={result.stderr.strip()}")
        return False
    if result.stdout.strip():
        log(f"failover.sh: {result.stdout.strip()}")
    return True


def ensure_routes(rtu_subnets: str, gateway: str) -> None:
    for subnet in (x.strip() for x in rtu_subnets.split(",")):
        if subnet:
            ensure_route(subnet, gateway)


def ensure_route(rtu_subnet: str, gateway: str) -> None:
    """Add (or replace) the static route to the RTU subnet via the PE gateway.

    Uses 'ip route replace' which is idempotent: it succeeds whether the
    route already exists or not, and overwrites any stale entry with the
    same destination.  Called:
      - at startup, before the first connection attempt
      - after every interface failover, so the new NIC binding also has
        a working path to the RTU subnet

    The gateway (192.168.200.2) is the PE router's VPRN interface in the
    SCADA subnet; the L3VPN backbone then carries traffic onward to the RTU.
    """
    try:
        result = subprocess.run(
            ["ip", "route", "replace", rtu_subnet, "via", gateway],
            capture_output=True, text=True, timeout=5,
        )
        if result.returncode == 0:
            log(f"route: {rtu_subnet} via {gateway} — OK")
        else:
            log(f"route: ip route replace failed rc={result.returncode} "
                f"stderr={result.stderr.strip()}")
    except (FileNotFoundError, subprocess.TimeoutExpired) as e:
        log(f"route: ip route replace error: {e}")


def open_bound_socket(local_iface: str, remote_ip: str, remote_port: int) -> socket.socket:
    """Open a TCP socket bound to a specific interface via SO_BINDTODEVICE."""
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
    # SO_BINDTODEVICE forces egress out of `local_iface` regardless of the
    # routing table — this is what makes "active link" deterministic when
    # the same service IP is configured on multiple interfaces.
    try:
        s.setsockopt(socket.SOL_SOCKET, 25, local_iface.encode() + b"\0")  # 25 = SO_BINDTODEVICE
    except PermissionError:
        log("SO_BINDTODEVICE needs root / CAP_NET_RAW — egress NIC is not pinned")
    except OSError as e:
        # Non-Linux (e.g. macOS smoke test) — option not supported, fall back to routing.
        log(f"SO_BINDTODEVICE unsupported on this OS ({e.errno}) — relying on routing")
    s.settimeout(CONNECT_TIMEOUT)
    s.connect((remote_ip, remote_port))
    s.settimeout(None)
    return s


def send_with_timeout(sock: socket.socket, data: bytes, timeout: float) -> None:
    sock.settimeout(timeout)
    try:
        sock.sendall(data)
    finally:
        sock.settimeout(None)


def recv_one_frame(sock: socket.socket, buf: bytearray, deadline: float) -> tuple:
    """Read until one full APDU is in buf. Returns (kind, fields, payload_bytes)."""
    while True:
        try:
            kind, fields, total = parse_frame(bytes(buf))
        except ValueError as e:
            raise ConnectionError(f"framing error: {e}")
        if kind is not None:
            payload = bytes(buf[:total])
            del buf[:total]
            return kind, fields, payload
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("frame read timeout")
        sock.settimeout(remaining)
        try:
            chunk = sock.recv(4096)
        except socket.timeout:
            # socket.timeout is not always TimeoutError on Python < 3.10.
            raise TimeoutError("frame read timeout")
        if not chunk:
            raise ConnectionError("peer closed")
        buf += chunk


class SessionFailed(Exception):
    """Raised when the current TCP session is unhealthy and we should retry."""


def run_session(local_iface: str, rtu_ip: str, rtu_port: int, name: str = "",
                on_up=lambda: True, still_valid=lambda: True) -> None:
    """One end-to-end session on a given interface. Always ends with SessionFailed.

    on_up() is called when the session is established; still_valid() is polled
    while it runs. When either returns False the service IP has moved to the
    other NIC: this session cannot work any more and is closed."""
    def say(msg: str) -> None:
        log(msg, name)

    say(f"connecting via {local_iface} -> {rtu_ip}:{rtu_port}")
    try:
        sock = open_bound_socket(local_iface, rtu_ip, rtu_port)
    except (ConnectionError, socket.timeout, OSError) as e:
        raise SessionFailed(f"TCP connect failed: {e}")
    say(f"TCP up on {local_iface}; sending STARTDT")

    buf = bytearray()
    send_seq = 0
    recv_seq = 0
    unacked_in = 0
    K_ACK = 8

    # --- STARTDT handshake ---
    # OSError also covers ENETUNREACH/EHOSTUNREACH, which are not ConnectionError
    try:
        send_with_timeout(sock, build_u_frame(U_STARTDT_ACT), T1_TIMEOUT)
        kind, fields, _ = recv_one_frame(sock, buf, time.monotonic() + T1_TIMEOUT)
    except OSError as e:
        sock.close()
        raise SessionFailed(f"STARTDT handshake failed: {e}")
    if kind != "U" or fields["function"] != U_STARTDT_CON:
        sock.close()
        raise SessionFailed(f"expected STARTDT_CON, got {kind} {fields}")
    if not on_up():
        sock.close()
        raise SessionFailed("link moved")
    say("STARTDT_CON received — session up")

    last_keepalive_sent = time.monotonic()
    awaiting_testfr_con = False
    testfr_deadline = 0.0

    try:
        while True:
            now = time.monotonic()
            if not still_valid():
                raise SessionFailed("link moved")

            # T3: send TESTFR_ACT periodically if idle
            if not awaiting_testfr_con and (now - last_keepalive_sent) >= T3_INTERVAL:
                try:
                    send_with_timeout(sock, build_u_frame(U_TESTFR_ACT), T1_TIMEOUT)
                except OSError as e:
                    raise SessionFailed(f"TESTFR send failed: {e}")
                awaiting_testfr_con = True
                testfr_deadline = now + T1_TIMEOUT
                last_keepalive_sent = now
                say("-> RTU TESTFR_ACT (keepalive)")

            # T1: TESTFR_CON must arrive within T1_TIMEOUT
            if awaiting_testfr_con and now > testfr_deadline:
                raise SessionFailed("TESTFR_CON not received within T1")

            # Receive next frame with a short deadline so we can run timers
            short_deadline = min(now + 0.5,
                                 testfr_deadline if awaiting_testfr_con else now + T3_INTERVAL)
            try:
                kind, fields, _ = recv_one_frame(sock, buf, short_deadline)
            except TimeoutError:
                continue
            except ConnectionError as e:
                raise SessionFailed(f"recv: {e}")

            if kind == "U":
                fn = fields["function"]
                if fn == U_TESTFR_CON:
                    awaiting_testfr_con = False
                    say("<- RTU TESTFR_CON")
                elif fn == U_TESTFR_ACT:
                    sock.sendall(build_u_frame(U_TESTFR_CON))
                else:
                    say(f"<- RTU U fn=0x{fn:02x}")

            elif kind == "S":
                # RTU acked some of our I-frames; nothing to track on master side.
                pass

            elif kind == "I":
                recv_seq = (fields["send_seq"] + 1) & 0x7FFF
                unacked_in += 1
                meas = parse_asdu_measured_float(fields["asdu"])
                point = parse_asdu_single_point(fields["asdu"])
                if meas is not None:
                    say(f"<- RTU I send={fields['send_seq']} ioa={meas['ioa']} "
                        f"val={meas['value']:.3f} q=0x{meas['quality']:02x}")
                elif point is not None:
                    say(f"<- RTU I send={fields['send_seq']} ioa={point['ioa']} "
                        f"breaker={'closed' if point['on'] else 'open'} q=0x{point['quality']:02x}")
                else:
                    say(f"<- RTU I send={fields['send_seq']} (unhandled ASDU type)")
                if unacked_in >= K_ACK:
                    sock.sendall(build_s_frame(recv_seq))
                    unacked_in = 0
    except OSError as e:   # any network error ends the session, never the program
        raise SessionFailed(f"network error: {e}")
    finally:
        try:
            sock.close()
        except OSError:
            pass


def _is_transient_connect_error(msg: str) -> bool:
    """Return True if the session failure looks like a transient routing/reachability
    glitch that is worth retrying on the PRIMARY before committing to failover.

    Patterns matched (all case-insensitive):
      - EHOSTUNREACH  (errno 113): no route to host — kernel routing table not ready
      - ENETUNREACH   (errno 101): network unreachable — same root cause
      - timed out                : connect timeout — link may just be warming up
    """
    msg_lower = msg.lower()
    return (
        "host is unreachable" in msg_lower or   # EHOSTUNREACH (errno 113)
        "ehostunreach" in msg_lower or
        "network is unreachable" in msg_lower or  # ENETUNREACH  (errno 101), glibc
        "network unreachable" in msg_lower or     # the same with musl (Alpine, the SCADA container)
        "enetunreach" in msg_lower or
        "timed out" in msg_lower                  # connect timeout
    )


class Link:
    """The active link (NIC + service IP), shared by the sessions of all the RTUs."""

    def __init__(self, args, names):
        self.args = args
        self.names = set(names)    # all the RTUs
        self.given_up = set()      # RTUs that ran out of attempts on the active link
        self.interfaces = [args.primary_if, args.backup_if]
        self.active_idx = 0
        self.generation = 0        # changes at every move
        self.up = set()            # RTUs with a session established on the active link
        self.lock = threading.RLock()

    def current(self) -> tuple:
        with self.lock:
            return self.active_idx, self.interfaces[self.active_idx], self.generation

    def session_up(self, name: str, generation: int) -> bool:
        with self.lock:
            if generation != self.generation:
                return False
            self.up.add(name)
            self.given_up.discard(name)
            return True

    def session_down(self, name: str) -> None:
        with self.lock:
            self.up.discard(name)

    def routes(self) -> None:
        if not self.args.no_route:
            with self.lock:
                ensure_routes(self.args.rtu_subnet, self.args.gateway)

    def place_service_ip(self, idx: int) -> bool:
        return (self.args.no_failover_script
                or run_failover_script(self.args.failover_script, self.interfaces[idx]))

    def move(self, name: str, generation: int, idx: int, reason: str) -> bool:
        """Move everything to interfaces[idx], once every RTU has given up on the active
        link: one that is working, or still trying, keeps it where it is. An unreachable
        RTU therefore cannot take the link away from another that is connecting.
        True if the caller must reconnect on a different link."""
        with self.lock:
            if generation != self.generation:
                return True        # another RTU has already moved the link
            if self.up:
                log(f"{reason}, but {', '.join(sorted(self.up))} is working on "
                    f"{self.interfaces[self.active_idx]} — link not moved", name)
                return False
            self.given_up.add(name)
            trying = self.names - self.given_up
            if trying:
                log(f"{reason}, but {', '.join(sorted(trying))} is still trying on "
                    f"{self.interfaces[self.active_idx]} — link not moved", name)
                return False
            log(reason, name)
            if not self.place_service_ip(idx):
                log("failover script failed — staying on the same link", name)
                return False
            self.active_idx = idx
            self.generation += 1
            self.given_up.clear()
            # The kernel may have purged the routes of the old NIC.
            self.routes()
            return True


def rtu_loop(name: str, ip: str, link: Link, args, stop: threading.Event) -> None:
    """Keep the session with one RTU alive, forever.

    Failover policy: a working session on the backup is never interrupted, but after
    --backup-retries failed attempts there we go back to the primary, so an outage of
    the RTUs (not of the line) recovers by itself on the preferred path.
    Manual failback: run  failover.sh <primary-if>  inside the container, then
    restart this process."""
    transient_fails = 0     # consecutive transient connect failures on the primary
    backup_fails = 0        # consecutive failed attempts on the backup
    seen_generation = None

    while not stop.is_set():
        idx, iface, generation = link.current()
        if generation != seen_generation:
            transient_fails = backup_fails = 0
            seen_generation = generation
        try:
            run_session(iface, ip, args.rtu_port, name,
                        on_up=lambda: link.session_up(name, generation),
                        still_valid=lambda: link.current()[2] == generation and not stop.is_set())
            raise SessionFailed("session ended unexpectedly")
        except SessionFailed as e:
            err = str(e)
        finally:
            link.session_down(name)
        if stop.is_set():
            return
        log(f"session on {iface} failed: {err}", name)
        if link.current()[2] != generation:
            continue                       # the link has moved: reconnect at once
        connect_failed = "TCP connect failed" in err

        if idx == 0:
            # EHOSTUNREACH / ENETUNREACH / timeout on the primary usually means the
            # kernel route isn't ready yet (startup race) or the L3VPN path is
            # momentarily down. Retry up to --primary-retries times before asking for
            # the backup. Hard failures (reset, STARTDT/TESTFR timeout) ask at once.
            if connect_failed and _is_transient_connect_error(err):
                transient_fails += 1
            else:
                transient_fails = args.primary_retries
            if transient_fails < args.primary_retries:
                log(f"primary {iface}: transient connect error "
                    f"({transient_fails}/{args.primary_retries}) — retrying in {args.retry_delay}s", name)
                link.routes()              # in case they were lost after a link flap
            else:
                if link.move(name, generation, 1,
                             f"primary {iface} failed — failing over to backup {link.interfaces[1]}"):
                    continue
                transient_fails = 0        # refused: start counting again
        else:
            backup_fails = backup_fails + 1 if connect_failed else 0
            if backup_fails >= args.backup_retries:
                if link.move(name, generation, 0,
                             f"backup {iface}: {backup_fails} failed attempts — "
                             f"returning to primary {link.interfaces[0]}"):
                    continue
                backup_fails = 0
            else:
                log(f"backup {iface} session lost — retrying in {args.retry_delay}s "
                    f"(manual failback: run 'failover.sh {link.interfaces[0]}' + restart)", name)
        stop.wait(args.retry_delay)


def main() -> int:
    ap = argparse.ArgumentParser(description="SCADA IEC 104 client with primary/backup failover")
    ap.add_argument("--rtus", "--rtu-ip", default=DEFAULT_RTUS,
                    help="RTUs to poll, NAME=IP separated by commas (default: %(default)s)")
    ap.add_argument("--rtu-port", type=int, default=DEFAULT_RTU_PORT)
    ap.add_argument("--primary-if", default=DEFAULT_PRIMARY)
    ap.add_argument("--backup-if", default=DEFAULT_BACKUP)
    ap.add_argument("--failover-script", default=DEFAULT_FAILOVER)
    ap.add_argument("--no-failover-script", action="store_true",
                    help="Don't invoke failover.sh; only rebind the socket. "
                         "Use this when the IP is already on both NICs.")
    ap.add_argument("--retry-delay", type=float, default=3.0,
                    help="Seconds to wait after a session fails before retrying")
    ap.add_argument("--primary-retries", type=int, default=5,
                    help="Max consecutive transient-connect failures on the primary "
                         "before committing to permanent failover (default: 5). "
                         "Hard failures (TCP reset, STARTDT timeout) always "
                         "trigger immediate failover regardless of this value.")
    ap.add_argument("--backup-retries", type=int, default=2,
                    help="Consecutive failed attempts on the backup before going back to "
                         "the primary (default: 2). Without this an outage of the RTU itself "
                         "would strand the session on a backup path that may not be usable.")
    ap.add_argument("--rtu-subnet", default=DEFAULT_RTU_SUBNET,
                    help="RTU subnet CIDRs reachable via --gateway, separated by commas (default: %(default)s)")
    ap.add_argument("--gateway", default=DEFAULT_GW,
                    help="PE gateway IP for the RTU subnet routes (default: 192.168.200.2)")
    ap.add_argument("--no-route", action="store_true",
                    help="Skip ip route replace calls (use when route is managed externally)")
    args = ap.parse_args()
    try:
        rtus = parse_rtus(args.rtus)
    except ValueError as e:
        ap.error(str(e))

    link = Link(args, [name for name, _ in rtus])
    log(f"start: primary={args.primary_if} backup={args.backup_if} "
        f"target={','.join(f'{n}={ip}' for n, ip in rtus)} port={args.rtu_port} "
        f"primary-retries={args.primary_retries}")

    # After a restart the service IP may still sit on the other NIC (left there by an
    # earlier failover): connecting from the primary without it can only time out.
    link.place_service_ip(0)
    # The routes to the RTUs must exist before the first connect attempt.
    link.routes()

    stop = threading.Event()
    threads = [threading.Thread(target=rtu_loop, args=(n, ip, link, args, stop), name=n, daemon=True)
               for n, ip in rtus]
    for t in threads:
        t.start()
    try:
        while all(t.is_alive() for t in threads):
            time.sleep(1)
    except KeyboardInterrupt:
        log("interrupted")
        return 0
    finally:
        stop.set()
    log("a session thread died: exiting")
    return 1


if __name__ == "__main__":
    sys.exit(main())
