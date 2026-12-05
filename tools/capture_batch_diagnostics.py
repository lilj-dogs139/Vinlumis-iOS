#!/usr/bin/env python3
"""Read batch-install diagnostics without changing USB control lines or settings."""
import argparse
import concurrent.futures
import os
from pathlib import Path
import re
import time
from serial.tools import list_ports

TARGETS = {'01': 'AC:27:6E:D2:F7:14', '02': 'AC:27:6E:D3:00:60'}
ALLOWED = re.compile(r'^(ASSERTION FAIL |FATAL |E: |FW STATUS |RESEARCH |UPLOAD (DNS |resolved |socket |tls_opt |connect |sock )|WIFI EVENT (connect |disconnect )|WIFI ESP (set_mode |start |driver started |connect |set_config |disconnect )|STATUS (app=|boot_id=|fault |watchdog |vinlumis |ble_identity |ble_recovery |ntc |bme_i2c |upload |upload_state |wifi |wifi_esp |power |display ))')

def capture(number, port, folder, duration, interval):
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    path = folder / (number + '.log')
    commands = (b'STATUS\n', b'FW STATUS\n', b'UPLOAD STATUS\n', b'WIFI STATUS\n')
    end = time.monotonic() + duration
    next_command = 0
    index = 0
    buffer = b''
    try:
        with path.open('x') as out:
            os.chmod(path, 0o600)
            while time.monotonic() < end:
                now = time.monotonic()
                if now >= next_command:
                    for byte in commands[index]:
                        os.write(fd, bytes([byte])); time.sleep(0.025)
                    index = (index + 1) % len(commands)
                    next_command = time.monotonic() + (2 if index else max(2, interval - 6))
                try:
                    buffer += os.read(fd, 65536)
                except BlockingIOError:
                    time.sleep(0.025)
                while b'\n' in buffer:
                    line, buffer = buffer.split(b'\n', 1)
                    value = line.decode(errors='replace').strip()
                    if not ALLOWED.match(value): continue
                    value = re.sub(r' ssid=.*?(?= rssi=)', ' ssid=[REDACTED]', value)
                    value = re.sub(r' secret=[^ ]+', ' key_present=[REDACTED]', value)
                    text = time.strftime('%Y-%m-%d %H:%M:%S') + ' ' + value
                    out.write(text + '\n'); out.flush()
                    if value.startswith(('FW STATUS ', 'RESEARCH ')):
                        print(number, text, flush=True)
                if len(buffer) > 65536: buffer = b''
    finally:
        os.close(fd)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', choices=['01', '02', 'both'], default='both')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--duration', type=int, default=30)
    parser.add_argument('--interval', type=int, default=30)
    args = parser.parse_args()
    if args.duration < 1 or args.interval < 10: parser.error('Invalid timing')
    ports = {p.serial_number: p.device for p in list_ports.comports()}
    targets = TARGETS if args.device == 'both' else {args.device: TARGETS[args.device]}
    if any(hw not in ports for hw in targets.values()): parser.error('Expected USB identity missing')
    args.out.mkdir(parents=True, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(targets)) as pool:
        tasks = [pool.submit(capture, number, ports[hw], args.out, args.duration, args.interval) for number, hw in targets.items()]
        for task in tasks: task.result()

if __name__ == '__main__': main()
