"""A disposable test server that behaves like a phone with poor signal: the relay answers slowly,
and a new recovery key takes over without the answer ever arriving.

From server/: python -m uvicorn --app-dir ../tools slow_server:app --port 18772
"""
import asyncio

from main import app as partrun


async def lost(message):
    pass


async def app(scope, receive, send):
    if scope["type"] == "http":
        # Longer than the six seconds a purchase can be undone, shorter than the app's 12 s timeout.
        if scope["path"] == "/v1/relay":
            await asyncio.sleep(8)
        # Sending nothing makes uvicorn answer 500, so the app learns only that something went wrong.
        if scope["path"] == "/v1/recovery/confirm":
            send = lost
    await partrun(scope, receive, send)
