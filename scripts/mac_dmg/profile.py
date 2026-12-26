#!/usr/bin/env python3
"""Writes the Developer ID provisioning profile the Mac app is signed with.

The app reads iCloud, which outside the App Store takes a profile naming the app, its iCloud
container and the certificate that signs it. Apple's API hands out the one made for this before,
and makes a new one when there is none, it stopped being valid, or the certificate changed.

Usage: profile.py <bundle id> <SHA-1 of the signing certificate> <output .provisionprofile>
Reads NOTARY_KEY (path of the .p8), NOTARY_KEY_ID and NOTARY_ISSUER: the same App Store Connect API
key notarization uses, with the App Manager role.
"""
import base64
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = os.environ.get("APP_STORE_CONNECT_API", "https://api.appstoreconnect.apple.com")
NAME = "Yuedu Mac DMG"


def base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der):
    """An ES256 token's r and s side by side, from the DER sequence openssl writes."""
    numbers, at = [], 2
    for _ in range(2):
        length = der[at + 1]
        numbers.append(int.from_bytes(der[at + 2 : at + 2 + length], "big").to_bytes(32, "big"))
        at += 2 + length
    return b"".join(numbers)


def token():
    now = int(time.time())
    header = {"alg": "ES256", "kid": os.environ["NOTARY_KEY_ID"], "typ": "JWT"}
    claims = {"iss": os.environ["NOTARY_ISSUER"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signed = ".".join(base64url(json.dumps(part).encode()) for part in (header, claims))
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", os.environ["NOTARY_KEY"]],
        input=signed.encode(), stdout=subprocess.PIPE, check=True,
    ).stdout
    return f"{signed}.{base64url(raw_signature(der))}"


def call(method, path, query=None, body=None):
    url = f"{API}/v1/{path}" + (f"?{urllib.parse.urlencode(query)}" if query else "")
    request = urllib.request.Request(
        url, method=method, data=json.dumps(body).encode() if body else None,
        headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            text = answer.read()
    except urllib.error.HTTPError as error:
        sys.exit(f"!! {method} {path}: HTTP {error.code}\n{error.read().decode(errors='replace')}")
    return json.loads(text) if text else None


def main(bundle_id, fingerprint, output):
    apps = call("GET", "bundleIds", {"filter[identifier]": bundle_id, "limit": 200})["data"]
    app = next((a for a in apps if a["attributes"]["identifier"] == bundle_id), None)
    if app is None:
        sys.exit(f"!! no App ID {bundle_id} in the developer account")

    certificates = call("GET", "certificates", {
        "filter[certificateType]": "DEVELOPER_ID_APPLICATION,DEVELOPER_ID_APPLICATION_G2", "limit": 200,
    })["data"]
    certificate = next((
        c for c in certificates
        if hashlib.sha1(base64.b64decode(c["attributes"]["certificateContent"])).hexdigest() == fingerprint.lower()
    ), None)
    if certificate is None:
        sys.exit(f"!! the developer account lists no Developer ID Application certificate {fingerprint}")

    ours = call("GET", "profiles", {
        "filter[name]": NAME, "filter[profileType]": "MAC_APP_DIRECT", "include": "certificates", "limit": 200,
    })["data"]
    ours = [p for p in ours if p["attributes"]["name"] == NAME]
    profile = next((
        p for p in ours
        if p["attributes"]["profileState"] == "ACTIVE"
        and certificate["id"] in [c["id"] for c in p["relationships"]["certificates"]["data"]]
    ), None)
    if profile is None:
        # Two profiles may not share a name. An app already signed with one keeps its own copy.
        for old in ours:
            call("DELETE", f"profiles/{old['id']}")
        profile = call("POST", "profiles", body={"data": {
            "type": "profiles",
            "attributes": {"name": NAME, "profileType": "MAC_APP_DIRECT"},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": app["id"]}},
                "certificates": {"data": [{"type": "certificates", "id": certificate["id"]}]},
            },
        }})["data"]
        print(f"made the profile {NAME}")
    with open(output, "wb") as file:
        file.write(base64.b64decode(profile["attributes"]["profileContent"]))
    print(f"profile {NAME}, until {profile['attributes']['expirationDate']}")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
