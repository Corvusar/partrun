#!/usr/bin/env python3
"""Exercise disposable PartRun accounts over HTTPS. The server needs PARTRUN_SAMPLE_DATA=1."""
import argparse
import json
import urllib.error
import urllib.request
from uuid import uuid4


def check(origin):
    def call(path, *, body=None, token=None, method=None, status=200):
        headers = {"Content-Type": "application/json", "User-Agent": "PartRun-API-Check/1.0",
                   "X-PartRun-Device": str(uuid4())}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(origin + path, headers=headers, method=method,
                                     data=json.dumps(body).encode() if body is not None else None)
        try:
            response = urllib.request.urlopen(req, timeout=12)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            assert response.status == status, (path, response.status, status)
            data = response.read()
            return json.loads(data) if data else None

    def bearings(snapshot):
        return next(part for part in snapshot["parts"] if part["id"] == "bearing")

    health = call("/health")
    assert health["status"] == "ok" and health["source"].startswith("https://")
    first = call("/v1/accounts", method="POST", status=201)
    second = call("/v1/accounts", method="POST", status=201)
    print(f'Disposable account IDs: {first["accountID"]} {second["accountID"]}', flush=True)
    call("/v1/sessions", body={"key": first["recoveryKey"][:-1] + ("A" if first["recoveryKey"][-1] != "A" else "B")}, status=401)
    call("/v1/workspace", status=401)
    command = {"id": str(uuid4()), "partID": "bearing", "quantity": 2}
    snapshot = call("/v1/purchases", body=command, token=first["token"])
    part = bearings(snapshot)
    assert len(part["requirements"]) == 2 and part["purchased"] == 2
    assert bearings(call("/v1/purchases", body=command, token=first["token"]))["purchased"] == 2
    call("/v1/purchases", body={**command, "quantity": 3}, token=first["token"], status=409)
    assert bearings(call("/v1/workspace", token=second["token"]))["purchased"] == 0
    restored = call("/v1/sessions", body={"key": first["recoveryKey"]})
    assert restored["accountID"] == first["accountID"] and restored["token"] != first["token"]
    call("/v1/session", token=first["token"], method="DELETE", status=204)
    call("/v1/workspace", token=first["token"], status=401)
    assert bearings(call("/v1/workspace", token=restored["token"]))["purchased"] == 2
    # A new recovery key takes over only once it's sent back, and then nothing older works.
    here, old = restored["token"], first["recoveryKey"]
    call("/v1/recovery", body={"key": old}, status=401)
    call("/v1/recovery", body={"key": second["recoveryKey"]}, token=here, status=422)
    call("/v1/recovery/confirm", body={"key": old}, token=here, status=409)
    dropped = call("/v1/recovery", body={"key": old}, token=here, status=201)["recoveryKey"]
    new = call("/v1/recovery", body={"key": old}, token=here, status=201)["recoveryKey"]
    assert len(new) == 81 and new[:38] == old[:38] and new not in (old, dropped)
    for key in (old, dropped, second["recoveryKey"]):
        call("/v1/recovery/confirm", body={"key": key}, token=here, status=422)
    call("/v1/recovery/confirm", body={"key": new}, token=second["token"], status=409)
    call("/v1/sessions", body={"key": new}, status=401)
    other = call("/v1/sessions", body={"key": old})["token"]
    done = call("/v1/recovery/confirm", body={"key": new}, token=here)
    assert done["accountID"] == first["accountID"] and done["computers"] == []
    for token in (here, other):
        call("/v1/workspace", token=token, status=401)
    call("/v1/sessions", body={"key": old}, status=401)
    call("/v1/recovery/confirm", body={"key": new}, token=done["token"], status=409)
    again = call("/v1/sessions", body={"key": new})
    assert again["accountID"] == first["accountID"]
    # A purchase another phone hadn't sent goes in once, and one that had arrived isn't repeated.
    late = {"id": str(uuid4()), "partID": "bearing", "quantity": 1}
    call("/v1/purchases", body=late, token=other, status=401)
    assert bearings(call("/v1/purchases", body=late, token=again["token"]))["purchased"] == 3
    assert bearings(call("/v1/purchases", body=command, token=again["token"]))["purchased"] == 3
    assert bearings(call("/v1/workspace", token=second["token"]))["purchased"] == 0
    assert call("/v1/sessions", body={"key": second["recoveryKey"]})["accountID"] == second["accountID"]
    print("Verified HTTPS, recovery, isolation, partial purchase, idempotency, revocation, and a replaced key.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", help="PartRun HTTPS origin")
    origin = parser.parse_args().origin.rstrip("/")
    if not origin.startswith("https://"):
        parser.error("Use the HTTPS origin.")
    check(origin)
