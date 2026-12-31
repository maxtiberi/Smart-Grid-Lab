#!/usr/bin/env python3
"""Tests of the SCADA with several RTUs. No container and no root needed:

    python3 SMART-GRID-DEMO/scada-simulator/test/test_scada.py
"""
import contextlib
import io
import os
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(HERE))
import scada_server as S  # noqa: E402

QUADRO = os.path.join(HERE, "..", "..", "..", "unoq", "quadro")
PORT = 24104


def arguments(**kw):
    base = dict(primary_if="eth1", backup_if="eth2", no_failover_script=True, failover_script="",
                no_route=True, rtu_subnet="", gateway="", rtu_port=2404,
                retry_delay=0.01, primary_retries=3, backup_retries=2)
    return types.SimpleNamespace(**{**base, **kw})


class RtuList(unittest.TestCase):
    def test_names_and_addresses(self):
        self.assertEqual(S.parse_rtus("RTU1=10.0.0.1, RTU2=10.0.0.2"), [("RTU1", "10.0.0.1"), ("RTU2", "10.0.0.2")])
        self.assertEqual(S.parse_rtus("10.0.0.1"), [("RTU1", "10.0.0.1")])     # SCADA_RTU_IP of before

    def test_errors(self):
        for bad in ("", "RTU1=", "A=1.1.1.1,A=2.2.2.2"):
            with self.assertRaises(ValueError):
                S.parse_rtus(bad)


class TransientErrors(unittest.TestCase):
    def test_glibc_and_musl_messages(self):
        for text in ("[Errno 101] Network is unreachable", "[Errno 101] Network unreachable",
                     "[Errno 113] Host is unreachable", "timed out"):
            self.assertTrue(S._is_transient_connect_error("TCP connect failed: " + text), text)
        self.assertFalse(S._is_transient_connect_error("TCP connect failed: [Errno 111] Connection refused"))


class SharedLink(unittest.TestCase):
    """run_session is replaced by a fake network: works[(rtu, nic)] says if a session holds,
    connect[rtu] how long its connection takes."""

    def run_rtus(self, works, until, seconds=3, connect={}, **kw):
        link, stop, original = S.Link(arguments(**kw), ["RTU1", "RTU2"]), threading.Event(), S.run_session

        def fake(iface, ip, port, name, on_up, still_valid):
            end = time.time() + connect.get(name, 0)
            while time.time() < end:
                if not still_valid():
                    raise S.SessionFailed("link moved")
                time.sleep(0.002)
            if not works.get((name, iface)):
                raise S.SessionFailed("TCP connect failed: timed out")
            if not on_up():
                raise S.SessionFailed("link moved")
            while works.get((name, iface)):
                if not still_valid():
                    raise S.SessionFailed("link moved")
                time.sleep(0.002)
            raise S.SessionFailed("TESTFR_CON not received within T1")

        S.run_session, out = fake, io.StringIO()
        with contextlib.redirect_stdout(out):
            threads = [threading.Thread(target=S.rtu_loop, args=(n, "ip", link, link.args, stop), daemon=True)
                       for n in ("RTU1", "RTU2")]
            for t in threads:
                t.start()
            end = time.time() + seconds
            try:
                while time.time() < end and not until(link, out.getvalue()):
                    time.sleep(0.005)
                ok = until(link, out.getvalue())
            finally:
                stop.set()
                for t in threads:
                    t.join(2)
                S.run_session = original
        return ok, out.getvalue()

    def test_rtu2_down_does_not_move_rtu1(self):
        ok, out = self.run_rtus({("RTU1", "eth1"): True, ("RTU1", "eth2"): True, ("RTU2", "eth2"): True},
                                lambda l, o: o.count("link not moved") >= 3)
        self.assertTrue(ok, out)
        self.assertNotIn("[RTU1] session on", out)
        self.assertIn("RTU1 is working on eth1", out)

    def test_unreachable_rtu2_lets_rtu1_connect(self):
        """Outage of 31/12/2026: no session up, RTU2 without a route, RTU1 slow to connect."""
        works = {("RTU1", "eth1"): True, ("RTU1", "eth2"): True}
        ok, out = self.run_rtus(works, lambda l, o: "RTU1" in l.up, connect={"RTU1": 0.3})
        self.assertTrue(ok, out)
        self.assertNotIn("failing over to backup eth2\n", out)       # the refused moves go on with ", but …"

    def test_unreachable_rtu2_does_not_hold_rtu1_on_a_dead_line(self):
        ok, out = self.run_rtus({("RTU1", "eth2"): True}, lambda l, o: "RTU1" in l.up, connect={"RTU1": 0.05})
        self.assertTrue(ok, out)
        self.assertEqual(out.count("failing over to backup eth2\n"), 1, out)

    def test_line_down_moves_both(self):
        works = {("RTU1", "eth1"): True, ("RTU2", "eth1"): True, ("RTU1", "eth2"): True, ("RTU2", "eth2"): True}
        cut = []

        def until(link, out):
            if not cut and link.up == {"RTU1", "RTU2"}:
                works[("RTU1", "eth1")] = works[("RTU2", "eth1")] = False
                cut.append(1)
            return link.active_idx == 1 and link.up == {"RTU1", "RTU2"}
        ok, out = self.run_rtus(works, until)
        self.assertTrue(ok, out)
        self.assertEqual(out.count("failing over to backup eth2\n"), 1, out)

    def test_backup_not_working_returns_to_primary(self):
        works = {}

        def until(link, out):
            if "returning to primary eth1" in out:
                works[("RTU1", "eth1")] = works[("RTU2", "eth1")] = True
            return link.active_idx == 0 and link.up == {"RTU1", "RTU2"}
        ok, out = self.run_rtus(works, until)
        self.assertTrue(ok, out)


