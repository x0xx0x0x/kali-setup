#!/usr/bin/env python3
"""Proxy SOCKS5 local que rota el circuito de Tor cada N segundos.

Levanta una instancia propia de Tor (sin root) y un proxy en 127.0.0.1.
Cada periodo usa credenciales SOCKS nuevas, y Tor las aisla en otro circuito
(IsolateSOCKSAuth). Las conexiones nuevas salen por el circuito vigente.

Uso:   ./tor-rotate.py                 # rota cada 5 s, proxy en 9060
       ./tor-rotate.py -i 10 -p 9999
Luego: curl --socks5-hostname 127.0.0.1:9060 https://check.torproject.org/api/ip
"""
import argparse
import asyncio
import json
import secrets
import shutil
import struct
import subprocess
import sys
import tempfile
from datetime import datetime

CHECK_URL = "https://check.torproject.org/api/ip"
session = secrets.token_hex(4)
generation = 0


def log(msg):
    print(f"[{datetime.now():%H:%M:%S}] {msg}", flush=True)


def credentials():
    return f"{session}-{generation}"


async def read_address(reader, atyp):
    """Devuelve los bytes de direccion + puerto tal como vienen en SOCKS5."""
    if atyp == 1:
        return await reader.readexactly(4 + 2)
    if atyp == 4:
        return await reader.readexactly(16 + 2)
    if atyp == 3:
        length = await reader.readexactly(1)
        return length + await reader.readexactly(length[0] + 2)
    raise ValueError("tipo de direccion no soportado")


async def pipe(src, dst):
    try:
        while data := await src.read(65536):
            dst.write(data)
            await dst.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        dst.close()


async def handle(reader, writer, tor_port):
    up_writer = None
    try:
        # Cliente -> proxy: saludo sin autenticacion
        ver, nmethods = await reader.readexactly(2)
        methods = await reader.readexactly(nmethods)
        if ver != 5 or 0 not in methods:
            writer.write(b"\x05\xff")
            return
        writer.write(b"\x05\x00")
        ver, cmd, _, atyp = await reader.readexactly(4)
        if cmd != 1:  # solo CONNECT (Tor no transporta UDP)
            writer.write(b"\x05\x07\x00\x01" + bytes(6))
            return
        address = await read_address(reader, atyp)

        # Proxy -> Tor: usuario/clave de la rotacion vigente
        cred = credentials().encode()
        up_reader, up_writer = await asyncio.open_connection("127.0.0.1", tor_port)
        up_writer.write(b"\x05\x01\x02")
        if await up_reader.readexactly(2) != b"\x05\x02":
            raise ValueError("Tor rechazo la autenticacion")
        field = struct.pack("B", len(cred)) + cred
        up_writer.write(b"\x01" + field + field)
        if (await up_reader.readexactly(2))[1] != 0:
            raise ValueError("credenciales rechazadas")
        up_writer.write(bytes([5, 1, 0, atyp]) + address)
        reply = await up_reader.readexactly(4)
        bound = await read_address(up_reader, reply[3])
        writer.write(reply + bound)
        await writer.drain()
        if reply[1] != 0:
            return
        await asyncio.gather(pipe(reader, up_writer), pipe(up_reader, writer))
    except (asyncio.IncompleteReadError, ConnectionError, OSError, ValueError):
        pass
    finally:
        writer.close()
        if up_writer:
            up_writer.close()


async def show_ip(number, port, previous):
    """Consulta la IP de salida a traves del propio proxy."""
    proc = await asyncio.create_subprocess_exec(
        "curl", "-s", "--max-time", "20", "--socks5-hostname", f"127.0.0.1:{port}",
        CHECK_URL, stdout=subprocess.PIPE)
    out, _ = await proc.communicate()
    try:
        data = json.loads(out)
        ip, is_tor = data["IP"], data["IsTor"]
    except (ValueError, KeyError, TypeError):
        log(f"rotacion #{number}: sin respuesta (circuito lento o caido)")
        return
    note = "" if is_tor else "  [!] NO sale por Tor"
    if ip == previous.get("ip"):
        note += "  (mismo nodo de salida que la anterior)"
    previous["ip"] = ip
    log(f"rotacion #{number}: IP de salida {ip}{note}")


async def rotate(interval, port):
    global generation
    previous, tasks = {}, set()
    while True:
        task = asyncio.create_task(show_ip(generation, port, previous))
        tasks.add(task)
        task.add_done_callback(tasks.discard)
        await asyncio.sleep(interval)
        generation += 1


async def start_tor(tor_port, data_dir):
    proc = await asyncio.create_subprocess_exec(
        "tor", "-f", "/dev/null", "--ignore-missing-torrc",
        "--SocksPort", f"127.0.0.1:{tor_port} IsolateSOCKSAuth",
        "--DataDirectory", data_dir, "--Log", "notice stdout",
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    async def bootstrap():
        while line := await proc.stdout.readline():
            text = line.decode(errors="replace").strip()
            if "Bootstrapped" in text or "[warn]" in text or "[err]" in text:
                print("    " + text, flush=True)
            if "Bootstrapped 100%" in text:
                return True
        return False

    try:
        ready = await asyncio.wait_for(bootstrap(), 120)
    except asyncio.TimeoutError:
        ready = False
    if not ready:
        if proc.returncode is None:
            proc.terminate()
        sys.exit("Tor no logro conectar. Revisa la red y la hora del sistema.")

    async def drain():
        while await proc.stdout.readline():
            pass

    return proc, asyncio.create_task(drain())


async def main(args):
    for tool in ("tor", "curl"):
        if not shutil.which(tool):
            sys.exit(f"Falta '{tool}': sudo apt install {tool}")
    with tempfile.TemporaryDirectory(prefix="tor-rotate-") as data_dir:
        log("Iniciando Tor...")
        tor, drainer = await start_tor(args.tor_port, data_dir)
        try:
            server = await asyncio.start_server(
                lambda r, w: handle(r, w, args.tor_port), "127.0.0.1", args.port)
            log(f"Proxy SOCKS5 en 127.0.0.1:{args.port}, rota cada {args.interval} s "
                "(Ctrl+C para salir)")
            async with server:
                await rotate(args.interval, args.port)
        finally:
            drainer.cancel()
            if tor.returncode is None:
                tor.terminate()
                await tor.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Proxy Tor con rotacion de circuito")
    parser.add_argument("-i", "--interval", type=int, default=5, help="segundos (min. 5)")
    parser.add_argument("-p", "--port", type=int, default=9060, help="puerto del proxy")
    parser.add_argument("--tor-port", type=int, default=9061, help="puerto interno de Tor")
    opts = parser.parse_args()
    opts.interval = max(opts.interval, 5)
    try:
        asyncio.run(main(opts))
    except KeyboardInterrupt:
        print("\nDetenido.")
