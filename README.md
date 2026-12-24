# Resource Monitor for Omarchy

A Task Manager style monitor for the [Omarchy](https://omarchy.org) bar: CPU and memory at a glance, and a resizable, keyboard-driven card with everything else.

![Processes, with details of the selected one](preview.png)

![The CPU page](docs/cpu.png)

*Shown with demo data.*

## Features

- **Processes**: sort by any column, group by app, filter by name or PID, and end your own tasks. Details for the selected process include its command, parent, open files and, for containers, the Docker container or kind pod it runs in.
- **CPU**: graph, load per logical processor, clock, temperature, cache, governor.
- **Memory**: use, cache, swap, compressed swap.
- **GPUs**: Intel and NVIDIA side by side. A sleeping NVIDIA GPU is not woken.
- **Disks and network**: activity, throughput, latency, Wi-Fi signal and link speed.
- **Resizable**: drag an edge or corner; the size is remembered.
- **Theme aware**: follows the Omarchy theme and UI scale.

## Install

```bash
omarchy plugin add https://github.com/Himanshu-Koshti-lab/omarchy-resource-monitor.git --enable
```

After updating it, run `omarchy restart shell` so the bar loads the new version.

## Remove

```bash
omarchy plugin remove himanshu.resource-monitor
```

## Use

Left click opens the card and right click opens btop. Omarchy's `Super+Ctrl+1…9` hotkeys open the panels in the bar's right section by position, this one included.

| Keys | Action |
| --- | --- |
| `Tab` / `Shift+Tab`, `Alt+1…9` | Switch section |
| `↑ ↓`, `PgUp` / `PgDn` | Select a process |
| `← →`, `Enter` | Expand or collapse an app |
| `Delete`, then `Enter` | End the selected task (`Esc` cancels) |
| `Alt+← →`, `Alt+↑ ↓` | Sort column, sort direction |
| `Ctrl+F`, `Ctrl+G` | Filter, group by app |
| `Ctrl+arrows`, `Ctrl++` / `Ctrl+-` | Resize |
| `Ctrl+0` | Default size (or double-click an edge) |
| `F1` | List the shortcuts |
| `Esc` | Cancel, clear the filter, or close |

## Settings

Set on the widget's entry in `~/.config/omarchy/shell.json`:

| Key | Default | Meaning |
| --- | --- | --- |
| `interval` | `2` | Seconds between samples |
| `width`, `height` | `860`, `540` | Card size, written when you resize it |

## How it works

`monitor.py` (Python standard library only) reads `/proc`, `/sys` and NVIDIA's NVML, and prints one JSON sample per line for the QML to draw. While the card is closed it only reads the cheap totals.

It only talks to your own machine. When you select a process that runs in a container, it looks up the container's name:

- **Docker** is asked through its local socket (`/var/run/docker.sock`, or the rootless one in `/run/user/<uid>`). `DOCKER_HOST` and Docker contexts are ignored, so a remote Docker is never contacted.
- **kind**: if the container is a kind node, `kubectl` lists that cluster's pods, but only when the cluster's API server in your kubeconfig is a loopback address such as `127.0.0.1`, with no proxy and no credential helper. Otherwise the lookup is skipped.

## Dependencies

Python 3.9 or newer, which Omarchy includes. Optional tools: `lspci` (GPU names), `iw` and `ip` (network details), `docker` and `kubectl` (container names), `btop` (right click).

## Tests

```bash
node tests/test_model.js
python3 -m unittest discover -s tests
```

## License

[MIT](LICENSE)
