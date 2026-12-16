# Use Thonny to upload main.py onto EncroPi  

```
from machine import I2C, Pin, SPI, WDT
import sys
import time
import utime
import uselect
import st7789

import vga1_16x32 as font

address = 0x68
register = 0x00
week = ["Sun", "Mon", "Tues", "Wed", "Thur", "Fri", "Sat"]

bus = I2C(1)

spi = SPI(1, baudrate=40000000, sck=Pin(10), mosi=Pin(11))
tft = st7789.ST7789(
    spi, 135, 240,
    reset=Pin(12, Pin.OUT),
    cs=Pin(9, Pin.OUT),
    dc=Pin(8, Pin.OUT),
    backlight=Pin(13, Pin.OUT),
    rotation=1
)

def dec_to_bcd(val):
    return ((val // 10) << 4) | (val % 10)

def set_rtc_from_iso(iso_str):
    date_part, time_part = iso_str.strip().split(" ")
    y, m, d = [int(x) for x in date_part.split("-")]
    hh, mm, ss = [int(x) for x in time_part.split(":")]

    tm = time.localtime(time.mktime((y, m, d, hh, mm, ss, 0, 0)))
    sun0_wday = (tm[6] + 1) % 7
    wday = ((sun0_wday + 2) % 7) + 1

    payload = bytes([
        dec_to_bcd(ss),
        dec_to_bcd(mm),
        dec_to_bcd(hh),
        dec_to_bcd(wday),
        dec_to_bcd(d),
        dec_to_bcd(m),
        dec_to_bcd(y % 100),
    ])
    bus.writeto_mem(address, register, payload)

def PicoRTCReadTime():
    return bus.readfrom_mem(address, register, 7)

def info():
    tft.init()
    utime.sleep(0.2)
    tft.text(font, "RP2040 RTC", 15, 20)
    tft.fill_rect(15, 60, 210, 10, st7789.RED)
    tft.text(font, "Real Time", 15, 70, st7789.YELLOW)
    tft.text(font, "Clock", 15, 100, st7789.YELLOW)
    tft.fill_rect(15, 140, 210, 10, st7789.BLUE)
    tft.fill(0)

info()

poll = uselect.poll()
poll.register(sys.stdin, uselect.POLLIN)

wdt = WDT(timeout=8000)

last_sec = -1
rx_buf = ""

while True:
    try:
        wdt.feed()

        # Non-blocking byte-by-byte serial read (never stalls on partial lines)
        while poll.poll(0):
            ch = sys.stdin.read(1)
            if not ch:
                break
            if ch in ("\n", "\r"):
                cmd = rx_buf.strip()
                rx_buf = ""
                if cmd == "GET":
                    data = PicoRTCReadTime()
                    print("RTC:20%02x-%02x-%02x %02x:%02x:%02x" % (
                        data[6] & 0x3F, data[5] & 0x1F, data[4] & 0x3F,
                        data[2] & 0x3F, data[1] & 0x7F, data[0] & 0x7F
                    ))
                elif cmd.startswith("SET:"):
                    set_rtc_from_iso(cmd[4:])
                    print("ACK:SET")
            else:
                rx_buf += ch
                if len(rx_buf) > 64:
                    rx_buf = ""

        data = PicoRTCReadTime()
        sec   = data[0] & 0x7F
        mins  = data[1] & 0x7F
        hour  = data[2] & 0x3F
        wday  = data[3] & 0x07
        day   = data[4] & 0x3F
        month = data[5] & 0x1F
        year  = data[6] & 0x3F

        if sec != last_sec:
            last_sec = sec
            day_name = week[(wday - 3) % 7]
            t = "%02x:%02x:%02x %s" % (hour, mins, sec, day_name)
            d = "%02x/%02x/20%02x" % (day, month, year)
            tft.text(font, d, 15, 20, st7789.WHITE)
            tft.fill_rect(15, 60, 210, 10, st7789.RED)
            tft.text(font, t, 15, 80, st7789.YELLOW)

    except Exception:
        try:
            bus = I2C(1)
        except Exception:
            pass
        time.sleep(0.2)

    time.sleep(0.05)
 ```
 
 ***
 
# On the Pi 

## Main Script 

To read RTC string from EncroPi and set time. Also set time on EncroPi if avilable from NTP

`nano /usr/local/bin/sync-encropi-rtc.py`

```
#!/usr/bin/env python3
from datetime import datetime
import serial
import subprocess
import sys
import time

PORT = "/dev/ttyACM0"
BAUD = 115200

def is_ntp_synced() -> bool:
    res = subprocess.run(
        ["timedatectl", "show", "-p", "NTPSynchronized", "--value"],
        capture_output=True, text=True, check=False
    )
    return res.stdout.strip().lower() == "yes"

ser = serial.Serial()
ser.port = PORT
ser.baudrate = BAUD
ser.timeout = 2
ser.dtr = False
ser.rts = False
ser.open()

try:
    # Give RP2040 USB CDC and boot splash time to settle on first open
    time.sleep(1.5)
    ser.reset_input_buffer()

    if is_ntp_synced():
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
```
 
## Timer

`/etc/systemd/system/encropi-rtc.timer`

```
[Unit]
Description=Periodically sync clock between Raspberry Pi and EncroPi RTC

[Timer]
OnBootSec=30s
OnUnitActiveSec=6h

[Install]
WantedBy=timers.target
```

## Service 


`/etc/systemd/system/encropi-rtc.service`

```
[Unit]
Description=Sync system clock with EncroPi RTC over USB Serial
After=dev-ttyACM0.device
Wants=dev-ttyACM0.device
Before=time-sync.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/sync-encropi-rtc.py
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
```


## To Test 

Disable NTP and set time to 2020 to test 

```
sudo timedatectl set-ntp false
sudo date -s "2020-01-01 00:00:00"
date
```

`timedatectl show -p NTPSynchronized --value` is no 

### Check service is running 

`sudo systemctl status encropi-rtc.service`

### Check timer is running

`systemctl list-timers encropi-rtc.timer`

### Re-enable NTP

```
sudo timedatectl set-ntp true
timedatectl status
```




