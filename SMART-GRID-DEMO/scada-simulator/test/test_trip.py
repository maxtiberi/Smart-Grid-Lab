#!/usr/bin/env python3
"""A GOOSE trip opens the switchboard. No container and no root needed:

    python3 SMART-GRID-DEMO/scada-simulator/test/test_trip.py

Real programs over loopback: trip_quadro.py and rtu_quadro.py. The protection (tpt-daemon.py) is a
small HTTP server that answers /status as the daemon does. The GOOSE path is in prova-trip.sh.
"""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(HERE))
import trip_quadro as T  # noqa: E402

QUADRO = os.path.join(HERE, "..", "..", "..", "unoq", "quadro")
PORT = 24114


class Decision(unittest.TestCase):
    def run_steps(self, *states, fail=0):
        calls = []

        def apri():
            calls.append(1)
            if len(calls) <= fail:
                raise TimeoutError("no answer")
        s = T.Scatto(apri, riprova=0)
        with contextlib.redirect_stdout(io.StringIO()):
            for asserted, ts in states:
                s.passo({"trip_asserted": asserted, "trip_ts": ts})
        return len(calls)

    def test_at_rest_does_nothing(self):
        self.assertEqual(self.run_steps((False, None), (False, 5)), 0)

    def test_once_per_trip(self):
        self.assertEqual(self.run_steps((True, 1), (True, 1), (True, 1)), 1)

    def test_a_second_trip_opens_again(self):
        self.assertEqual(self.run_steps((True, 1), (False, 2), (True, 3)), 2)
        self.assertEqual(self.run_steps((True, 1), (True, 3)), 2)      # clear and trip between two readings

    def test_retries_while_the_trip_is_active(self):
        self.assertEqual(self.run_steps((True, 1), (True, 1), (True, 1), (True, 1), fail=2), 3)
        self.assertEqual(self.run_steps((True, 1), (False, 2), (False, 2), fail=9), 1)


class RealSwitchboard(unittest.TestCase):
    def test_trip_opens_and_scada_recloses(self):
        state = {"trip_asserted": False, "trip_ts": None, "trip_source": None}

        class Api(BaseHTTPRequestHandler):
            def do_GET(self):
                body = json.dumps(state).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass
        api = HTTPServer(("127.0.0.1", 0), Api)
        threading.Thread(target=api.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory() as tmp:
            file = f"{tmp}/quadro.json"

            def start_switchboard():
                p = subprocess.Popen([sys.executable, "-B", f"{QUADRO}/scada/rtu_quadro.py", "--config", f"{QUADRO}/deploy/rtu1.json",
                                      "--senza-bridge", "--bind", "127.0.0.1", "--porta", str(PORT), "--stato", file],
                                     stdout=subprocess.DEVNULL)
                time.sleep(0.7)
                return p

            def command(action):
                r = subprocess.run([sys.executable, "-B", f"{QUADRO}/scada/comando_quadro.py", "127.0.0.1", action, "--porta", str(PORT)],
                                   capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

            def saved():
                with open(file) as f:
                    return json.load(f)

            def wait_open(seconds=5):
                end = time.time() + seconds
                while time.time() < end:
                    if not saved()["in_tensione"]:
                        return
                    time.sleep(0.05)
                self.fail(f"switchboard still closed: {saved()}")
            procs = [start_switchboard()]
            try:
                procs.append(subprocess.Popen([sys.executable, "-B", os.path.join(HERE, "..", "trip_quadro.py"), "127.0.0.1", "--porta", str(PORT),
                                               "--api", f"http://127.0.0.1:{api.server_port}/status"], stdout=subprocess.DEVNULL))
                command("chiudi")
                time.sleep(0.5)
                self.assertTrue(saved()["in_tensione"])
                state.update(trip_asserted=True, trip_ts=1.0, trip_source="intertrip")
                wait_open()
                self.assertRegex(saved()["ultimo"], r"^\d\d:\d\d TRIP GOOSE$")
                self.assertLessEqual(len(saved()["ultimo"]), 21)         # one line of the OLED
                command("chiudi")                                        # the trip does not block the SCADA
                time.sleep(0.5)
                self.assertTrue(saved()["in_tensione"])
                command("apri")
                self.assertIn("APRI da 127.0.0.1", saved()["ultimo"])     # a SCADA command keeps its name
                command("chiudi")
                state.update(trip_asserted=False, trip_ts=2.0)
                time.sleep(0.5)
                self.assertTrue(saved()["in_tensione"])
                procs[0].kill()                                          # switchboard off during the trip
                procs[0].wait()
                state.update(trip_asserted=True, trip_ts=3.0, trip_source="local")
                time.sleep(0.5)
                procs[0] = start_switchboard()
                wait_open()
            finally:
                for p in procs:
                    p.kill()
                    p.wait()
                api.shutdown()
                api.server_close()


if __name__ == "__main__":
    unittest.main()
