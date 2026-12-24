"""Collector for the resource monitor: prints one JSON sample per line.

Usage: monitor.py [interval-seconds]

Commands on stdin, one per line:
  full              also sample GPUs, cores and processes (the card is open)
  lite              only the cheap totals (the card is closed)
  watch PID START   add that process's details to every full sample
  watch             stop doing so
  end PID START     SIGTERM that process, if it is the user's and still the
                    same one (START is its start time, so a reused PID is safe)
Exits when stdin closes, so it never outlives the shell.
"""

import ctypes
import glob
import ipaddress
import json
import os
import pwd
import re
import select
import signal
import stat as filestat
import subprocess
import sys
import threading
import time
import urllib.parse

HZ = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")
NCPU = os.cpu_count() or 1
UID = os.getuid()
LINK_ROUNDS = 5  # samples between asking for Wi-Fi signal and addresses
FD_RESCAN = 5  # samples between looking for newly opened GPU handles
PCI_ADDRESS = re.compile(r"[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f]")


def read(path, limit=65536):
    try:
        with open(path, "rb", buffering=0) as f:
            return f.read(limit).decode("utf-8", "replace")
    except OSError:
        return ""


def read_int(path):
    try:
        return int(read(path).strip())
    except ValueError:
        return None


def clean(text, limit=64):
    """Process and device names are untrusted: printable and bounded."""
    return "".join(c for c in str(text) if c.isprintable())[:limit].strip()


def rate(now, before, seconds):
    if before is None or seconds <= 0:
        return 0
    return max(0, now - before) / seconds


def percent(value):
    return round(max(0.0, min(100.0, value)), 1)


# --- NVIDIA, through the driver's own library ------------------------------

class Utilization(ctypes.Structure):
    _fields_ = [("gpu", ctypes.c_uint), ("memory", ctypes.c_uint)]


class Memory(ctypes.Structure):
    _fields_ = [(n, ctypes.c_ulonglong) for n in ("total", "free", "used")]


class ProcessSample(ctypes.Structure):
    _fields_ = [("pid", ctypes.c_uint), ("stamp", ctypes.c_ulonglong),
                ("sm", ctypes.c_uint), ("mem", ctypes.c_uint),
                ("enc", ctypes.c_uint), ("dec", ctypes.c_uint)]


class Opening(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True)
        self.lib = None
        self.start()

    def run(self):
        try:
            lib = ctypes.CDLL("libnvidia-ml.so.1")
            if lib.nvmlInit_v2() == 0:
                self.lib = lib
        except (OSError, AttributeError):
            pass


