"""A pretend of Virgin's online service with one TV 360 box, for testing without an account.

    python3 fake_virgin.py HOST LOG

It speaks HTTP and MQTT on port 8360. Refresh tokens work once, as the real ones do. The first is "first".
"""
import asyncio, json, struct, sys
from aiohttp import web, WSMsgType

host, path = sys.argv[1:3]
HOUSE, BOX = "house_gb", "3C36E4-EOSSTB-000000000000"
base = f"http://{host}:8360"
valid, count, access = "first", 1, None
power, channel = "ONLINE_RUNNING", "ch1"


def log(line):
    with open(path, "a") as f:
        f.write(line + "\n")


async def refresh(request):
    global valid, count, access
    if (await request.json()).get("refreshToken") != valid:
        log("refused a key")
        return web.json_response({"error": {"statusCode": 0, "message": "Refresh token not found, logout please"}}, status=400)
    count += 1
    valid, access = f"key-{count}", f"pass-{count}"
    log("refresh")
    answer = web.json_response({"householdId": HOUSE, "accessToken": access, "refreshToken": valid, "username": "me", "refreshTokenExpiry": 4102444800})
    # As the real service does: the old cookie is blanked, with a badly formed date, beside the new one.
    blank = "ACCESSTOKEN=;Version=1;Path=/;Max-Age=0;HttpOnly; Expires: Wed, 21 Oct 2015 00:00:00 GMT"
    for line in ("CLAIMSTOKEN=claims; Path=/", blank, f"ACCESSTOKEN={access};Version=1;Path=/;HttpOnly", blank):
        answer.headers.add("Set-Cookie", line)
    return answer


@web.middleware
async def check(request, handler):
    if "authorization" not in request.path and "mqtt" != request.path[1:] and "config-service" not in request.path and request.path != "/page":
        given = request.cookies.get("ACCESSTOKEN")
        # Without a sign-in, the real service answers for an anonymous visitor in some places.
        if not given and "/people" in request.path:
            log("anonymous")
            return web.json_response({"customerId": "anonymous", "cityId": 40980})
        if given != access:
            log("401")
            return web.json_response({}, status=401)
    return await handler(request)


async def config(_):
    return web.json_response({
        "mqttBroker": {"URL": f"ws://{host}:8360/mqtt"}, "authorizationService": {"URL": base + "/auth-service"},
        "personalizationService": {"URL": base + "/people"}, "linearService": {"URL": base + "/linear"}, "somethingElse": "x"})


async def customer(request):
    assert request.match_info["id"] == HOUSE and request.query["with"] == "profiles,devices"
    return web.json_response({"customerId": HOUSE, "cityId": 40, "assignedDevices": [{"deviceId": BOX, "hashedCPEId": "x", "platformType": "EOS",
                                                                "settings": {"deviceFriendlyName": "Living room box"}}, {"platformType": "?"}]})


async def channels(_):
    return web.json_response([{"id": "ch1", "logicalChannelNumber": 101, "name": "BBC One HD"}, {"id": "ch501", "logicalChannelNumber": 501, "name": "Sky Sports"}])


def text(s):
    b = s.encode() if isinstance(s, str) else s
    return struct.pack(">H", len(b)) + b


def packet(kind, body):
    n, head = len(body), bytes([kind])
    while True:
        n, d = divmod(n, 128)
        head += bytes([d | 128 if n else d])
        if not n: return head + body


async def mqtt(request):
    global power, channel
    ws = web.WebSocketResponse(protocols=["mqtt"])
    await ws.prepare(request)
    waiting, buffer = {}, b""

    async def say(topic, message, split=False):
        data = packet(0x30, text(topic) + json.dumps(message).encode())
        # Packets and WebSocket frames don't have to line up.
        for part in (data[:5], data[5:]) if split else (data,): await ws.send_bytes(part)

    async def state(): await say(f"{HOUSE}/{BOX}/status", {"source": BOX, "state": power, "deviceType": "STB"}, True)

    async def act(topic, m):
        global power, channel
        if topic.endswith("/status"): return await state()
        assert topic == f"{HOUSE}/{BOX}", topic
        if m["type"] == "CPE.getUiStatus" and power == "ONLINE_RUNNING":
            await say(f"{HOUSE}/{m['source']}", {"type": "CPE.uiStatus", "source": BOX, "status": {
                "uiStatus": "mainUI", "playerState": {"sourceType": "linear", "speed": 1, "source": {"channelId": channel}}}})
        if m["type"] == "CPE.KeyEvent":
            key = m["status"]["w3cKey"]
            if key == "Power":
                power = "ONLINE_STANDBY" if power == "ONLINE_RUNNING" else "ONLINE_RUNNING"
                return await state()
            log("key " + key)
        if m["type"] == "CPE.pushToTV":
            channel = m["status"]["source"]["channelId"]
            log("tune " + channel)
            await act(topic, {"type": "CPE.getUiStatus", "source": m["source"]["clientId"]})

    async for frame in ws:
        if frame.type != WSMsgType.BINARY: break
        buffer += frame.data
        while len(buffer) >= 2:
            n = shift = 0; at = 1
            while True:
                b = buffer[at]; n |= (b & 127) << shift; shift += 7; at += 1
                if not b & 128: break
            if len(buffer) < at + n: break
            kind, body, buffer = buffer[0], buffer[at:at + n], buffer[at + n:]
            if kind == 0x10:
                parts, rest = [], body[10:]
                while rest:
                    l = struct.unpack(">H", rest[:2])[0]; parts.append(rest[2:2 + l].decode()); rest = rest[2 + l:]
                ok = body[:8] == b"\x00\x04MQTT\x04\xc2" and parts[1:] == [HOUSE, "mqtt-" + access]
                log("mqtt " + ("accepted" if ok else "refused"))
                await ws.send_bytes(packet(0x20, bytes([0, 0 if ok else 5])))
            elif kind == 0x82: await ws.send_bytes(packet(0x90, body[:2] + b"\0\0\0"))
            elif kind == 0x34:
                l = struct.unpack(">H", body[:2])[0]
                waiting[body[2 + l:4 + l]] = (body[2:2 + l].decode(), json.loads(body[4 + l:]))
                await ws.send_bytes(packet(0x50, body[2 + l:4 + l]))
            elif kind == 0x62:
                await ws.send_bytes(packet(0x70, body))
                await act(*waiting.pop(body))
            elif kind == 0xC0: await ws.send_bytes(packet(0xD0, b""))
    return ws


async def page(_):
    """Stands in for Virgin's web page: signing in leaves the token in the page's storage."""
    return web.Response(content_type="text/html", text="""<meta name=viewport content="width=device-width"><h1>Pretend Virgin</h1>
        <button style="font-size:24px" onclick="localStorage.setItem('flutter._WEB_SECURE_STORAGE_refreshToken', JSON.stringify('first'))">Sign in here</button>""")


app = web.Application(middlewares=[check])
app.router.add_post("/auth-service/v1/authorization/refresh", refresh)
app.router.add_get("/auth-service/v1/mqtt/token", lambda r: web.json_response({"token": "mqtt-" + access}))
app.router.add_get("/gb/en/config-service/conf/web/backoffice.json", config)
app.router.add_get("/people/v1/customer/{id}", customer)
app.router.add_get("/linear/v2/channels", channels)
app.router.add_get("/mqtt", mqtt)
app.router.add_get("/page", page)
web.run_app(app, host=host, port=8360, print=None)
