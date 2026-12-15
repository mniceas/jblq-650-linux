#!/usr/bin/env python3
"""Sonda para achar a bateria do JBL Quantum 650.

  probe.py feature            lê os feature reports (só leitura, HIDIOCGFEATURE)
  probe.py listen [seg]       mostra todos os reports que chegarem, com hora
  probe.py listen [seg] cabo  idem, mas no fone ligado pelo cabo (0ecb:2126)
  probe.py query [chave ...]  envia consultas (SET_REPORT feature 0x88) e mostra as respostas 0x86;
                              padrão: 0d (bateria) e 35 (fone ligado: ff / desligado: 7f)

Só o `query` escreve no dispositivo, e só consultas iguais às do QuantumENGINE:
88 00 dd 01 00 01 00 02 00 <chave 2 bytes>.
"""
import fcntl
import os
import select
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "daemon"))
from jblq650d import find_hidraw  # noqa: E402


def HIDIOCGFEATURE(length):
    # _IOC(_IOC_READ|_IOC_WRITE, 'H', 0x07, len)
    return (3 << 30) | (length << 16) | (ord("H") << 8) | 0x07


def HIDIOCSFEATURE(length):
    return (3 << 30) | (length << 16) | (ord("H") << 8) | 0x06


def query_report(key):
    buf = bytearray(64)
    buf[:9] = bytes.fromhex("88 00 dd 01 00 01 00 02 00")
    buf[9:11] = key
    return buf


def cmd_query(path, keys):
    fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
    try:
        for key in keys:
            fcntl.ioctl(fd, HIDIOCSFEATURE(64), query_report(key))
            end = time.time() + 1.0
            got = False
            while time.time() < end:
                r, _, _ = select.select([fd], [], [], 0.1)
                if not r:
                    continue
                d = os.read(fd, 64)
                if d[0] == 0x86 and d[11:13] == key:
                    n = int.from_bytes(d[13:15], "little")
                    print(f"{key.hex()}: {d[15:15 + n].hex(' ')}   (header byte3={d[3]:02x})")
                    got = True
                    break
            if not got:
                print(f"{key.hex()}: sem resposta em 1 s")
    finally:
        os.close(fd)


def get_feature(fd, report_id, size=64):
    buf = bytearray(size)
    buf[0] = report_id
    n = fcntl.ioctl(fd, HIDIOCGFEATURE(size), buf)
    return bytes(buf[:n])


def cmd_feature(path):
    fd = os.open(path, os.O_RDWR)
    for rid in (0x88,):
        try:
            data = get_feature(fd, rid)
            print(f"feature 0x{rid:02x} ({len(data)} B): {data.hex(' ')}")
        except OSError as e:
            print(f"feature 0x{rid:02x}: erro {e}")
    os.close(fd)


def cmd_listen(path, seconds):
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    end = time.time() + seconds
    t0 = time.time()
    print(f"ouvindo {path} por {seconds:.0f} s (Ctrl+C para sair)")
    try:
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.5)
            if r:
                d = os.read(fd, 64)
                print(f"{time.time() - t0:8.2f}s  {d.rstrip(bytes(1)).hex(' ')}", flush=True)
    except KeyboardInterrupt:
        pass
    os.close(fd)


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "feature"
    pids = (0x2126,) if "cabo" in sys.argv[2:] else (0x2125,)
    path, _ = find_hidraw(pids)
    if not path:
        sys.exit(f"0ecb:{pids[0]:04x} com report 0x86 não encontrado")
    if mode == "feature":
        cmd_feature(path)
    elif mode == "query":
        keys = [bytes.fromhex(k.ljust(4, "0")) for k in sys.argv[2:] if k != "cabo"] or \
               [bytes.fromhex("0d00"), bytes.fromhex("3500")]
        cmd_query(path, keys)
    elif mode == "listen":
        secs = next((float(a) for a in sys.argv[2:] if a.replace(".", "", 1).isdigit()), 600)
        cmd_listen(path, secs)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
