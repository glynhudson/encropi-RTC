#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "Please run as root (e.g., sudo bash $0)"
    exit 1
fi

echo "[1/5] Installing python3-serial dependency..."
apt-get update -qq
apt-get install -y -qq python3-serial

echo "[2/5] Writing /usr/local/bin/sync-encropi-rtc.py..."
cat << 'PYEOF' > /usr/local/bin/sync-encropi-rtc.py
#!/usr/bin/env python3
from datetime import datetime
import glob
import serial
import subprocess
import sys
import time

BAUD = 115200

def find_port() -> str:
    ports = sorted(glob.glob("/dev/ttyACM*"))
    return ports[0] if ports else "/dev/ttyACM0"

def is_ntp_synced() -> bool:
    res = subprocess.run(
        ["timedatectl", "show", "-p", "NTPSynchronized", "--value"],
        capture_output=True, text=True, check=False
    )
    return res.stdout.strip().lower() == "yes"

port = find_port()
ser = serial.Serial()
ser.port = port
ser.baudrate = BAUD
ser.timeout = 2
ser.dtr = False
ser.rts = False

try:
    ser.open()
except serial.SerialException as exc:
    print(f"Could not open {port}: {exc}")
    sys.exit(1)

try:
    # Allow RP2040 USB CDC and boot splash time to settle on first open
    time.sleep(1.5)
    ser.reset_input_buffer()

    if is_ntp_synced():
        stamp = ""
        for _ in range(5):
            now = datetime.now()
            time.sleep(1.0 - (now.microsecond / 1_000_000.0))
            stamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
            ser.write(f"SET:{stamp}\n".encode("utf-8"))
            ser.flush()
            ack = ser.readline().decode("utf-8", errors="ignore").strip()
            if ack == "ACK:SET":
                print(f"NTP active -> Updated EncroPi RTC to {stamp} ({ack})")
                sys.exit(0)
        print(f"NTP active -> Sent {stamp}, no ACK received")
        sys.exit(1)
    else:
        line = ""
        for _ in range(5):
            ser.reset_input_buffer()
            ser.write(b"GET\n")
            ser.flush()
            line = ser.readline().decode("utf-8", errors="ignore").strip()
            if line.startswith("RTC:"):
                timestamp = line.split("RTC:", 1)[1]
                subprocess.run(["date", "-s", timestamp], check=True)
                print(f"NTP offline -> Set Pi clock from EncroPi RTC: {timestamp}")
                sys.exit(0)
        print(f"Failed to read RTC from EncroPi after 5 attempts (last: {line!r})")
        sys.exit(1)
finally:
    ser.close()
PYEOF
chmod 0755 /usr/local/bin/sync-encropi-rtc.py

echo "[3/5] Writing /etc/systemd/system/encropi-rtc.service..."
cat << 'SVCEOF' > /etc/systemd/system/encropi-rtc.service
[Unit]
Description=Sync system clock with EncroPi RTC over USB Serial
After=dev-ttyACM0.device
Wants=dev-ttyACM0.device
Before=time-sync.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/sync-encropi-rtc.py
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
SVCEOF

echo "[4/5] Writing /etc/systemd/system/encropi-rtc.timer (1-hour interval)..."
cat << 'TMREOF' > /etc/systemd/system/encropi-rtc.timer
[Unit]
Description=Periodically sync clock between Raspberry Pi and EncroPi RTC

[Timer]
OnBootSec=30s
OnUnitActiveSec=1h

[Install]
WantedBy=timers.target
TMREOF

echo "[5/5] Reloading systemd and enabling service + timer..."
systemctl daemon-reload
systemctl enable --now encropi-rtc.service encropi-rtc.timer

echo "Done. Current service status:"
systemctl status encropi-rtc.service --no-pager || true
