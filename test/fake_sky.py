"""A pretend Sky Q box, for testing without a real one.

    python3 fake_sky.py HOST LOG [mini]

Takes keys on 49160, answers about itself on 9006, and says what is on through 49153, as the real box does.
"""
import asyncio, sys
from aiohttp import web

host, path = sys.argv[1:3]
mini = len(sys.argv) > 3
standby, sid, typed = False, 2002, ""
CHANNELS = {"101": (2002, "BBC One HD"), "103": (6503, "ITV1 HD"), "401": (1301, "SkySp Main HD")}


def log(line):
    with open(path, "a") as f:
        f.write(line + "\n")


async def keys(reader, writer):
    global standby, sid, typed
    try:
        writer.write(b"SKY 000.001\n")
        if await reader.readexactly(12) != b"SKY 000.001\n": return log("bad greeting")
        writer.write(b"\x01\x01"); await reader.readexactly(1)
        writer.write(b"\0\0\0\0"); await reader.readexactly(1)
        writer.write(bytes(24) + b"SKY")
        down, up = await reader.readexactly(8), await reader.readexactly(8)
    except asyncio.IncompleteReadError:
        return
    finally:
        writer.close()
    if down[:6] != b"\4\1\0\0\0\0" or up[:6] != b"\4\0\0\0\0\0" or down[6:] != up[6:]: return log("bad key")
    code = (down[6] - 224) * 16 + down[7]
    log(f"sky {code}")
    if code == 0: standby = not standby
    if 48 <= code <= 57:
        typed += str(code - 48)
        if len(typed) == 3:
            sid, typed = CHANNELS.get(typed, (sid,))[0], ""


def info(_):
    return web.json_response({"activeStandby": standby, "deviceType": "MULTIROOMSTB" if mini else "GATEWAYSTB", "hardwareModel": "Falcon", "manufacturer": "Sky"})


def services(_):
    return web.json_response({"services": [{"c": c, "sid": str(s), "t": t, "sf": "hd"} for c, (s, t) in CHANNELS.items()]})


def description(request):
    n = request.match_info["n"]
    if n == "2":
        return web.Response(text="<root><device><deviceType>urn:schemas-upnp-org:device:Other:1</deviceType></device></root>")
    if n != "4" or mini: raise web.HTTPNotFound()
    return web.Response(text="""<root><device><deviceType>urn:schemas-nds-com:device:SkyControl:2</deviceType><serviceList>
        <service><serviceId>urn:nds-com:serviceId:SkyBrowse</serviceId><controlURL>/browse</controlURL></service>
        <service><serviceId>urn:nds-com:serviceId:SkyPlay</serviceId><controlURL>/play</controlURL></service></serviceList></device></root>""")


async def play(request):
    assert request.headers["SOAPACTION"] == '"urn:schemas-nds-com:service:SkyPlay:2#GetMediaInfo"' and "GetMediaInfo" in await request.text()
    return web.Response(text=f"<s:Envelope><s:Body><u:GetMediaInfoResponse><CurrentURI>xsi://{sid:X}</CurrentURI></u:GetMediaInfoResponse></s:Body></s:Envelope>")


async def main():
    await asyncio.start_server(keys, host, 49160)
    for port, routes in ((9006, [web.get("/as/system/information", info), web.get("/as/services", services)]),
                         (49153, [web.get("/description{n}.xml", description), web.post("/play", play)])):
        app = web.Application(); app.add_routes(routes)
        runner = web.AppRunner(app); await runner.setup()
        await web.TCPSite(runner, host, port).start()
    await asyncio.Future()

asyncio.run(main())
