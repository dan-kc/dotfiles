"""Data for the Eww status panel; stdout is one JSON value per poll."""

import json
import math
from pathlib import Path
import re
import subprocess
import sys
import time


def battery(root=Path("/sys/class/power_supply")):
    # Discover the laptop battery rather than assuming it is called BAT0.
    for supply in sorted(root.glob("*")):
        try:
            if (supply / "type").read_text().strip() != "Battery":
                continue
            if (supply / "present").exists() and (supply / "present").read_text().strip() == "0":
                continue
            percent = max(0, min(100, int((supply / "capacity").read_text())))
            state = (supply / "status").read_text().strip()
            return {"available": True, "percent": percent, "status": state}
        except (OSError, ValueError):
            continue
    return {"available": False, "percent": 0, "status": "No battery detected"}


def memory(root=Path("/proc")):
    info = {}
    for line in (root / "meminfo").read_text().splitlines():
        key, value, *_ = line.split()
        info[key.rstrip(":")] = int(value)
    total, swap = info["MemTotal"], info["SwapTotal"]
    used = total - info["MemAvailable"]
    swapped = swap - info["SwapFree"]
    pressure = None
    try:
        for line in (root / "pressure/memory").read_text().splitlines():
            if line.startswith("some "):
                pressure = float(line.split()[1].split("=")[1])
    except OSError:
        pass  # PSI is optional.

    def amount(kib):
        if 0 < kib < 104858:
            return f"{max(1, round(kib / 1024))} MiB"
        return f"{kib / 1048576:.1f} GiB"

    return {
        "ram": 100 * used / total,
        "ram_text": f"{amount(used)} / {amount(total)}",
        "swap": 100 * swapped / swap if swap else 0,
        "swap_text": f"{amount(swapped)} / {amount(swap)}" if swap else "Off",
        "pressure": pressure,
        "pressure_text": f"{pressure:.1f}% stalls" if pressure is not None else "PSI unavailable",
    }


class MemoryAlerts:
    """Notify on rising edges. Require a minute of recovery before rearming."""

    def __init__(self):
        self.active = {}
        self.pressure_since = None

    def update(self, data, now):
        swap, ram = data["swap"], data["ram"]
        pressure = data["pressure"] or 0
        if pressure < 10:
            self.pressure_since = None
        elif self.pressure_since is None:
            self.pressure_since = now
        sustained = self.pressure_since is not None and now - self.pressure_since >= 10
        conditions = [
            ("Swap in use", swap > 0, swap == 0),
            ("Swap at 25%", swap >= 25, swap < 20),
            ("Swap at 50%", swap >= 50, swap < 45),
            ("Swap at 75%", swap >= 75, swap < 70),
            ("Low available RAM", ram >= 90, ram < 85),
            ("Memory pressure", sustained, pressure < 5),
        ]
        event = None
        for title, triggered, recovered in conditions:
            if title not in self.active:
                if triggered:
                    self.active[title] = None
                    event = title  # Show only the most urgent simultaneous crossing.
            elif not recovered:
                self.active[title] = None
            elif self.active[title] is None:
                self.active[title] = now
            elif now - self.active[title] >= 60:
                del self.active[title]
                if title == "Swap in use":
                    event = event or "Swap cleared"
        return event


def desktop(*args):
    try:
        subprocess.run(args, check=True, timeout=4)
    except (OSError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)


def largest_process(root=Path("/proc")):
    # Sample only on alerts. Processes may disappear or be inaccessible.
    largest = 0
    name = ""
    for path in root.glob("[0-9]*/status"):
        try:
            lines = path.read_text(errors="replace").splitlines()
            for line in lines:
                if line.startswith("VmRSS:"):
                    rss = int(line.split()[1])
                    if rss > largest:
                        largest = rss
                        name = lines[0].split(":", 1)[1].strip()
                    break
        except (OSError, ValueError, IndexError):
            continue
    return f"\nLargest process  {name} ({largest / 1048576:.1f} GiB)" if name else ""


