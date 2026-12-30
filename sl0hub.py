"""sl0hub.py -- live state hub for sl0web.py.

One process-local state machine shared by the exploit page, the dashboard
SSE/API routes and the remote-control agent that sl0web injects into the
held chain page at QEND:

  runs      tag -> chain run (phase, D, gates, beacon timeline)
  devices   device id -> registered agent (identity, capabilities, commands)
  feed      recent beacons across all tags (live monitor)
  commands  dashboard -> agent request/result queue
  subs      SSE subscriber queues

The hub never owns the evidence files: server.py still appends every
/beacon/ to beacons.log and w18-events.jsonl.  On startup the hub rebuilds
runs from a bounded tail of beacons.log so a restart does not lose history.
"""
import json
import os
import re
import threading
import time
import queue


RUN_KEEP = 400
EVENT_KEEP = 500
FEED_KEEP = 500
CMD_KEEP = 120
ID_RE = re.compile(r"^[A-Za-z0-9_.-]{1,80}$")
TAG_RE = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")

GATE_KEYS = ("install", "selftest", "phasec")

STATE_META = {
    "PENDING":       ("等待页面加载", "pending"),
    "RUNNING":       ("运行中", "run"),
    "GOOD-DRAW":     ("抽签良好", "ok"),
    "BAD-DRAW":      ("坏启动抽签", "bad"),
    "LANDING":       ("落地中", "run"),
    "READY":         ("已就绪", "ok"),
    "HELD":          ("已接管", "ok"),
    "LANDED-FAILED": ("落地失败", "bad"),
    "NOFAKE":        ("无 fake", "warn"),
    "DIED":          ("已死亡", "bad"),
    "STALLED":       ("无响应", "warn"),
    "ABORTED":       ("已中止", "bad"),
    "DEFUSE":        ("修复中", "run"),
}


def iso(ts=None):
    ts = time.time() if ts is None else float(ts)
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))


def _b36(n):
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    n = int(n)
    if n <= 0:
        return "0"
    out = ""
    while n:
        out = digits[n % 36] + out
        n //= 36
    return out


def _truth(v):
    if isinstance(v, bool):
        return v
    if isinstance(v, (int, float)):
        return v != 0
    if v is None:
        return None
    s = str(v).strip().lower()
    if s in ("true", "1", "yes", "on"):
        return True
    if s in ("false", "0", "no", "off"):
        return False
    return None


def is_zero_hex(v):
    if v is None:
        return False
    s = str(v).strip().lower()
    if s.startswith("0x"):
        s = s[2:]
    if not s:
        return False
    try:
        return int(s, 16) == 0
    except ValueError:
        return False


def classify_run(run, now=None):
    """Derive (state, verdict) from the fields a run has accumulated so far."""
    now = time.time() if now is None else now
    d_val = run.get("D")
    probe = run.get("probeD")
    has = run.get("has") or {}
    gates = run.get("gates") or {}
    all_gates = bool(has.get("install") and has.get("selftest") and has.get("phasec"))
    gates_ok = (all_gates and gates.get("install") is True
                and gates.get("selftest") is True and gates.get("phasec") is True)
    any_false = any(gates.get(k) is False for k in GATE_KEYS)
    last = run.get("lastBeacon")
    if last is None:
        last = run.get("created") or now
    age = max(0.0, now - float(last))
    has_events = (run.get("eventCount") or 0) > 0
    active = age < 300.0

    if run.get("agent"):
        if any_false:
            return "LANDED-FAILED", "bad"
        return "HELD", "ok"

    if probe not in (None, ""):
        if is_zero_hex(probe):
            return "BAD-DRAW", "bad"
        return "GOOD-DRAW", "ok"

    if d_val not in (None, ""):
        if is_zero_hex(d_val):
            return "BAD-DRAW", "bad"
        if gates_ok:
            return "READY", "ok"
        if all_gates and not gates_ok:
            return "LANDED-FAILED", "bad"
        if run.get("done") or run.get("aborted"):
            return "LANDED-FAILED", "bad"
        if active:
            return "LANDING", "run"
        return "LANDED-FAILED", "bad"

    if run.get("nofake"):
        return "NOFAKE", "bad"
    if run.get("aborted"):
        return "ABORTED", "bad"
    if run.get("done"):
        if str(run.get("doneErr") or "") == "no-fake":
            return "NOFAKE", "bad"
        return "DIED", "bad"
    if run.get("defuse") is not None:
        return "DEFUSE", "run"
    if not has_events:
        return "PENDING", "pending"
    if active:
        return "RUNNING", "run"
    return "STALLED", "warn"