class Nvml:
    """Open only while the card is: a held handle keeps the GPU awake."""

    def __init__(self):
        self.lib = None
        self.handles = {}
        self.opening = None

    def open(self):
        """True once ready. A cold driver takes seconds, so it opens aside."""
        if self.lib:
            return True
        if self.opening is None:
            self.opening = Opening()
        if self.opening.is_alive():
            return False
        self.lib = self.opening.lib
        return self.lib is not None

    def close(self):
        if self.opening:
            self.opening.join()
            if self.opening.lib:
                self.opening.lib.nvmlShutdown()
        self.lib = self.opening = None
        self.handles = {}

    def uint(self, function, handle, *args):
        value = ctypes.c_uint()
        try:
            ok = getattr(self.lib, function)(handle, *args, ctypes.byref(value)) == 0
        except AttributeError:
            return None
        return value.value if ok else None

    def first(self, function, handle):
        """For readings that come with their sampling period behind them."""
        value, period = ctypes.c_uint(), ctypes.c_uint()
        ok = getattr(self.lib, function)(handle, ctypes.byref(value), ctypes.byref(period)) == 0
        return value.value if ok else None

    def sample(self, address):
        """(device readings, {pid: percent}) or None when unreadable."""
        if not self.open():
            return None
        handle = self.handles.get(address)
        if handle is None:
            handle = ctypes.c_void_p()
            if self.lib.nvmlDeviceGetHandleByPciBusId_v2(address.encode(), ctypes.byref(handle)) != 0:
                return None
            self.handles[address] = handle
        out = {}
        use = Utilization()
        if self.lib.nvmlDeviceGetUtilizationRates(handle, ctypes.byref(use)) == 0:
            out["util"] = percent(use.gpu)
        mem = Memory()
        if self.lib.nvmlDeviceGetMemoryInfo(handle, ctypes.byref(mem)) == 0:
            out["memUsed"], out["memTotal"] = mem.used, mem.total
        out["temp"] = self.uint("nvmlDeviceGetTemperature", handle, 0)
        power = self.uint("nvmlDeviceGetPowerUsage", handle)
        out["power"] = None if power is None else power / 1000
        out["clock"] = self.uint("nvmlDeviceGetClockInfo", handle, 0)
        out["memClock"] = self.uint("nvmlDeviceGetClockInfo", handle, 2)
        limit = self.uint("nvmlDeviceGetEnforcedPowerLimit", handle)
        out["powerLimit"] = None if limit is None else limit / 1000
        out["state"] = self.uint("nvmlDeviceGetPerformanceState", handle)
        out["pcieGen"] = self.uint("nvmlDeviceGetCurrPcieLinkGeneration", handle)
        out["pcieWidth"] = self.uint("nvmlDeviceGetCurrPcieLinkWidth", handle)
        out["encoder"] = self.first("nvmlDeviceGetEncoderUtilization", handle)
        out["decoder"] = self.first("nvmlDeviceGetDecoderUtilization", handle)
        version = ctypes.create_string_buffer(80)
        if self.lib.nvmlSystemGetDriverVersion(version, 80) == 0:
            out["driver"] = "nvidia " + clean(version.value.decode("ascii", "replace"), 32)

        samples = (ProcessSample * 256)()
        count = ctypes.c_uint(256)
        since = ctypes.c_ulonglong(int((time.time() - 2.5) * 1e6))
        latest = {}
        if self.lib.nvmlDeviceGetProcessUtilization(handle, samples, ctypes.byref(count), since) == 0:
            for s in samples[:min(count.value, 256)]:
                if s.pid and s.stamp >= latest.get(s.pid, (0, 0))[0]:
                    latest[s.pid] = (s.stamp, percent(max(s.sm, s.enc, s.dec)))
        return out, {pid: v for pid, (_, v) in latest.items()}


# --- Static hardware -------------------------------------------------------

def find_gpus():
    found = {}
    for card in os.listdir("/sys/class/drm") if os.path.isdir("/sys/class/drm") else []:
        if not re.fullmatch(r"card\d+", card):
            continue
        address = os.path.basename(os.path.realpath(f"/sys/class/drm/{card}/device"))
        if not PCI_ADDRESS.fullmatch(address):
            continue
        driver = os.path.basename(os.path.realpath(f"/sys/class/drm/{card}/device/driver"))
        found[address] = {"card": card, "address": address, "driver": driver, "name": gpu_name(address)}
    return [found[a] for a in sorted(found)]


def gpu_name(address):
    try:
        line = subprocess.run(["lspci", "-mm", "-s", address], capture_output=True, text=True, timeout=3).stdout
    except (OSError, subprocess.SubprocessError):
        return address
    fields = re.findall(r'"([^"]*)"', line)
    if len(fields) < 3:
        return address
    vendor = fields[1].split()[0]
    marketing = re.search(r"\[(.+)\]", fields[2])
    return clean(f"{vendor} {marketing.group(1) if marketing else fields[2]}")


def find_cpu_temp():
    base = "/sys/class/hwmon"
    for h in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        if read(f"{base}/{h}/name").strip() in ("coretemp", "k10temp", "zenpower", "cpu_thermal"):
            return f"{base}/{h}/temp1_input"
    return None


def cpu_facts():
    """What never changes: physical cores, top clock, last-level cache."""
    base = "/sys/devices/system/cpu"
    cores = {(read(f"{t}/physical_package_id").strip(), read(f"{t}/core_id").strip())
             for t in glob.glob(f"{base}/cpu[0-9]*/topology")}
    top = [v for v in map(read_int, glob.glob(f"{base}/cpu[0-9]*/cpufreq/cpuinfo_max_freq")) if v]
    cache = re.match(r"(\d+)K", read(f"{base}/cpu0/cache/index3/size"))
    return {"physical": len(cores) or None, "maxMhz": max(top) / 1000 if top else None,
            "cache": int(cache[1]) * 1024 if cache else None}


