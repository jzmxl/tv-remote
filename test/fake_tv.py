"""A pretend webOS TV, for testing the remote without a real one.

    python3 fake_tv.py HOST LOG [--cert cert.pem key.pem] [--modern] [--refuse] [--name NAME]

Listens on wss 3001 when a certificate is given, or else on ws 3000. Everything it is told goes in LOG,
one line each. --modern turns down the signed registration, as newer TVs do.
"""
import argparse, asyncio, json, pathlib, ssl, urllib.request
import websockets
from websockets.datastructures import Headers
from websockets.http11 import Response

p = argparse.ArgumentParser()
p.add_argument("host"); p.add_argument("log")
p.add_argument("--cert", nargs=2); p.add_argument("--modern", action="store_true")
p.add_argument("--refuse", action="store_true"); p.add_argument("--name", default="Test TV")
p.add_argument("--app", default="com.webos.app.hdmi3"); p.add_argument("--volume", type=int, default=12); p.add_argument("--no-typing", action="store_true")
a = p.parse_args()
scheme, port = ("wss", 3001) if a.cert else ("ws", 3000)
KEY = "key-" + a.host
volume, muted, power, app, text = a.volume, False, "Active", a.app, ""
sound, picture, alert = "tv_speaker", "cinema", None
followers = []  # (socket, id, uri)

APPS = ["Netflix:netflix", "Prime Video:amazon", "YouTube AdFree:youtube.leanback.v4", "Jellyfin:org.jellyfin.webos",
        "Disney+:com.disney.disneyplus-prod", "BBC iPlayer:bbc.iplayer.3.0", "ITVX:itvx", "Live TV:com.webos.app.livetv"]


def log(line):
    with open(a.log, "a") as f:
        f.write(line + "\n")


def status(uri):
    if uri.endswith("getPowerState"): return {"state": power}
    if uri.endswith("audio/getVolume"): return {"volumeStatus": {"volume": volume, "muteStatus": muted}}
    if uri.endswith("getSoundOutput"): return {"soundOutput": sound}
    if uri.endswith("getForegroundAppInfo"): return {"appId": app}
    if uri.endswith("registerRemoteKeyboard"): return {"currentWidget": {"focus": not a.no_typing}}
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
    global muted, power, app, text, volume, sound, picture, alert
    failed = False
    uri, body, extra = m["uri"], m.get("payload", {}), {}
    if m["type"] == "subscribe":
        followers.append((ws, m["id"], uri))
        extra = status(uri)
    elif uri.endswith("getPointerInputSocket"): extra = {"socketPath": f"{scheme}://{a.host}:{port}/keys"}
    elif uri.endswith("listLaunchPoints"):
        # A real TV gives some icons as files inside itself, and calls itself by a name that only it knows.
        extra = {"launchPoints": [{"title": t, "id": i, "largeIcon": f"/usr/palm/applications/{i}/large.png",
                                   "icon": f"http://lgsmarttv.lan:3000/icons/{i}.png"} for t, i in (x.split(":") for x in APPS)]}
    elif uri.endswith("getExternalInputList"):
        extra = {"devices": [{"id": f"HDMI_{n}", "label": l, "appId": f"com.webos.app.hdmi{n}", "connected": c}
                             for n, l, c in [(1, "PS5", True), (2, "Sky Q", False), (3, "Virgin TV", True)]]}
    elif uri.endswith("getinfo"): extra = {"wiredInfo": {"macAddress": "AA:BB:CC:00:11:22"}, "wifiInfo": {"macAddress": "AA:BB:CC:00:11:23"}}
    elif uri.endswith("getSystemSettings"): extra = {"settings": {"pictureMode": picture}}
    else:
        log("call " + uri.removeprefix("ssap://") + " " + json.dumps(body, ensure_ascii=False, sort_keys=True))
        if uri.endswith("setMute"): muted = body["mute"]
        if uri.endswith("setVolume"): volume = body["volume"]
        if uri.endswith("changeSoundOutput"):
            failed = body["output"] == "bt_soundbar"
            if not failed: sound = body["output"]
        # The first TV is the older kind: it only takes a picture change through a message. The other refuses it.
        if uri.endswith("setSystemSettings"): failed = True
        if uri.endswith("createAlert"):
            alert, failed = body["onclose"]["params"]["settings"]["pictureMode"], a.modern
            extra = {"alertId": "alert1"}
        if uri.endswith("closeAlert"): picture = alert
        if uri.endswith("viewer/open"): failed = a.modern
        if uri.endswith("viewer/open") and not failed or uri.endswith("launcher/open"):
            asyncio.get_running_loop().run_in_executor(None, fetch, body["target"])
        if uri.endswith("turnOffScreen"):
            failed = "tvpower" in uri and not a.modern
            if not failed: power = "Screen Off"
        if uri.endswith("turnOnScreen"): power = "Active"
        if uri.endswith("switchInput"): app = "com.webos.app.hdmi" + body["inputId"][-1]
        if uri.endswith("turnOff"): power = "Active Standby"
        if uri.endswith("turnOn"): power = "Active"
        if uri.endswith("applicationManager/launch"): app = body["id"]
        if uri.endswith("insertText"): text += body["text"]
        if uri.endswith("deleteCharacters"): text = text[:-body["count"]]
        if uri.endswith("sendEnterKey"): log("text " + text)
    await ws.send(json.dumps({"id": m["id"], "type": "error" if failed else "response",
                              "payload": {"returnValue": not failed, **({} if failed else extra)}}))
    if m["type"] == "request": await tell_followers()


def icons(_, request):
    """The TV also hands out its apps' icons, on the same port."""
    if not request.path.startswith("/icons/"): return None
    file = pathlib.Path(__file__).parent / "icons" / pathlib.PurePosixPath(request.path).name
    if not file.exists(): return Response(404, "Not Found", Headers({"Content-Length": "0"}), b"")
    body = file.read_bytes()
    return Response(200, "OK", Headers({"Content-Type": "image/png", "Content-Length": str(len(body)), "Connection": "close"}), body)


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


def fetch(url):
    """Gets what the remote wants shown, in two parts as a TV's player does."""
    try:
        whole = urllib.request.urlopen(url, timeout=8)
        kind, body = whole.headers["Content-Type"], whole.read()
        part = urllib.request.urlopen(urllib.request.Request(url, headers={"Range": "bytes=2-9"}), timeout=8)
        log(f"fetched {kind} {len(body) > 100} {part.status}")
    except Exception as e:
        log(f"fetch failed {e}")


async def main():
    tls = None
    if a.cert:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(*a.cert)
    async with websockets.serve(serve, a.host, port, ssl=tls, process_request=icons):
        print("ready", flush=True)
        await asyncio.Future()

asyncio.run(main())
