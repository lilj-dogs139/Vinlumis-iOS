#!/usr/bin/env python3
"""Read two known test devices without DTR/RTS or settings changes.

Run with the Nordic toolchain Python (pyserial is used for USB identity only).
Only STATUS is sent. Protocol output containing network names/credentials is
excluded by a strict diagnostic allowlist. Stop with Ctrl-C before flashing.
"""
import argparse
import concurrent.futures
import os
from pathlib import Path
import re
import threading
import time
from serial.tools import list_ports

TARGETS = {"AC:27:6E:D2:F7:14": "01", "AC:27:6E:D3:00:60": "02"}
ALLOWED = re.compile(r"^(STATUS (app=|boot_id=|reset |reset_trace|fault |watchdog |ble_ready=|ble_link |ble_identity |ble_counts |ble_recovery |vinlumis |bme_i2c |ntc )|FW STATUS |rst:|\[WDT\]|\[BLE\] (connected|disconnected|connection idle|.*failed))")

def capture(number, port, output, duration, interval, stop):
    # pyserial.Serial() changes control lines even for reads and resets this
    # ESP32-S3 USB JTAG bridge. Raw open/read/write avoids all those ioctls.
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    end = time.monotonic() + duration
    next_query = 0
    buffer = b""
    try:
        with output.open("w") as log:
            os.chmod(output, 0o600)
            while time.monotonic() < end and not stop.is_set():
                if time.monotonic() >= next_query:
                    for byte in b"STATUS\n":
                        os.write(fd, bytes([byte]))
                        time.sleep(0.025)
                    next_query = time.monotonic() + interval
                try:
                    data = os.read(fd, 65536)
                except BlockingIOError:
                    stop.wait(0.025)
                    continue
                if not data:
                    stop.wait(0.025)
                    continue
                buffer += data
                while b"\n" in buffer:
                    line, buffer = buffer.split(b"\n", 1)
                    value = line.decode(errors="replace").strip()
                    if not ALLOWED.match(value):
                        continue
                    text = time.strftime("%Y-%m-%d %H:%M:%S") + " " + value
                    log.write(text + "\n")
                    log.flush()
                    if value.startswith(("STATUS boot_id=", "STATUS fault ", "rst:")):
                        print(number, text, flush=True)
                if len(buffer) > 65536:
                    buffer = b""  # Bound malformed unsolicited input.
    finally:
        os.close(fd)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--duration", type=int, default=120)
    parser.add_argument("--interval", type=int, default=30)
    args = parser.parse_args()
    if args.duration < 1 or args.interval < 10:
        parser.error("duration must be positive; interval must be at least 10 seconds")
    ports = {TARGETS[p.serial_number]: p.device for p in list_ports.comports() if p.serial_number in TARGETS}
    if not ports:
        parser.error("No known Vinlumis test thermometer is connected over USB")
    args.out.mkdir(parents=True, exist_ok=True)
    stop = threading.Event()
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(ports)) as pool:
        futures = [pool.submit(capture, n, port, args.out / (n + ".log"), args.duration, args.interval, stop) for n, port in ports.items()]
        try:
            for future in futures:
                future.result()
        except (KeyboardInterrupt, OSError):
            stop.set()
            raise

if __name__ == "__main__":
    main()
