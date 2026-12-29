"""A pretend webOS TV, for testing the remote without a real one.

    python3 fake_tv.py HOST LOG [--cert cert.pem key.pem] [--modern] [--refuse] [--name NAME]

Listens on wss 3001 when a certificate is given, or else on ws 3000. Everything it is told goes in LOG,
one line each. --modern turns down the signed registration, as newer TVs do.
"""
import argparse, asyncio, json, ssl
import websockets

p = argparse.ArgumentParser()
p.add_argument("host"); p.add_argument("log")
p.add_argument("--cert", nargs=2); p.add_argument("--modern", action="store_true")
p.add_argument("--refuse", action="store_true"); p.add_argument("--name", default="Test TV")
a = p.parse_args()
scheme, port = ("wss", 3001) if a.cert else ("ws", 3000)
KEY = "key-" + a.host
volume, muted, power, app, text = 12, False, "Active", "com.webos.app.hdmi3", ""
followers = []  # (socket, id, uri)

APPS = ["Netflix:netflix", "Prime Video:amazon", "YouTube AdFree:youtube.leanback.v4", "Jellyfin:org.jellyfin.webos",
        "Disney+:com.disney.disneyplus-prod", "BBC iPlayer:bbc.iplayer.3.0", "ITVX:itvx", "Live TV:com.webos.app.livetv"]


def log(line):
    with open(a.log, "a") as f:
        f.write(line + "\n")


def status(uri):
    if uri.endswith("getPowerState"): return {"state": power}
    if uri.endswith("audio/getVolume"): return {"volumeStatus": {"volume": volume, "muteStatus": muted}}
    if uri.endswith("getForegroundAppInfo"): return {"appId": app}
    if uri.endswith("registerRemoteKeyboard"): return {"currentWidget": {"focus": True}}
    return {}


async def tell_followers():
    for ws, id, uri in list(followers):
        try:
            await ws.send(json.dumps({"id": id, "type": "response", "payload": {"returnValue": True, **status(uri)}}))
        except websockets.ConnectionClosed:
            followers.remove((ws, id, uri))


async def buttons(ws):
    global volume
    async for m in ws:
        kind = dict(l.split(":", 1) for l in m.strip().split("\n"))
        log("button " + kind["name"] if kind["type"] == "button" else m.strip().replace("\n", " "))
        step = {"VOLUMEUP": 1, "VOLUMEDOWN": -1}.get(kind.get("name"))
        if step:
            volume += step
            await tell_followers()


async def answer(ws, m):
    global muted, power, app, text, volume
    uri, body, extra = m["uri"], m.get("payload", {}), {}
    if m["type"] == "subscribe":
        followers.append((ws, m["id"], uri))
        extra = status(uri)
    elif uri.endswith("getPointerInputSocket"): extra = {"socketPath": f"{scheme}://{a.host}:{port}/keys"}
    elif uri.endswith("listLaunchPoints"): extra = {"launchPoints": [{"title": t, "id": i} for t, i in (x.split(":") for x in APPS)]}
    elif uri.endswith("getExternalInputList"):
        extra = {"devices": [{"id": f"HDMI_{n}", "label": l, "appId": f"com.webos.app.hdmi{n}", "connected": c}
                             for n, l, c in [(1, "PS5", True), (2, "HDMI 2", False), (3, "Virgin TV", True)]]}
    elif uri.endswith("getinfo"): extra = {"wiredInfo": {"macAddress": "AA:BB:CC:00:11:22"}, "wifiInfo": {"macAddress": "AA:BB:CC:00:11:23"}}
    else:
        log("call " + uri.removeprefix("ssap://") + " " + json.dumps(body, ensure_ascii=False, sort_keys=True))
        if uri.endswith("setMute"): muted = body["mute"]
        if uri.endswith("setVolume"): volume = body["volume"]
        if uri.endswith("turnOff"): power = "Active Standby"
        if uri.endswith("turnOn"): power = "Active"
        if uri.endswith("applicationManager/launch"): app = body["id"]
        if uri.endswith("insertText"): text += body["text"]
        if uri.endswith("deleteCharacters"): text = text[:-body["count"]]
        if uri.endswith("sendEnterKey"): log("text " + text)
    await ws.send(json.dumps({"id": m["id"], "type": "response", "payload": {"returnValue": True, **extra}}))
    if m["type"] == "request": await tell_followers()


async def serve(ws):
    if ws.request.path == "/keys": return await buttons(ws)
    async for raw in ws:
        m = json.loads(raw)
        if m["type"] == "hello":
            await ws.send(json.dumps({"id": m["id"], "type": "hello", "payload": {"deviceOS": "webOS", "deviceUUID": "uuid-" + a.host}}))
        elif m["type"] == "register":
            body = m["payload"]
            if a.modern and "signatures" in body["manifest"]:
                log("signed registration turned down")
                await ws.send(json.dumps({"id": m["id"], "type": "error", "error": "403 invalid signature"}))
                continue
            if body.get("client-key") != KEY:
                log("asked to pair")
                await ws.send(json.dumps({"id": m["id"], "type": "response", "payload": {"pairingType": "PROMPT", "returnValue": True}}))
                await asyncio.sleep(1)
                if a.refuse:
                    await ws.send(json.dumps({"id": m["id"], "type": "error", "error": "403 User denied access"}))
                    continue
            else:
                log("recognised")
            await ws.send(json.dumps({"id": m["id"], "type": "registered", "payload": {"client-key": KEY}}))
        else:
            await answer(ws, m)


async def main():
    tls = None
    if a.cert:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(*a.cert)
    async with websockets.serve(serve, a.host, port, ssl=tls):
        print("ready", flush=True)
        await asyncio.Future()

asyncio.run(main())
