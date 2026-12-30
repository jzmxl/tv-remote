"""Joins one WebSocket to stdin and stdout, a JSON string per line. Stands in for iOS's WebSocket in the Linux test."""
import asyncio, base64, json, ssl, sys
import websockets


async def plain(host, port):
    """An ordinary connection, with no WebSocket around it."""
    reader, writer = await asyncio.open_connection(host, port)
    print(json.dumps("open"), flush=True)

    async def out():
        loop = asyncio.get_running_loop()
        while line := await loop.run_in_executor(None, sys.stdin.readline):
            writer.write(base64.b64decode(json.loads(line)["b"]))

    sender = asyncio.create_task(out())
    while data := await reader.read(4096):
        print(json.dumps({"b": base64.b64encode(data).decode()}), flush=True)


async def main():
    url = sys.argv[1]
    if url.startswith("tcp"): return await plain(*url[6:].split(":"))
    tls = None
    if url.startswith("wss"):
        tls = ssl.create_default_context()
        tls.check_hostname = False
        tls.verify_mode = ssl.CERT_NONE
    async with websockets.connect(url, ssl=tls, open_timeout=3, proxy=None,
                                  subprotocols=["mqtt"] if url.endswith("/mqtt") else None) as ws:
        print(json.dumps("open"), flush=True)

        async def out():
            loop = asyncio.get_running_loop()
            while line := await loop.run_in_executor(None, sys.stdin.readline):
                m = json.loads("[" + line + "]")[0]
                await ws.send(base64.b64decode(m["b"]) if isinstance(m, dict) else m)

        sender = asyncio.create_task(out())
        async for m in ws:
            print(json.dumps(m if isinstance(m, str) else {"b": base64.b64encode(m).decode()}), flush=True)
        sender.cancel()


try:
    asyncio.run(main())
except Exception as e:
    print(e, file=sys.stderr)
import os
os._exit(1)
