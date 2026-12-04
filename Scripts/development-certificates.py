#!/usr/bin/env python3

"""The team's development certificates, through the App Store Connect API (#685).

Scripts/testflight.sh archives on a runner that is new every time: Xcode signs the archive with an
"Apple Development" identity it creates on the account, whose private key is lost with the runner.
Left there, those certificates fill the account until Xcode refuses to create one more. The script
lists the certificates before archiving and revokes, on the way out, those that appeared since:

  Scripts/development-certificates.py list > before.txt
  Scripts/development-certificates.py revoke-new before.txt

It reads the key the script decoded, `ASC_API_KEY_PATH`, with `ASC_API_KEY_ID` and
`ASC_API_ISSUER_ID`. Standard library only, and `openssl` for the ES256 signature.
"""

import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
TYPES = "DEVELOPMENT,IOS_DEVELOPMENT"
# What Xcode names a certificate it creates with an API key. A teammate's Xcode creating their own
# during the run names it after them, and keeps it.
CREATED_BY_API = "Created via API"


def fail(message):
    print(f"development-certificates: {message}", file=sys.stderr)
    sys.exit(1)


def base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der):
    """An ECDSA signature as JWS wants it, r and s on 32 bytes each, from openssl's DER."""

    def integer(offset):
        if der[offset] != 0x02:
            fail("unexpected signature from openssl")
        length = der[offset + 1]
        value = der[offset + 2 : offset + 2 + length].lstrip(b"\x00")
        return value.rjust(32, b"\x00"), offset + 2 + length

    if der[0] != 0x30:
        fail("unexpected signature from openssl")
    offset = 3 if der[1] & 0x80 else 2
    r, offset = integer(offset)
    s, _ = integer(offset)
    return r + s


def token():
    try:
        key_path = os.environ["ASC_API_KEY_PATH"]
        key_id = os.environ["ASC_API_KEY_ID"]
        issuer = os.environ["ASC_API_ISSUER_ID"]
    except KeyError as missing:
        fail(f"{missing.args[0]} is not set")
    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signing_input = ".".join(
        base64url(json.dumps(part, separators=(",", ":")).encode()) for part in (header, payload)
    )
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing_input.encode(),
        capture_output=True,
        check=True,
    ).stdout
    return f"{signing_input}.{base64url(raw_signature(der))}"


def request(method, url, bearer):
    call = urllib.request.Request(url, method=method, headers={"Authorization": f"Bearer {bearer}"})
    try:
        with urllib.request.urlopen(call, timeout=30) as response:
            body = response.read()
    except urllib.error.HTTPError as error:
        fail(f"{method} {url}: {error.code} {error.read().decode(errors='replace')[:400]}")
    return json.loads(body) if body else None


def certificates(bearer):
    """{id: name} of every development certificate of the team."""
    query = urllib.parse.urlencode(
        {
            "filter[certificateType]": TYPES,
            "fields[certificates]": "name,displayName,certificateType",
            "limit": 200,
        }
    )
    url = f"{API}/certificates?{query}"
    found = {}
    while url:
        page = request("GET", url, bearer)
        for certificate in page.get("data", []):
            attributes = certificate.get("attributes", {})
            found[certificate["id"]] = " / ".join(
                filter(None, (attributes.get("name"), attributes.get("displayName")))
            )
        url = page.get("links", {}).get("next")
    return found


def main(arguments):
    if arguments[:1] == ["list"] and len(arguments) == 1:
        for identifier in sorted(certificates(token())):
            print(identifier)
    elif arguments[:1] == ["revoke-new"] and len(arguments) == 2:
        with open(arguments[1]) as snapshot:
            before = {line.strip() for line in snapshot if line.strip()}
        bearer = token()
        for identifier, name in sorted(certificates(bearer).items()):
            if identifier in before:
                continue
            if CREATED_BY_API not in name:
                print(f"kept {identifier} ({name}): not created with an API key", file=sys.stderr)
                continue
            request("DELETE", f"{API}/certificates/{identifier}", bearer)
            print(f"revoked {identifier} ({name})")
    else:
        fail("usage: development-certificates.py list | revoke-new <snapshot>")


if __name__ == "__main__":
    main(sys.argv[1:])
