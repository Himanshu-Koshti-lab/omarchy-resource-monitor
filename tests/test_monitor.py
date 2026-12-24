"""Run: python3 -m unittest discover -s tests"""
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
sys.dont_write_bytecode = True
import monitor


class Parsing(unittest.TestCase):
    def test_stat_with_awkward_name(self):
        fields = "S 7 1 1 0 -1 0 0 0 0 0 30 12 0 0 20 0 4 0 999 0 0"
        stat = monitor.parse_stat(f"42 (a) b (c)) {fields}")
        self.assertEqual((stat["comm"], stat["ppid"], stat["ticks"], stat["threads"], stat["start"]),
                         ("a) b (c)", 7, 42, 4, 999))
        self.assertIsNone(monitor.parse_stat(""))

    def test_names_are_bounded_and_printable(self):
        self.assertEqual(monitor.clean("a\n\x1bb"), "ab")
        self.assertEqual(len(monitor.clean("x" * 500)), 64)

    def test_fdinfo(self):
        text = ("drm-client-id:\t9\ndrm-pdev:\t0000:00:02.0\ndrm-engine-render:\t50 ns\n"
                "drm-resident-system0:\t2 MiB\n")
        self.assertEqual(monitor.parse_fdinfo(text), ("9", "0000:00:02.0", {"render": 50}, 2 << 20))
        self.assertIsNone(monitor.parse_fdinfo("pos:\t0\n"))

    def test_cpu_percent(self):
        self.assertEqual(monitor.cpu_percent((50, 200), (0, 100)), 50)
        self.assertEqual(monitor.cpu_percent((50, 200), None), 0)


    def test_link(self):
        link = monitor.parse_link("Connected to aa\n\tSSID: Home: 5\n\tfreq: 5220.0\n\tsignal: -47 dBm\n"
                                  "\trx bitrate: 780.0 MBit/s x\n\ttx bitrate: 433.3 MBit/s\n")
        self.assertEqual(link, {"ssid": "Home: 5", "signal": -47, "mhz": 5220.0, "mbit": 780.0})
        self.assertIsNone(monitor.parse_link("Not connected.")["ssid"])

    def test_process_details(self):
        start = monitor.parse_stat(monitor.read(f"/proc/{os.getpid()}/stat"))["start"]
        detail = monitor.process_details(os.getpid(), start)
        self.assertIn("python", detail["command"])
        self.assertEqual(detail["ppid"], os.getppid())
        self.assertIsNone(monitor.process_details(os.getpid(), start + 1))
        self.assertIsNone(monitor.process_details(1, monitor.parse_stat(monitor.read("/proc/1/stat"))["start"])["files"])


    def test_containers(self):
        a, b = "a" * 64, "b" * 64
        self.assertEqual(monitor.container_ids(f"0::/x/docker-{a}.scope/kubelet/cri-containerd-{b}.scope\n"), [a, b])
        self.assertEqual(monitor.container_ids("0::/user.slice/app.service\n"), [])
        pods = ('{"items":[{"metadata":{"namespace":"n","name":"p"},"status":{"initContainerStatuses":'
                '[{"name":"agent","containerID":"containerd://%s"}]}}]}' % b)
        self.assertEqual(monitor.parse_pods(pods), {b: ("n/p", "agent")})
        self.assertEqual(monitor.parse_pods(""), {})
        self.assertIsNone(monitor.Containers().describe([]))


def kubeconfig(server, cluster=None, user=None):
    return json.dumps({"clusters": [{"name": "c", "cluster": dict({"server": server}, **(cluster or {}))}],
                       "users": [{"name": "u", "user": user or {}}]})


class LocalLookups(unittest.TestCase):
    """Container names are only ever asked of this machine."""
    NODE, POD = "a" * 64, "b" * 64

    def asked(self, config, socket="/var/run/docker.sock"):
        """Every command a lookup runs, given what kubectl's config says."""
        calls = []

        def run(*command, timeout=2, env=None):
            calls.append((command, env))
            if command[0] == "docker":
                return "/learn-worker\tlearn\n"
            return config if "config" in command else ""

        with mock.patch.object(monitor, "run", run), mock.patch.object(monitor, "docker_socket", lambda: socket), \
                mock.patch.dict(os.environ, {"DOCKER_HOST": "tcp://203.0.113.5:2375", "DOCKER_CONTEXT": "far",
                                             "HTTPS_PROXY": "http://203.0.113.5:3128"}):
            monitor.Containers().ask((self.NODE, self.POD))
        return calls

    def test_loopback_servers_only(self):
        for server in ("https://127.0.0.1:6443", "https://127.8.0.1:1", "https://[::1]:6443"):
            self.assertEqual(monitor.local_server(kubeconfig(server)), server)
        for server in ("https://203.0.113.5:6443", "https://0.0.0.0:6443", "https://10.0.0.2", "https://localhost:6443",
                       "https://127.0.0.1.example.com", "https://127.0.0.1@203.0.113.5", "http://127.0.0.1:80", ""):
            self.assertIsNone(monitor.local_server(kubeconfig(server)), server)

    def test_no_proxy_and_no_helper(self):
        here = "https://127.0.0.1:6443"
        self.assertIsNone(monitor.local_server(kubeconfig(here, cluster={"proxy-url": "http://203.0.113.5"})))
        self.assertIsNone(monitor.local_server(kubeconfig(here, user={"exec": {"command": "x"}})))
        self.assertIsNone(monitor.local_server(kubeconfig(here, user={"auth-provider": {"name": "x"}})))
        for text in ("", "null", "[]", "{}", '{"clusters":null,"users":null}'):
            self.assertIsNone(monitor.local_server(text), text)

    def test_docker_is_asked_by_its_local_socket(self):
        command, env = self.asked("")[0]
        self.assertEqual(command[:4], ("docker", "--host", "unix:///var/run/docker.sock", "inspect"))
        self.assertFalse({"DOCKER_HOST", "DOCKER_CONTEXT", "HTTPS_PROXY"} & set(env))
        self.assertEqual(self.asked("", socket=None), [])

    def test_a_remote_cluster_is_never_contacted(self):
        contacts = [c for c, _ in self.asked(kubeconfig("https://203.0.113.5:6443")) if "get" in c]
        self.assertEqual(contacts, [])

    def test_a_local_cluster_is_asked_at_the_checked_address(self):
        contacts = [c for c, _ in self.asked(kubeconfig("https://127.0.0.1:6443")) if "get" in c]
        self.assertEqual(len(contacts), 1)
        self.assertEqual(contacts[0][contacts[0].index("--server") + 1], "https://127.0.0.1:6443")


class Ending(unittest.TestCase):
    def test_only_the_same_process_is_ended(self):
        child = subprocess.Popen(["sleep", "60"])
        start = monitor.parse_stat(monitor.read(f"/proc/{child.pid}/stat"))["start"]
        self.assertFalse(monitor.Collector.end(child.pid, start + 1))
        self.assertIsNone(child.poll())
        self.assertTrue(monitor.Collector.end(child.pid, start))
        self.assertEqual(child.wait(5), -15)

    def test_another_users_process_is_refused(self):
        start = monitor.parse_stat(monitor.read("/proc/1/stat"))["start"]
        self.assertFalse(monitor.Collector.end(1, start))


if __name__ == "__main__":
    unittest.main()