class Hub(object):
    def __init__(self, w18, data_dir=None, bootstrap=True):
        self.w18 = w18
        self.lock = threading.RLock()
        self.cond = threading.Condition(self.lock)
        self.data_dir = data_dir or os.path.join(w18.DATA, "sl0")
        os.makedirs(self.data_dir, exist_ok=True)
        self.state_path = os.path.join(self.data_dir, "state.json")
        self.page_log_path = os.path.join(w18.DATA, "logs", "device-page.log")
        try:
            os.makedirs(os.path.dirname(self.page_log_path), exist_ok=True)
            open(self.page_log_path, "a", encoding="utf-8").close()
        except OSError:
            pass
        self.runs = {}
        self.devices = {}
        self.feed = []
        self.subs = []
        self.seq = 0
        self.tag_ctr = 0
        self.created = time.time()
        self._dirty = False
        self._last_save = 0.0
        self._last_online = {}
        self._load_state()
        if bootstrap:
            self._bootstrap_log()
        with self.lock:
            for run in self.runs.values():
                run["state"], run["verdict"] = classify_run(run)

    # ------------------------------------------------------------ persistence
    def _load_state(self):
        try:
            with open(self.state_path, "r", encoding="utf-8") as fh:
                doc = json.load(fh)
        except (OSError, ValueError):
            return
        if not isinstance(doc, dict):
            return
        self.seq = int(doc.get("seq") or 0)
        self.tag_ctr = int(doc.get("tag_ctr") or 0)
        devices = doc.get("devices")
        if isinstance(devices, dict):
            for dev_id, dev in devices.items():
                if not isinstance(dev, dict):
                    continue
                dev["id"] = dev.get("id") or dev_id
                dev.setdefault("tags", [])
                dev.setdefault("commands", [])
                dev.setdefault("pending", [])
                dev["pending"] = [c for c in dev["pending"]
                                  if isinstance(c, str)]
                cmds = [c for c in dev["commands"] if isinstance(c, dict)]
                for c in cmds:
                    if c.get("status") == "sent":
                        c["status"] = "error"
                        c["ok"] = False
                        c["error"] = c.get("error") or "server restarted before result"
                dev["commands"] = cmds[-CMD_KEEP:]
                self.devices[dev["id"]] = dev
        pending_runs = doc.get("pending_runs")
        if isinstance(pending_runs, list):
            for run in pending_runs:
                if not isinstance(run, dict):
                    continue
                tag = str(run.get("tag") or "")
                if not TAG_RE.match(tag) or tag in self.runs:
                    continue
                base = self._new_run(tag, run.get("mode") or "full",
                                     run.get("url") or "", run.get("ip") or "",
                                     "", source=run.get("source") or "web",
                                     now=run.get("created"))
                base["events"] = []
                self.runs[tag] = base
        # a restarted server can still boot while a sent command is waiting
        # for a result: keep the queue empty for those (agent will poll again)

    def _snapshot_for_disk(self):
        devices = {}
        for dev_id, dev in self.devices.items():
            d = dict(dev)
            d["pending"] = [c for c in dev.get("pending", [])
                            if any(x.get("cid") == c and x.get("status") == "queued"
                                   for x in dev.get("commands", []))]
            devices[dev_id] = d
        pending_runs = [dict(r, events=[]) for r in self.runs.values()
                        if (r.get("eventCount") or 0) == 0]
        pending_runs = pending_runs[-80:]
        return {"v": 1, "savedAt": time.time(), "seq": self.seq,
                "tag_ctr": self.tag_ctr, "devices": devices,
                "pending_runs": pending_runs}

    def save(self, force=False):
        with self.lock:
            now = time.time()
            if not force and not self._dirty:
                return
            if not force and now - self._last_save < 2.0:
                return
            self._dirty = False
            self._last_save = now
            doc = self._snapshot_for_disk()
            try:
                tmp = self.state_path + ".tmp"
                with open(tmp, "w", encoding="utf-8") as fh:
                    json.dump(doc, fh, separators=(",", ":"), ensure_ascii=False)
                os.replace(tmp, self.state_path)
            except OSError:
                pass

    def _maybe_save(self, force=False):
        self._dirty = True
        self.save(force=force)

    # ----------------------------------------------------------- log bootstrap
    def _bootstrap_log(self):
        log_path = getattr(self.w18, "LOG", None)
        if not log_path:
            return
        try:
            size = os.path.getsize(log_path)
            with open(log_path, "rb") as fh:
                if size > 4 * 1024 * 1024:
                    fh.seek(size - 4 * 1024 * 1024)
                    data = fh.read()
                    nl = data.find(b"\n")
                    data = data[nl + 1:] if nl >= 0 else b""
                else:
                    data = fh.read()
        except OSError:
            return
        epoch = getattr(self.w18, "_epoch", None)
        for line in data.decode("utf-8", "replace").splitlines():
            f = line.split(" ", 2)
            if len(f) != 3 or not f[2].startswith("/beacon/"):
                continue
            try:
                ts = float(epoch(f[0])) if epoch else time.time()
            except Exception:
                ts = time.time()
            try:
                self.ingest_beacon(f[1], f[2], ts=ts, notify=False, save=False)
            except Exception:
                continue

    # --------------------------------------------------------------- run model
    def _new_run(self, tag, mode="full", url="", ip="", ua="", source="web",
                 now=None):
        now = time.time() if now is None else float(now)
        return {
            "tag": tag, "mode": mode or "full", "url": url or "",
            "ip": ip or "", "ua": ua or "", "source": source or "web",
            "created": now, "updated": now,
            "firstBeacon": None, "lastBeacon": None, "lastEvent": "",
            "eventCount": 0, "events": [],
            "D": None, "probeD": None,
            "gates": {"install": None, "selftest": None, "phasec": None},
            "has": {"install": False, "selftest": False, "phasec": False},
            "nofake": False, "done": False, "doneErr": "", "budget": False,
            "aborted": False, "abort": None, "defuse": None,
            "agent": "", "deviceId": "", "held": False,
            "state": "PENDING" if (source or "web") == "web" else "RUNNING",
            "verdict": "pending",
        }

    def run_brief(self, run):
        out = {k: v for k, v in run.items() if k != "events"}
        out["stateLabel"], out["level"] = STATE_META.get(
            run.get("state"), (run.get("state"), "pending"))
        return out

    def run_detail(self, tag):
        with self.lock:
            run = self.runs.get(tag)
            if not run:
                return None
            out = self.run_brief(run)
            out["events"] = list(run.get("events") or [])
            return out

    def alloc_tag(self):
        with self.lock:
            while True:
                self.tag_ctr += 1
                tag = "w" + _b36(int(time.time() * 1000)) + "." + _b36(self.tag_ctr)
                if tag not in self.runs:
                    return tag

    def create_run(self, tag, mode="full", url="", ip="", ua="", source="web"):
        tag = str(tag or "")
        if not TAG_RE.match(tag):
            raise ValueError("bad tag")
        if mode not in ("full", "probe"):
            mode = "full"
        with self.lock:
            if tag in self.runs:
                raise ValueError("tag already exists")
            run = self._new_run(tag, mode, url, ip, ua, source=source)
            run["state"], run["verdict"] = classify_run(run)
            self.runs[tag] = run
            self._trim_runs()
            self.save(force=True)
            self.publish({"type": "run", "run": self.run_brief(run)})
            return self.run_brief(run)

    def _trim_runs(self):
        if len(self.runs) <= RUN_KEEP:
            return
        # drop oldest non-held/non-active runs first
        order = sorted(self.runs.values(),
                       key=lambda r: (bool(r.get("agent")), r.get("created") or 0))
        for run in order:
            if len(self.runs) <= RUN_KEEP:
                break
            if run.get("agent"):
                continue
            self.runs.pop(run.get("tag"), None)

    def _device_for_tag(self, tag):
        if not tag:
            return None
        for dev in self.devices.values():
            if dev.get("tag") == tag or tag in (dev.get("tags") or []):
                return dev
        return None

    # ------------------------------------------------------------ beacon ingest
    def ingest_beacon(self, ip, path, ts=None, notify=True, save=True):
        if not isinstance(path, str) or not path.startswith("/beacon/"):
            return None
        tag, ev = self.w18._split(path)
        if not tag or not ev:
            return None
        try:
            payload = self.w18._payload(path)
        except Exception:
            payload = {}
        if not isinstance(payload, dict):
            payload = {"value": payload}
        now = time.time() if ts is None else float(ts)
        rec = {"ts": now, "t": iso(now), "ip": ip or "", "tag": tag,
               "ev": ev, "payload": payload}
        with self.lock:
            self.feed.append(rec)
            if len(self.feed) > FEED_KEEP:
                del self.feed[:-FEED_KEEP]
            if tag == "nc" or not TAG_RE.match(tag):
                # global glue beacons are shown in the feed only
                if notify:
                    self.publish({"type": "beacon", "beacon": self._feed_brief(rec)})
                return rec
            run = self.runs.get(tag)
            created = False
            if run is None:
                mode = "probe" if ev == "probeD" else "full"
                run = self._new_run(tag, mode, "", ip, "", source="beacon", now=now)
                self.runs[tag] = run
                created = True
                self._trim_runs()
            prev_state = run.get("state")
            if run.get("ip") == "":
                run["ip"] = ip or ""
            if run.get("firstBeacon") is None:
                run["firstBeacon"] = now
            run["lastBeacon"] = now
            run["updated"] = now
            run["lastEvent"] = ev
            run["eventCount"] = int(run.get("eventCount") or 0) + 1
            events = run.get("events")
            if events is None:
                events = run["events"] = []
            events.append(rec)
            if len(events) > EVENT_KEEP:
                del events[:-EVENT_KEEP]

            if ev == "probeD":
                run["probeD"] = payload.get("D")
                if run.get("mode") not in ("probe",):
                    run["mode"] = "probe"
            elif ev == "D":
                run["D"] = payload.get("D")
                if run.get("mode") not in ("probe", "full"):
                    run["mode"] = "full"
            elif ev == "pl/install":
                run["has"]["install"] = True
                run["gates"]["install"] = _truth(payload.get("ret"))
            elif ev == "pl/selftest":
                run["has"]["selftest"] = True
                run["gates"]["selftest"] = _truth(payload.get("ok"))
            elif ev == "pl/phasec":
                run["has"]["phasec"] = True
                run["gates"]["phasec"] = _truth(payload.get("ok"))
            elif ev == "done":
                run["done"] = True
                run["doneErr"] = str(payload.get("err") or "")
            elif ev == "nofake":
                run["nofake"] = True
            elif ev == "defuse":
                run["defuse"] = payload or True
            elif ev == "budget":
                run["budget"] = True
            elif ev == "abort":
                run["aborted"] = True
                run["abort"] = payload
            elif ev == "xerr" and not run.get("done"):
                # the page's terminal error beacon (best-effort abort marker)
                pass
            if not run.get("agent"):
                dev = self._device_for_tag(tag)
                if dev:
                    run["agent"] = dev["id"]
                    run["deviceId"] = dev["id"]
                    run["held"] = True
            run["state"], run["verdict"] = classify_run(run, now=now)
            if notify:
                self.publish({"type": "beacon",
                              "beacon": self._feed_brief(rec)})
                self.publish({"type": "run", "run": self.run_brief(run)})
            if save:
                if created or run["state"] != prev_state:
                    self._maybe_save(force=True)
                else:
                    self._maybe_save()
            return rec

    def _feed_brief(self, rec):
        return rec

    # ------------------------------------------------------- in-page console logs
    def append_page_logs(self, dev_id, tag, entries):
        """Store console/page log entries posted by the in-page agent.

        Appends human-readable lines to <DATA>/logs/device-page.log (the same
        stream the Mac tester and the iOS app tail) and publishes one `devlog`
        SSE event per entry.
        """
        dev_id = str(dev_id or "").strip()[:80] or "unknown"
        tag = str(tag or "").strip()[:64]
        if not isinstance(entries, list):
            return 0
        now = time.time()
        clean = []
        for e in entries[:200]:
            if not isinstance(e, dict):
                continue
            msg = str(e.get("msg") or "")
            if not msg:
                continue
            if len(msg) > 16000:
                msg = msg[:16000] + "…"
            level = str(e.get("level") or "log").strip()[:16] or "log"
            src = str(e.get("src") or "console").strip()[:24] or "console"
            try:
                ts = float(e.get("ts") or 0) / 1000.0
            except (TypeError, ValueError):
                ts = now
            if not (now - 86400 * 7 < ts < now + 120):
                ts = now
            clean.append({"ts": ts, "t": iso(ts), "deviceId": dev_id,
                          "tag": tag, "level": level, "src": src, "msg": msg})
        if not clean:
            return 0
        lines = []
        for r in clean:
            flat = r["msg"].replace("\r", "").replace("\n", "\\n")
            lines.append("%s %s %s/%s [%s] %s\n"
                         % (r["t"], r["deviceId"], r["src"], r["level"],
                            r["tag"] or "-", flat))
        with self.lock:
            try:
                with open(self.page_log_path, "a", encoding="utf-8") as fh:
                    fh.writelines(lines)
            except OSError:
                pass
            dev = self.devices.get(dev_id)
            if dev is not None:
                dev["lastSeen"] = now
                if tag and not dev.get("tag"):
                    dev["tag"] = tag
                self._link_device_run(dev)
                self._touch_online_event(dev, now)
            for r in clean:
                self.publish({"type": "devlog", "deviceId": dev_id,
                              "entry": r})
        return len(clean)

    # -------------------------------------------------------------- SSE fanout
    def subscribe(self):
        q = queue.Queue(maxsize=1024)
        with self.lock:
            self.subs.append(q)
        return q

    def unsubscribe(self, q):
        with self.lock:
            try:
                self.subs.remove(q)
            except ValueError:
                pass

    def publish(self, ev):
        with self.lock:
            subs = list(self.subs)
        for q in subs:
            try:
                q.put_nowait(ev)
            except queue.Full:
                try:
                    q.get_nowait()
                except queue.Empty:
                    pass
                try:
                    q.put_nowait(ev)
                except queue.Full:
                    pass

    # ----------------------------------------------------------------- devices
    def _touch_online_event(self, dev, now):
        """Publish an offline/online transition once (plus every ~15s)."""
        last_pub = float(self._last_online.get(dev["id"], 0) or 0)
        if now - last_pub >= 15.0:
            self._last_online[dev["id"]] = now
            self.publish({"type": "device", "device": self.device_brief(dev, now)})

    def _device_from_payload(self, payload, ip):
        now = time.time()
        raw_id = str(payload.get("id") or "").strip()
        if not ID_RE.match(raw_id):
            raw_id = "d-" + _b36(int(now * 1000))[-8:] + "-" + _b36(int(now * 1000000) % 46656)
        dev = self.devices.get(raw_id)
        if dev is None:
            dev = {"id": raw_id, "firstSeen": now, "lastSeen": now,
                   "tags": [], "commands": [], "pending": []}
            self.devices[raw_id] = dev
        dev["lastSeen"] = now
        if ip:
            dev["ip"] = ip
        tag = str(payload.get("tag") or "").strip()
        if TAG_RE.match(tag):
            dev["tag"] = tag
            if tag not in dev["tags"]:
                dev["tags"].append(tag)
                dev["tags"] = dev["tags"][-40:]
        for key in ("page", "info", "status", "caps", "extras", "ua"):
            if key in payload and payload.get(key) is not None:
                dev[key] = payload.get(key)
        info = dev.get("info") if isinstance(dev.get("info"), dict) else {}
        dev["model"] = info.get("deviceModel") or dev.get("model") or ""
        dev["osVersion"] = info.get("osVersion") or dev.get("osVersion") or ""
        dev["osBuild"] = info.get("osBuild") or dev.get("osBuild") or ""
        dev["osDisplay"] = info.get("osDisplay") or dev.get("osDisplay") or ""
        dev["chip"] = info.get("chip") or dev.get("chip") or ""
        if dev.get("chip") or dev.get("model"):
            base = "%s %s" % (dev.get("chip") or "", dev.get("model") or "")
            name = base.strip()
            if dev.get("osDisplay"):
                name += " · iOS " + dev["osDisplay"]
            dev["name"] = name
        elif not dev.get("name"):
            dev["name"] = "Device " + raw_id[-6:]
        return dev

    def _link_device_run(self, dev):
        tag = dev.get("tag")
        if not tag:
            return None
        run = self.runs.get(tag)
        if run is None:
            return None
        before = run.get("state")
        run["agent"] = dev["id"]
        run["deviceId"] = dev["id"]
        run["held"] = True
        run["state"], run["verdict"] = classify_run(run)
        if run.get("ua") == "" and dev.get("ua"):
            run["ua"] = dev["ua"]
        return before != run.get("state")

    def register_device(self, payload, ip):
        with self.lock:
            now = time.time()
            dev = self._device_from_payload(payload if isinstance(payload, dict) else {}, ip)
            changed = self._link_device_run(dev)
            brief = self.device_brief(dev, now)
            self.save(force=True)
            self.publish({"type": "device", "device": brief})
            for tag in dev.get("tags") or []:
                if tag in self.runs:
                    self.publish({"type": "run", "run": self.run_brief(self.runs[tag])})
            return brief

    def touch_device(self, payload, ip):
        with self.lock:
            dev = self._device_from_payload(payload if isinstance(payload, dict) else {}, ip)
            self._link_device_run(dev)
            self._touch_online_event(dev, time.time())
            return self.device_brief(dev)

    def poll_device(self, dev_id, tag="", ip="", wait=15.0):
        dev_id = str(dev_id or "").strip()
        if not ID_RE.match(dev_id):
            raise ValueError("bad device id")
        wait = max(0.0, min(float(wait or 0), 20.0))
        deadline = time.time() + wait
        with self.cond:
            dev = self.devices.get(dev_id)
            if dev is None:
                dev = {"id": dev_id, "firstSeen": time.time(), "tags": [],
                       "commands": [], "pending": [], "name": "Device " + dev_id[-6:]}
                self.devices[dev_id] = dev
            now = time.time()
            dev["lastSeen"] = now
            if ip:
                dev["ip"] = ip
            if TAG_RE.match(str(tag or "")):
                dev["tag"] = tag
                if tag not in dev["tags"]:
                    dev["tags"].append(tag)
                    dev["tags"] = dev["tags"][-40:]
            self._link_device_run(dev)
            self._touch_online_event(dev, now)
            sent = []
            while True:
                sent = self._pop_pending(dev)
                if sent:
                    break
                remain = deadline - time.time()
                if remain <= 0:
                    break
                self.cond.wait(min(remain, 1.0))
            return {"ok": True, "now": time.time(), "commands": sent}

    def _pop_pending(self, dev):
        out = []
        pending = dev.get("pending") or []
        cmds = {c.get("cid"): c for c in dev.get("commands") or []}
        keep = []
        for cid in pending:
            cmd = cmds.get(cid)
            if cmd is None:
                continue
            if cmd.get("status") == "queued":
                cmd["status"] = "sent"
                cmd["sentAt"] = time.time()
                out.append({"cid": cid, "type": cmd.get("type"),
                            "args": cmd.get("args") or {}, "ts": cmd.get("ts")})
            elif cmd.get("status") == "sent":
                keep.append(cid)
        dev["pending"] = keep
        return out

    def enqueue_command(self, dev_id, ctype, args):
        ctype = str(ctype or "").strip()
        if not ctype or len(ctype) > 64:
            raise ValueError("bad command type")
        if args is None:
            args = {}
        if not isinstance(args, dict):
            raise ValueError("args must be a JSON object")
        with self.cond:
            dev = self.devices.get(dev_id)
            if dev is None:
                raise KeyError("unknown device")
            self.seq += 1
            cid = "c%d" % self.seq
            now = time.time()
            cmd = {"cid": cid, "deviceId": dev_id, "type": ctype,
                   "args": args, "status": "queued", "ts": now,
                   "sentAt": None, "doneAt": None, "ok": None,
                   "result": None, "error": "", "ms": None}
            dev.setdefault("commands", []).append(cmd)
            if len(dev["commands"]) > CMD_KEEP:
                del dev["commands"][:-CMD_KEEP]
            dev.setdefault("pending", []).append(cid)
            self.cond.notify_all()
            self.save(force=True)
            self.publish({"type": "command", "deviceId": dev_id,
                          "command": self.command_public(cmd)})
            return self.command_public(cmd)

    def command_result(self, payload):
        if not isinstance(payload, dict):
            raise ValueError("bad result")
        dev_id = str(payload.get("id") or "").strip()
        cid = str(payload.get("cid") or "").strip()
        now = time.time()
        with self.lock:
            dev = self.devices.get(dev_id)
            if dev is None:
                raise KeyError("unknown device")
            dev["lastSeen"] = now
            if payload.get("tag") and TAG_RE.match(str(payload.get("tag"))):
                tag = str(payload.get("tag"))
                dev["tag"] = tag
                if tag not in dev["tags"]:
                    dev["tags"].append(tag)
                    dev["tags"] = dev["tags"][-40:]
            self._link_device_run(dev)
            cmd = None
            for c in dev.get("commands") or []:
                if c.get("cid") == cid:
                    cmd = c
                    break
            if cmd is None:
                raise KeyError("unknown command")
            ok = bool(payload.get("ok"))
            cmd["ok"] = ok
            cmd["status"] = "done" if ok else "error"
            cmd["result"] = payload.get("result")
            cmd["error"] = str(payload.get("error") or "")
            cmd["ms"] = payload.get("ms")
            cmd["doneAt"] = now
            dev["lastResult"] = {"cid": cid, "type": cmd.get("type"),
                                 "ok": ok, "ts": now}
            dev["pending"] = [x for x in (dev.get("pending") or []) if x != cid]
            self.save(force=True)
            self.publish({"type": "command", "deviceId": dev_id,
                          "command": self.command_public(cmd)})
            return self.command_public(cmd)

    def command_public(self, cmd):
        out = {k: cmd.get(k) for k in ("cid", "deviceId", "type", "args",
                                       "status", "ts", "sentAt", "doneAt",
                                       "ok", "result", "error", "ms")}
        return out

    def get_command(self, cid):
        with self.lock:
            for dev in self.devices.values():
                for c in dev.get("commands") or []:
                    if c.get("cid") == cid:
                        return self.command_public(c)
            return None

    def device_brief(self, dev, now=None):
        now = time.time() if now is None else now
        caps = dev.get("caps") if isinstance(dev.get("caps"), dict) else {}
        sys_methods = []
        if isinstance(caps.get("sysMethods"), list):
            sys_methods = [str(x) for x in caps["sysMethods"]]
        extras = dev.get("extras") if isinstance(dev.get("extras"), dict) else {}
        status = dev.get("status") if isinstance(dev.get("status"), dict) else {}
        sys_present = bool(caps.get("sysPresent") or status.get("sysPresent"))
        out = {
            "id": dev.get("id"), "name": dev.get("name") or dev.get("id"),
            "tag": dev.get("tag") or "", "tags": list(dev.get("tags") or []),
            "ip": dev.get("ip") or "", "ua": dev.get("ua") or "",
            "firstSeen": dev.get("firstSeen"), "lastSeen": dev.get("lastSeen"),
            "online": (now - float(dev.get("lastSeen") or 0)) < 45.0,
            "model": dev.get("model") or "", "osVersion": dev.get("osVersion") or "",
            "osBuild": dev.get("osBuild") or "", "osDisplay": dev.get("osDisplay") or "",
            "chip": dev.get("chip") or "", "page": dev.get("page") or {},
            "info": dev.get("info") if isinstance(dev.get("info"), dict) else {},
            "status": status, "caps": caps, "extras": extras,
            "capsSummary": {
                "sys": sys_present,
                "sysMethods": sys_methods,
                "b2Attached": bool(extras.get("sysExtrasB2")),
                "coreipcAttached": bool(extras.get("sysExtrasCoreipc")),
                "b2": bool(extras.get("sysExtrasB2Ok")) if extras.get("sysExtrasB2Ok") is not None else bool(extras.get("sysExtrasB2")),
                "coreipc": bool(extras.get("sysExtrasCoreipcOk")) if extras.get("sysExtrasCoreipcOk") is not None else bool(extras.get("sysExtrasCoreipc")),
                "halfboard": bool(extras.get("halfboard")),
                "filebrowser": bool(extras.get("filebrowser")),
            },
            "lastResult": dev.get("lastResult"),
            "commandCount": len(dev.get("commands") or []),
            "pending": len(dev.get("pending") or []),
        }
        return out

    def device_detail(self, dev_id):
        with self.lock:
            dev = self.devices.get(dev_id)
            if dev is None:
                return None
            out = self.device_brief(dev)
            out["commands"] = [self.command_public(c) for c in
                               (dev.get("commands") or [])[-CMD_KEEP:]]
            return out

    def device_command_list(self, dev_id, limit=60):
        with self.lock:
            dev = self.devices.get(dev_id)
            if dev is None:
                return None
            cmds = dev.get("commands") or []
            return [self.command_public(c) for c in cmds[-limit:]]

    # ---------------------------------------------------------------- snapshot
    def stats(self, now=None):
        now = time.time() if now is None else now
        counts = {}
        for run in self.runs.values():
            counts[run.get("state")] = counts.get(run.get("state"), 0) + 1
        online = sum(1 for d in self.devices.values()
                     if now - float(d.get("lastSeen") or 0) < 45.0)
        full = sum(1 for r in self.runs.values() if r.get("mode") == "full")
        probe = sum(1 for r in self.runs.values() if r.get("mode") == "probe")
        return {
            "runs": len(self.runs), "full": full, "probe": probe,
            "held": counts.get("HELD", 0), "ready": counts.get("READY", 0),
            "landed": sum(counts.get(k, 0) for k in
                          ("HELD", "READY", "LANDING", "LANDED-FAILED")),
            "goodDraw": counts.get("GOOD-DRAW", 0),
            "badDraw": counts.get("BAD-DRAW", 0),
            "failed": sum(counts.get(k, 0) for k in
                          ("LANDED-FAILED", "NOFAKE", "DIED", "STALLED", "ABORTED")),
            "running": sum(counts.get(k, 0) for k in ("RUNNING", "LANDING", "PENDING")),
            "states": counts,
            "devices": len(self.devices), "online": online,
        }

    def state_snapshot(self, feed_limit=150, runs_limit=120):
        now = time.time()
        with self.lock:
            runs = sorted(self.runs.values(),
                          key=lambda r: max(r.get("lastBeacon") or 0,
                                            r.get("created") or 0),
                          reverse=True)
            devices = sorted(self.devices.values(),
                             key=lambda d: (now - float(d.get("lastSeen") or 0) < 45.0,
                                            float(d.get("lastSeen") or 0)),
                             reverse=True)
            feed = list(self.feed[-feed_limit:])
            return {
                "now": now,
                "stats": self.stats(now),
                "runs": [self.run_brief(r) for r in runs[:runs_limit]],
                "devices": [self.device_brief(d, now) for d in devices],
                "events": feed,
            }

    def feed_events(self, tag=None, limit=200):
        with self.lock:
            rows = self.feed
            if tag:
                rows = [r for r in rows if r.get("tag") == tag]
            return list(rows[-max(1, min(int(limit), FEED_KEEP)):])