def cpu_name():
    m = re.search(r"^model name\s*:\s*(.+)$", read("/proc/cpuinfo"), re.M)
    return clean(re.sub(r"\((R|TM)\)", "", m.group(1))) if m else ""


# --- Parsers ---------------------------------------------------------------

def parse_cpu(text):
    """{'cpu': (idle, total), 'cpu0': ...} in jiffies."""
    out = {}
    for line in text.splitlines():
        if not line.startswith("cpu"):
            break
        name, *values = line.split()
        n = [int(v) for v in values[:8]]
        out[name] = (n[3] + n[4], sum(n))
    return out


def cpu_percent(now, before):
    if not before or now[1] <= before[1]:
        return 0.0
    return percent(100 * (1 - (now[0] - before[0]) / (now[1] - before[1])))


def parse_stat(text):
    """/proc/PID/stat; the name may itself hold spaces and parentheses."""
    start, end = text.find("("), text.rfind(")")
    fields = text[end + 1:].split()
    if start < 0 or len(fields) < 20:
        return None
    return {"comm": text[start + 1:end], "ppid": int(fields[1]),
            "ticks": int(fields[11]) + int(fields[12]),
            "threads": int(fields[17]), "start": int(fields[19])}


def parse_fdinfo(text):
    """A DRM client's (id, address, {engine: busy ns}, resident bytes)."""
    client = address = None
    engines = {}
    resident = 0
    for line in text.splitlines():
        key, _, value = line.partition(":")
        value = value.strip()
        if key == "drm-client-id":
            client = value
        elif key == "drm-pdev":
            address = value
        elif key.startswith("drm-engine-") and value.endswith(" ns"):
            engines[key[11:]] = int(value[:-3])
        elif key.startswith("drm-resident-"):
            number, _, unit = value.partition(" ")
            resident += int(number) * {"KiB": 1024, "MiB": 1 << 20}.get(unit, 1)
    return (client, address, engines, resident) if client and address and engines else None


def parse_link(text):
    """`iw dev X link`: network name, signal and link rates."""
    ssid = re.search(r"^\s*SSID: (.+)$", text, re.M)
    signal_ = re.search(r"signal: (-?\d+) dBm", text)
    freq = re.search(r"freq: ([\d.]+)", text)
    rates = [float(v) for v in re.findall(r"[rt]x bitrate: ([\d.]+) MBit/s", text)]
    return {"ssid": clean(ssid[1]) if ssid else None, "signal": int(signal_[1]) if signal_ else None,
            "mhz": float(freq[1]) if freq else None, "mbit": max(rates) if rates else None}


def run(*command, timeout=2, env=None):
    try:
        return subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              errors="replace", timeout=timeout, env=env).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def container_ids(text):
    """IDs in /proc/PID/cgroup, outermost first: a kind node, then its pod's."""
    return list(dict.fromkeys(re.findall(r"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])", text)))


def parse_pods(text):
    """`kubectl get pods -A -o json` as {container ID: (namespace/pod, container)}."""
    found = {}
    try:
        items = json.loads(text)["items"]
    except (ValueError, KeyError, TypeError):
        return found
    for pod in items:
        name = f"{pod['metadata'].get('namespace', '')}/{pod['metadata'].get('name', '')}"
        status = pod.get("status", {})
        for kind in ("initContainerStatuses", "containerStatuses", "ephemeralContainerStatuses"):
            for c in status.get(kind) or []:
                found[c.get("containerID", "").rpartition("/")[2]] = (clean(name, 160), clean(c.get("name", "")))
    return found


def local_environment():
    """The environment without what points Docker or kubectl elsewhere."""
    return {k: v for k, v in os.environ.items()
            if not k.startswith("DOCKER_") and k.lower() not in ("http_proxy", "https_proxy", "all_proxy")}


def docker_socket():
    """This machine's Docker socket: the system's, or a rootless one."""
    for path in ("/var/run/docker.sock", f"/run/user/{UID}/docker.sock"):
        try:
            if filestat.S_ISSOCK(os.stat(path).st_mode):
                return path
        except OSError:
            pass
    return None