class RealSession(unittest.TestCase):
    """The SCADA against the RTU2 program (rtu_quadro.py), over loopback."""

    def test_state_measurement_and_commands(self):
        with tempfile.TemporaryDirectory() as tmp:
            rtu = subprocess.Popen(
                [sys.executable, "-B", f"{QUADRO}/scada/rtu_quadro.py", "--config", f"{QUADRO}/deploy/rtu2.json", "--senza-bridge",
                 "--bind", "127.0.0.1", "--porta", str(PORT), "--stato", f"{tmp}/quadro.json"], stdout=subprocess.DEVNULL)
            scada = None
            try:
                time.sleep(0.7)
                scada = subprocess.Popen(
                    [sys.executable, "-B", os.path.join(HERE, "..", "scada_server.py"), "--rtus", "RTU2=127.0.0.1", "--rtu-port", str(PORT),
                     "--primary-if", "lo", "--backup-if", "lo", "--no-failover-script", "--no-route"], stdout=subprocess.PIPE, text=True)
                log = []
                threading.Thread(target=lambda: log.extend(iter(scada.stdout.readline, "")), daemon=True).start()

                def wait_for(text, start=0):
                    end = time.time() + 6
                    while time.time() < end:
                        if any(text in x for x in log[start:]):
                            return
                        time.sleep(0.05)
                    self.fail(f"missing {text!r} in:\n{''.join(log)}")

                def command(action, *extra):
                    n = len(log)
                    r = subprocess.run([sys.executable, "-B", f"{QUADRO}/scada/comando_quadro.py", "127.0.0.1", action,
                                        "--porta", str(PORT), *extra], capture_output=True, text=True)
                    self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                    return n
                wait_for("SCADA [RTU2] STARTDT_CON received")
                wait_for("ioa=1001 breaker=open")
                wait_for("ioa=4001 val=0.0")
                n = command("chiudi")
                wait_for("ioa=1001 breaker=closed", n)
                wait_for("ioa=4001 val=13", n)
                n = command("apri", "--sbo")
                wait_for("ioa=1001 breaker=open", n)
            finally:
                for p in (scada, rtu):
                    if p:
                        p.kill()
                        p.wait()
                if scada:
                    scada.stdout.close()


if __name__ == "__main__":
    unittest.main()
