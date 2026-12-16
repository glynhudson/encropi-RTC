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