def local_server(text):
    """The API server in `kubectl config view --minify -o json`, or None unless
    it is a loopback address reached directly and without running a helper."""
    try:
        config = json.loads(text)
        (cluster,), (user,) = config["clusters"], config["users"]
        cluster, user = cluster["cluster"], user["user"]
        server = cluster["server"]
        url = urllib.parse.urlsplit(server)
        # An address, not a name: a name could resolve to anywhere.
        if url.scheme != "https" or not ipaddress.ip_address(url.hostname).is_loopback:
            return None
        if cluster.get("proxy-url") or user.get("exec") or user.get("auth-provider"):
            return None
        return server
    except (ValueError, KeyError, TypeError, AttributeError):
        return None


class Containers:
    """Names for container IDs, asked of Docker and, inside a kind node, of
    that kind cluster. Only this machine is ever asked: Docker by its local
    socket, whatever DOCKER_HOST or the Docker context say, and a cluster only
    when its API server is on a loopback address. The asking happens on a
    thread, since either may be slow or down."""

    RETRY = 15

    def __init__(self):
        self.known = {}
        self.asked = {}
        self.thread = None

    def describe(self, ids):
        if not ids:
            return None
        key = tuple(ids)
        if key not in self.known and not (self.thread and self.thread.is_alive()) \
                and time.monotonic() - self.asked.get(key, -self.RETRY) >= self.RETRY:
            self.asked[key] = time.monotonic()
            self.thread = threading.Thread(target=self.ask, args=(key,), daemon=True)
            self.thread.start()
        pending = bool(self.thread and self.thread.is_alive())
        return dict(self.known.get(key) or {"pending": pending}, id=ids[-1][:12])

    def ask(self, key):
        socket, env = docker_socket(), local_environment()
        if not socket:
            return
        line = run("docker", "--host", "unix://" + socket, "inspect", "--type", "container", "--format",
                   '{{.Name}}\t{{index .Config.Labels "io.x-k8s.kind.cluster"}}', key[0], env=env)
        name, _, cluster = line.strip().partition("\t")
        if not name:
            return
        found = {"name": clean(name.lstrip("/"))}
        if len(key) > 1:
            if not re.fullmatch(r"[a-z0-9.-]+", cluster):
                return
            context = "kind-" + cluster
            # Reads the kubeconfig only; nothing is contacted yet.
            server = local_server(run("kubectl", "config", "view", "--minify", "--context", context,
                                      "-o", "json", env=env))
            if not server:
                return
            # The address just checked is passed along, so no other can be used.
            pods = parse_pods(run("kubectl", "--context", context, "--server", server, "--request-timeout=4s",
                                  "get", "pods", "-A", "-o", "json", timeout=5, env=env))
            if key[-1] not in pods:
                return
            pod, container = pods[key[-1]]
            found = {"node": found["name"], "pod": pod, "name": container}
        self.known[key] = found


def process_details(pid, start):
    """More on one process. Anything unreadable is left None."""
    stat = parse_stat(read(f"/proc/{pid}/stat"))
    if not stat or stat["start"] != start:
        return None
    status = dict(re.findall(r"^(\w+):\s*(.*)$", read(f"/proc/{pid}/status"), re.M))

    def size(key):
        m = re.match(r"(\d+) kB", status.get(key, ""))
        return int(m[1]) * 1024 if m else None

    try:
        uid = int(status["Uid"].split()[0])
        user = pwd.getpwuid(uid).pw_name
    except KeyError:
        user = str(uid) if "Uid" in status else ""
    try:
        files = len(os.listdir(f"/proc/{pid}/fd"))
    except OSError:
        files = None
    try:
        age = float(read("/proc/uptime").split()[0]) - start / HZ
    except (IndexError, ValueError):
        age = None
    parent = parse_stat(read(f"/proc/{stat['ppid']}/stat"))
    return {"pid": pid, "start": start, "user": clean(user, 32), "state": status.get("State", "?")[:1],
            "parent": clean(parent["comm"]) if parent else "", "ppid": stat["ppid"],
            "threads": stat["threads"], "age": age, "cpuSeconds": stat["ticks"] / HZ,
            "resident": size("VmRSS"), "swap": size("VmSwap"), "files": files,
            "command": clean(read(f"/proc/{pid}/cmdline", 4096).replace("\0", " "), 600)}


