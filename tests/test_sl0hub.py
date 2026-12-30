#!/usr/bin/env python3
"""Offline tests for sl0hub (state machine, agent queue, persistence)."""
import json
import os
import sys
import tempfile
import threading
import time
import urllib.parse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)
import sl0hub  # noqa: E402


class FakeW18(object):
    """Just the pieces of server.py the hub reads."""
    LEVERS = "pre=1&need=3&nc=1"
    PROBE_LEVERS = LEVERS + "&probe=1&skippool=1"
    PAGE = "chain.html"

    def __init__(self, data):
        self.DATA = data
        self.LOG = os.path.join(data, "beacons.log")
        self.ROOT = ROOT

    @staticmethod
    def _split(path):
        p = path.partition("?")[0]
        seg = urllib.parse.unquote_plus(p[len("/beacon/"):])
        tag, _, event = seg.partition("/")
        return tag, event

    @classmethod
    def _payload(cls, path):
        body = urllib.parse.unquote_plus(path.partition("?")[2])
        if not body:
            return {}
        if body[:1] in ("{", "["):
            try:
                v = json.loads(body)
            except ValueError:
                return {}
            return v if isinstance(v, dict) else {"value": v}
        out = {}
        for kv in body.split("&"):
            k, sep, v = kv.partition("=")
            if k:
                out[k] = v if sep else "1"
        return out


def bpath(tag, ev, payload=None):
    p = "/beacon/" + urllib.parse.quote(tag + "/" + ev, safe="")
    if payload is not None:
        p += "?" + urllib.parse.quote(json.dumps(payload), safe="")
    return p


def check(name, cond, detail=""):
    if not cond:
        raise AssertionError("%s: %s" % (name, detail))
    print("ok   " + name)


def main():
    data = tempfile.mkdtemp(prefix="sl0hub-test-")
    w = FakeW18(data)
    hub = sl0hub.Hub(w)
    hub.create_run("tag1", "full", "https://x/r/tag1", "1.2.3.4", "UA", source="web")
    check("pending", hub.run_detail("tag1")["state"] == "PENDING")
    hub.ingest_beacon("1.2.3.4", bpath("tag1", "setup", {"ok": 1}))
    check("running", hub.run_detail("tag1")["state"] == "RUNNING")
    hub.ingest_beacon("1.2.3.4", bpath("tag1", "D", {"D": "0x0"}))
    check("bad draw", hub.run_detail("tag1")["state"] == "BAD-DRAW")

    hub.create_run("tag2", "full", "", source="web")
    for ev, pl in [("D", {"D": "0x1000"}), ("pl/install", {"ret": True}),
                   ("pl/selftest", {"ok": True}), ("pl/phasec", {"ok": True})]:
        hub.ingest_beacon("1.2.3.4", bpath("tag2", ev, pl))
    check("ready", hub.run_detail("tag2")["state"] == "READY")
    dev = hub.register_device({"id": "d-test", "tag": "tag2", "caps": {"sysPresent": True, "sysMethods": ["status"]},
                               "extras": {"halfboard": True, "sysExtrasB2": True, "sysExtrasB2Ok": False},
                               "info": {"deviceModel": "iPhone19,7", "osDisplay": "27.0.1"}}, "1.2.3.4")
    check("held on register", hub.run_detail("tag2")["state"] == "HELD")
    check("gates preserved", dev["capsSummary"]["b2"] is False and dev["capsSummary"]["sys"] is True)

    cmd = hub.enqueue_command("d-test", "eval", {"js": "return 1"})

    # an already-queued command is returned by the next poll
    res = {}

    def poller():
        res["r"] = hub.poll_device("d-test", "tag2", "1.2.3.4", 2.0)

    th = threading.Thread(target=poller)
    th.start()
    th.join(5)
    check("poll returns queued command", res["r"]["commands"] and res["r"]["commands"][0]["cid"] == cmd["cid"], res)
    check("command now sent", hub.get_command(cmd["cid"])["status"] == "sent")

    # an empty long-poll wakes as soon as a command is enqueued
    res2 = {}

    def poller2():
        res2["r"] = hub.poll_device("d-test", "tag2", "1.2.3.4", 2.0)

    th = threading.Thread(target=poller2)
    th.start()
    time.sleep(0.15)
    cmd2 = hub.enqueue_command("d-test", "ping", {})
    th.join(5)
    check("long-poll wakes on enqueue", res2["r"]["commands"] and res2["r"]["commands"][0]["cid"] == cmd2["cid"], res2)
    hub.command_result({"id": "d-test", "cid": cmd["cid"], "ok": True, "result": {"ok": True}, "ms": 2})
    check("command done", hub.get_command(cmd["cid"])["status"] == "done")
    cmd3 = hub.enqueue_command("d-test", "status", {})

    # probe + nofake + defuse + done classification
    hub.ingest_beacon("1.2.3.5", bpath("p1", "probeD", {"D": "0x0"}))
    check("probe bad", hub.run_detail("p1")["state"] == "BAD-DRAW" and hub.run_detail("p1")["mode"] == "probe")
    hub.ingest_beacon("1.2.3.5", bpath("p2", "probeD", {"D": "0x42"}))
    check("probe good", hub.run_detail("p2")["state"] == "GOOD-DRAW")
    hub.ingest_beacon("1.2.3.5", bpath("n1", "nofake", {}))
    check("nofake", hub.run_detail("n1")["state"] == "NOFAKE")
    hub.ingest_beacon("1.2.3.5", bpath("f1", "D", {"D": "0x1234"}))
    hub.ingest_beacon("1.2.3.5", bpath("f1", "pl/install", {"ret": False}))
    hub.ingest_beacon("1.2.3.5", bpath("f1", "pl/selftest", {"ok": True}))
    hub.ingest_beacon("1.2.3.5", bpath("f1", "pl/phasec", {"ok": True}))
    check("landed failed", hub.run_detail("f1")["state"] == "LANDED-FAILED")
    hub.ingest_beacon("1.2.3.5", bpath("nc", "st", {"v": "x"}))
    check("global nc beacon not a run", "nc" not in hub.runs)

    # persistence: pending runs + devices survive restart; sent cmds turn error
    hub.save(force=True)
    with open(w.LOG, "a", encoding="utf-8") as fh:
        for ev, pl in [("D", {"D": "0x1000"}), ("pl/install", {"ret": True}),
                       ("pl/selftest", {"ok": True}), ("pl/phasec", {"ok": True})]:
            fh.write("2026-12-27T00:00:00Z 1.2.3.4 " + bpath("tag2", ev, pl) + "\n")
    hub2 = sl0hub.Hub(w)
    check("device restored", "d-test" in hub2.devices)
    check("held run reconstructed from log", hub2.run_detail("tag2")["state"] == "HELD")
    check("queued command survives", hub2.get_command(cmd3["cid"])["status"] == "queued")
    check("sent-without-result becomes error", hub2.get_command(cmd2["cid"])["status"] == "error")

    # SSE subscriber gets run + beacon events
    q = hub.subscribe()
    hub.ingest_beacon("1.2.3.4", bpath("tag3", "D", {"D": "0x55"}))
    evs = []
    while not q.empty():
        evs.append(q.get_nowait())
    kinds = [e["type"] for e in evs]
    check("subscriber events", "beacon" in kinds and "run" in kinds, kinds)
    hub.unsubscribe(q)

    st = hub.state_snapshot()
    check("snapshot stats", st["stats"]["runs"] >= 6 and st["stats"]["devices"] == 1, st["stats"])
    print("SL0HUB TESTS PASS")


if __name__ == "__main__":
    main()