def watch():
    alerts = MemoryAlerts()
    visible = False
    while True:
        data = memory()
        event = alerts.update(data, time.monotonic())
        if event:
            cleared = event == "Swap cleared"
            urgent = data["ram"] >= 90 or data["swap"] >= 50 or event == "Memory pressure"
            body = f"RAM  {data['ram_text']}\nSwap  {data['swap_text']}\n{data['pressure_text']} over 10s"
            if not cleared:
                body += largest_process()
            desktop("notify-send", "-a", "Memory", "-t", "8000", "-u",
                    "low" if cleared else "critical" if urgent else "normal", event, body)
            if not cleared:
                desktop("eww", "open", "memory-alert")
                visible = True
        if visible and not alerts.active:
            desktop("eww", "close", "memory-alert")
            visible = False
        time.sleep(2)


def wpctl(*args):
    return subprocess.run(
        ["wpctl", *args], check=True, capture_output=True, text=True, timeout=2
    ).stdout


def volume():
    try:
        output = wpctl("get-volume", "@DEFAULT_AUDIO_SINK@")
        match = re.search(r"Volume:\s+(\d+(?:\.\d+)?)", output)
        if match:
            return {
                "available": True,
                "percent": max(0, min(100, round(float(match[1]) * 100))),
                "muted": "[MUTED]" in output,
            }
    except (OSError, subprocess.SubprocessError):
        pass
    return {"available": False, "percent": 0, "muted": False}


def set_volume(value):
    percent = float(value)
    if not math.isfinite(percent) or not 0 <= percent <= 100:
        raise ValueError("Volume must be between 0 and 100")
    wpctl("set-volume", "--limit", "1.0", "@DEFAULT_AUDIO_SINK@", f"{percent}%")
    # Moving the slider should produce sound even if a media key muted the sink.
    wpctl("set-mute", "@DEFAULT_AUDIO_SINK@", "0")


def tailscale():
    empty = {"status": "Tailscale unavailable", "devices": [], "count": 0}
    try:
        result = subprocess.run(
            ["tailscale", "status", "--json"], check=True,
            capture_output=True, text=True, timeout=3,
        )
        data = json.loads(result.stdout)
        if not isinstance(data, dict):
            return empty
    except (OSError, ValueError, subprocess.SubprocessError):
        return empty

    state = data.get("BackendState", "Unknown")
    if state != "Running":
        messages = {
            "Stopped": "Disconnected",
            "NeedsLogin": "Sign in to Tailscale",
            "NeedsMachineAuth": "Device awaiting approval",
            "Starting": "Connecting…",
            "NoState": "Not connected",
        }
        return {**empty, "status": messages.get(state, "Not connected")}

    def device(peer, local=False):
        # Use the tailnet name: mobile devices may report "localhost" as HostName.
        name = (peer.get("DNSName") or "").rstrip(".") or peer.get("HostName") or "Unnamed device"
        return {
            "name": name,
            "ips": "\n".join(peer.get("TailscaleIPs") or []) or "No Tailscale IP",
            "online": local or bool(peer.get("Online")),
        }

    devices = []
    if data.get("Self"):
        devices.append(device(data["Self"], local=True))
    # Keep offline peers visible. Online describes control-plane connectivity;
    # Active only means recent traffic and must not determine connection status.
    peers = (data.get("Peer") or {}).values()
    devices.extend(sorted((device(peer) for peer in peers), key=lambda d: d["name"].casefold()))
    return {"status": "Connected", "devices": devices, "count": len(devices)}


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["battery"]:
            print(json.dumps(battery()))
        elif sys.argv[1:] == ["memory"]:
            print(json.dumps(memory()))
        elif sys.argv[1:] == ["watch"]:
            watch()
        elif sys.argv[1:] == ["volume"]:
            print(json.dumps(volume()))
        elif sys.argv[1:] == ["tailscale"]:
            print(json.dumps(tailscale()))
        elif len(sys.argv) == 3 and sys.argv[1] == "set-volume":
            set_volume(sys.argv[2])
        else:
            sys.exit("Usage: status-data battery|memory|watch|volume|tailscale|set-volume PERCENT")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