# --- Collector -------------------------------------------------------------

class Collector:
    def __init__(self):
        self.gpus = find_gpus()
        self.temp_path = find_cpu_temp()
        self.cpu_model = cpu_name()
        self.cpu_facts = cpu_facts()
        self.watched = None
        self.containers = Containers()
        self.nvml = Nvml()
        self.full = False
        self.stamp = None
        self.cpu = {}
        self.io = {}
        self.reset_full()

    def reset_full(self):
        self.full_stamp = None
        self.procs = {}
        self.names = {}
        self.fds = {}
        self.engines = {}
        self.rc6 = {}
        self.links = {}
        self.round = 0

    def set_full(self, full):
        if full == self.full:
            return
        self.full = full
        self.reset_full()
        if not full:
            self.watched = None
            self.nvml.close()

    def sample(self):
        now = time.monotonic()
        seconds = now - self.stamp if self.stamp else 0
        self.stamp = now
        stat = read("/proc/stat", 1 << 20)
        cpu = parse_cpu(stat)
        # Rates over a moment are noise: shown, but kept out of the graphs.
        out = {"full": self.full, "brief": seconds < 0.6, "cpu": self.sample_cpu(cpu), "mem": self.sample_memory(),
               "disks": self.sample_disks(seconds), "nets": self.sample_nets(seconds)}
        if self.full:
            out["cpu"]["cores"] = [cpu_percent(cpu[f"cpu{i}"], self.cpu.get(f"cpu{i}"))
                                   for i in range(4096) if f"cpu{i}" in cpu] if self.cpu else []
            out["cpu"].update(self.cpu_facts)
            switches = re.search(r"^ctxt (\d+)", stat, re.M)
            before = self.io.get("ctxt")
            self.io["ctxt"] = int(switches[1]) if switches else None
            out["cpu"]["switches"] = round(rate(self.io["ctxt"], before, seconds)) if switches else None
            out["cpu"]["files"] = int((read("/proc/sys/fs/file-nr").split() or [0])[0])
            out["cpu"]["governor"] = clean(read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"), 24)
            self.sample_full(out)
            if self.watched:
                out["detail"] = self.details()
        self.cpu = cpu
        return out

    def details(self):
        found = process_details(*self.watched)
        if found:
            found["container"] = self.containers.describe(container_ids(read(f"/proc/{found['pid']}/cgroup")))
        return found

    def sample_cpu(self, cpu):
        temp = read_int(self.temp_path) if self.temp_path else None
        clocks = []
        if self.full:
            clocks = [c for c in (read_int(f"/sys/devices/system/cpu/cpu{i}/cpufreq/scaling_cur_freq")
                                  for i in range(NCPU)) if c]
        try:
            uptime = float(read("/proc/uptime").split()[0])
        except (IndexError, ValueError):
            uptime = None
        return {"name": self.cpu_model, "util": cpu_percent(cpu["cpu"], self.cpu.get("cpu")),
                "temp": temp / 1000 if temp is not None else None,
                "mhz": sum(clocks) / len(clocks) / 1000 if clocks else None,
                "count": NCPU, "load": list(os.getloadavg()), "uptime": uptime}

    def sample_memory(self):
        kb = {m[1]: int(m[2]) * 1024 for m in re.finditer(r"^(\w+):\s+(\d+)", read("/proc/meminfo"), re.M)}
        total, available = kb.get("MemTotal", 0), kb.get("MemAvailable", 0)
        zram = read("/sys/block/zram0/mm_stat").split()
        return {"committed": kb.get("Committed_AS", 0), "commitLimit": kb.get("CommitLimit", 0),
                "shared": kb.get("Shmem", 0), "dirty": kb.get("Dirty", 0) + kb.get("Writeback", 0),
                "kernel": kb.get("Slab", 0) + kb.get("KernelStack", 0) + kb.get("PageTables", 0),
                "zramData": int(zram[0]) if len(zram) > 2 else None,
                "zramUsed": int(zram[2]) if len(zram) > 2 else None,
                "total": total, "used": total - available, "available": available,
                "cached": kb.get("Cached", 0) + kb.get("SReclaimable", 0) + kb.get("Buffers", 0),
                "swapTotal": kb.get("SwapTotal", 0), "swapUsed": kb.get("SwapTotal", 0) - kb.get("SwapFree", 0),
                "util": percent(100 * (total - available) / total) if total else 0}

    def delta(self, key, value, seconds):
        before = self.io.get(key)
        self.io[key] = value
        return rate(value, before, seconds)

    def sample_disks(self, seconds):
        out = []
        for name in sorted(os.listdir("/sys/block")):
            if not os.path.exists(f"/sys/block/{name}/device"):
                continue
            stat = read(f"/sys/block/{name}/stat").split()
            size = read_int(f"/sys/block/{name}/size") or 0
            if len(stat) < 10 or not size:
                continue
            disk = {"id": clean(name, 32), "size": size * 512,
                    "read": self.delta(name + ":r", int(stat[2]) * 512, seconds),
                    "write": self.delta(name + ":w", int(stat[6]) * 512, seconds),
                    "util": percent(self.delta(name + ":t", int(stat[9]), seconds) / 10)}
            if self.full:
                disk["name"] = clean(read(f"/sys/block/{name}/device/model"))
                disk["used"], disk["mounted"], disk["types"] = self.filesystem_use(name)
                done = self.delta(name + ":n", int(stat[0]) + int(stat[4]), seconds)
                waited = self.delta(name + ":w8", int(stat[3]) + int(stat[7]), seconds)
                disk["iops"] = round(done)
                disk["latency"] = waited / done if done else None
                disk["readTotal"], disk["writeTotal"] = int(stat[2]) * 512, int(stat[6]) * 512
                heat = [read_int(p) for p in glob.glob(f"/sys/block/{glob.escape(name)}/device/hwmon*/temp1_input")]
                disk["temp"] = heat[0] / 1000 if heat and heat[0] is not None else None
            out.append(disk)
        return out[:8]

    @staticmethod
    def filesystem_use(disk):
        used = mounted = 0
        seen, types = set(), []
        for line in read("/proc/self/mounts", 1 << 20).splitlines():
            source, target, kind = line.split()[:3]
            if source in seen or not re.fullmatch(f"/dev/{re.escape(disk)}(p?\\d+)?", source):
                continue
            seen.add(source)
            if kind not in types:
                types.append(clean(kind, 16))
            try:
                fs = os.statvfs(target.encode().decode("unicode_escape"))
            except (OSError, UnicodeError):
                continue
            used += (fs.f_blocks - fs.f_bfree) * fs.f_frsize
            mounted += fs.f_blocks * fs.f_frsize
        return used, mounted, types[:4]

    def sample_nets(self, seconds):
        out = []
        for name in sorted(os.listdir("/sys/class/net")):
            base = f"/sys/class/net/{name}"
            if not os.path.exists(f"{base}/device") or read(f"{base}/operstate").strip() != "up":
                continue
            received = read_int(f"{base}/statistics/rx_bytes") or 0
            sent = read_int(f"{base}/statistics/tx_bytes") or 0
            wifi = os.path.isdir(f"{base}/wireless")
            net = {"id": clean(name, 32), "wifi": wifi,
                   "rx": self.delta(name + ":rx", received, seconds),
                   "tx": self.delta(name + ":tx", sent, seconds)}
            if self.full:
                if name not in self.links or self.round % LINK_ROUNDS == 0:
                    self.links[name] = self.link(name, wifi)
                net.update(self.links[name], rxTotal=received, txTotal=sent)
            out.append(net)
        return out[:4]

    @staticmethod
    def link(name, wifi):
        facts = parse_link(run("iw", "dev", name, "link")) if wifi else {}
        if not wifi:
            speed = read_int(f"/sys/class/net/{name}/speed")
            facts["mbit"] = speed if speed and speed > 0 else None
        address = re.search(r"inet ([\d.]+)", run("ip", "-4", "-o", "addr", "show", "dev", name))
        facts["ip"] = address[1] if address else None
        return facts

    # The rest runs only while the card is open.

    def sample_full(self, out):
        now = time.monotonic()
        seconds = now - self.full_stamp if self.full_stamp else 0
        self.full_stamp = now
        table = self.scan_processes(seconds)
        busy, resident, by_pid = self.scan_drm(table, seconds)

        gpus = []
        for index, gpu in enumerate(self.gpus):
            reading = {"name": gpu["name"], "id": gpu["address"], "asleep": False}
            device = f"/sys/bus/pci/devices/{gpu['address']}"
            shares = by_pid.get(gpu["address"], {})
            if gpu["driver"] == "nvidia":
                # Asking a sleeping GPU anything would wake it.
                if read(f"{device}/power/runtime_status").strip() == "suspended":
                    reading["asleep"] = True
                else:
                    answer = self.nvml.sample(gpu["address"])
                    if answer:
                        reading.update(answer[0])
                        shares = answer[1]
            else:
                reading["shared"] = resident.get(gpu["address"], 0)
                reading["clock"] = read_int(f"/sys/class/drm/{gpu['card']}/gt_act_freq_mhz")
                reading["maxClock"] = read_int(f"/sys/class/drm/{gpu['card']}/gt_max_freq_mhz")
                reading["driver"] = clean(gpu["driver"], 32)
                reading["engines"] = {clean(k, 24): percent(v) for k, v in busy.get(gpu["address"], {}).items()}
                if gpu["address"] in busy:
                    reading["util"] = percent(max(busy[gpu["address"]].values(), default=0))
                else:
                    reading["util"] = self.awake_share(gpu, seconds)
            for pid, share in shares.items():
                if pid in table:
                    table[pid]["gpu"][index] = share
            gpus.append(reading)
        out["gpus"] = gpus
        out["threads"] = sum(p.pop("threads") for p in table.values())
        # Kernel threads only matter when one is busy.
        out["procs"] = [p for p in table.values() if not p.pop("kernel") or p["cpu"] >= 0.1]
        self.round += 1

    def awake_share(self, gpu, seconds):
        """No readable clients: how long the GPU was out of its idle state."""
        idle = read_int(f"/sys/class/drm/{gpu['card']}/gt/gt0/rc6_residency_ms")
        before = self.rc6.get(gpu["card"])
        self.rc6[gpu["card"]] = idle
        if idle is None or before is None or seconds <= 0:
            return None
        return percent(100 - (idle - before) / seconds / 10)

    def scan_processes(self, seconds):
        table, seen = {}, {}
        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            stat = parse_stat(read(f"/proc/{entry}/stat"))
            if not stat:
                continue
            pid = int(entry)
            key = (pid, stat["start"])
            try:
                uid = os.stat(f"/proc/{entry}").st_uid
                pages = read(f"/proc/{entry}/statm").split()
                memory = max(0, int(pages[1]) - int(pages[2])) * PAGE
            except (OSError, IndexError, ValueError):
                continue
            moved = None
            if uid == UID:
                io = dict(re.findall(r"^(read_bytes|write_bytes): (\d+)", read(f"/proc/{entry}/io"), re.M))
                if io:
                    moved = sum(int(v) for v in io.values())
            before = self.procs.get(key)
            seen[key] = (stat["ticks"], moved)
            cpu = disk = 0
            if before:
                cpu = percent(100 * rate(stat["ticks"], before[0], seconds) / HZ / NCPU)
                if moved is not None:
                    disk = rate(moved, before[1], seconds)
            table[pid] = {"pid": pid, "start": stat["start"], "name": self.name(key, stat["comm"]),
                          "cpu": cpu, "mem": memory, "disk": round(disk), "gpu": [0] * len(self.gpus),
                          "own": uid == UID, "threads": stat["threads"],
                          "kernel": pid == 2 or stat["ppid"] == 2}
        self.procs = seen
        self.names = {k: v for k, v in self.names.items() if k in seen}
        return table

    def name(self, key, comm):
        """The kernel cuts names at 15 characters, and Node calls itself
        MainThread; the command line has the real name of both."""
        cached = self.names.get(key)
        if cached and cached[0] == comm:
            return cached[1]
        name = comm
        if len(comm) >= 15 or comm == "MainThread":
            first = os.path.basename(read(f"/proc/{key[0]}/cmdline", 4096).split("\0")[0])
            if first and (first.startswith(comm) or comm == "MainThread"):
                name = first
        name = clean(name) or str(key[0])
        self.names[key] = (comm, name)
        return name

    def scan_drm(self, table, seconds):
        """Engine time per GPU and per process, from every client we may read."""
        rescan = self.round % FD_RESCAN == 0
        fds, clients = {}, {}
        for pid, process in table.items():
            if not process["own"]:
                continue
            key = (pid, process["start"])
            if rescan or key not in self.fds:
                found = []
                try:
                    for fd in os.listdir(f"/proc/{pid}/fd"):
                        try:
                            if os.readlink(f"/proc/{pid}/fd/{fd}").startswith("/dev/dri/"):
                                found.append(fd)
                        except OSError:
                            pass
                except OSError:
                    pass
                fds[key] = found
            else:
                fds[key] = self.fds[key]
            for fd in fds[key]:
                try:
                    info = parse_fdinfo(read(f"/proc/{pid}/fdinfo/{fd}"))
                except ValueError:
                    info = None
                if info:
                    # One client can be open several times, and in several processes.
                    clients.setdefault((info[1], info[0]), (pid, info[2], info[3]))
        self.fds = fds

        busy, resident, usage, engines = {}, {}, {}, {}
        for client, (pid, times, size) in clients.items():
            address = client[0]
            resident[address] = resident.get(address, 0) + size
            total = busy.setdefault(address, {})
            for engine, spent in times.items():
                engines[client + (engine,)] = spent
                share = rate(spent, self.engines.get(client + (engine,)), seconds) / 1e7
                total[engine] = total.get(engine, 0) + share
                mine = usage.setdefault(address, {}).setdefault(pid, {})
                mine[engine] = mine.get(engine, 0) + share
        self.engines = engines
        by_pid = {a: {pid: percent(max(e.values())) for pid, e in pids.items()} for a, pids in usage.items()}
        return busy, resident, by_pid

    @staticmethod
    def end(pid, start):
        """Pin the process first, so nothing else can take its PID meanwhile."""
        try:
            handle = os.pidfd_open(pid)
        except OSError:
            return False
        try:
            stat = parse_stat(read(f"/proc/{pid}/stat"))
            if not stat or stat["start"] != start or os.stat(f"/proc/{pid}").st_uid != UID:
                return False
            signal.pidfd_send_signal(handle, signal.SIGTERM)
            return True
        except OSError:
            return False
        finally:
            os.close(handle)


def emit(value):
    sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main():
    try:
        interval = max(1.0, min(60.0, float(sys.argv[1])))
    except (IndexError, ValueError):
        interval = 2.0
    collector = Collector()
    collector.sample()  # rates need two readings
    due = time.monotonic() + 0.3
    pending = b""
    while True:
        ready, _, _ = select.select([0], [], [], max(0, due - time.monotonic()))
        if ready:
            chunk = os.read(0, 4096)
            if not chunk:
                return
            *lines, pending = (pending + chunk).split(b"\n")
            for line in lines:
                words = line.decode("ascii", "replace").split()
                if words in (["full"], ["lite"]):
                    collector.set_full(words == ["full"])
                    if collector.full:
                        # Show the list at once; its rates follow shortly.
                        emit(collector.sample())
                        due = time.monotonic() + 0.7
                elif words == ["watch"]:
                    collector.watched = None
                elif len(words) == 3 and words[0] == "watch" and words[1].isdigit() and words[2].isdigit():
                    collector.watched = (int(words[1]), int(words[2]))
                    emit({"detail": collector.details()})
                elif len(words) == 3 and words[0] == "end" and words[1].isdigit() and words[2].isdigit():
                    pid = int(words[1])
                    emit({"ended": pid, "ok": collector.end(pid, int(words[2]))})
                    due = min(due, time.monotonic() + 0.4)
            continue
        emit(collector.sample())
        due = time.monotonic() + interval


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, BrokenPipeError):
        pass
