"""A disposable test server that behaves like a phone with poor signal: the relay answers slowly,
and a new recovery key takes over without the answer ever arriving.

A test can take over the relay's timing with POST /test/relay/…: `quick` answers at once, `next` returns when
the next answer is out, `hold` prepares answers but keeps them back, and `release` lets them go.

From server/: python -m uvicorn --app-dir ../tools slow_server:app --port 18772
"""
import asyncio

from main import app as partrun

mode = "slow"
released = asyncio.Event()
answered = asyncio.Event()


async def lost(message):
    pass


async def control(command, send):
    global mode
    status = 204
    if command == "quick":
        mode = "quick"
    elif command == "hold":
        mode = "hold"
        released.clear()
    elif command == "release":
        mode = "slow"
        released.set()
    elif command == "next":
        answered.clear()
        try:
            await asyncio.wait_for(answered.wait(), 20)
        except TimeoutError:
            status = 504
    else:
        status = 404
    await send({"type": "http.response.start", "status": status, "headers": []})
    await send({"type": "http.response.body", "body": b""})


async def relay(scope, receive, send):
    if mode == "slow":
        # Longer than the six seconds a purchase can be undone, shorter than the app's 12 s timeout.
        await asyncio.sleep(8)
    if mode != "hold":
        await partrun(scope, receive, send)
        answered.set()
        return
    answer = []

    async def keep(message):
        answer.append(message)

    await partrun(scope, receive, keep)
    try:
        # A test that stops halfway must not leave the app without an answer.
        await asyncio.wait_for(released.wait(), 11)
    except TimeoutError:
        pass
    for message in answer:
        await send(message)


async def app(scope, receive, send):
    if scope["type"] == "http":
        path = scope["path"]
        if path.startswith("/test/relay/"):
            return await control(path.removeprefix("/test/relay/"), send)
        if path == "/v1/relay":
            return await relay(scope, receive, send)
        # Sending nothing makes uvicorn answer 500, so the app learns only that something went wrong.
        if path == "/v1/recovery/confirm":
            send = lost
    await partrun(scope, receive, send)
