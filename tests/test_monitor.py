"""Run: python3 -m unittest discover -s tests"""
import os
import subprocess
import sys
import unittest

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
