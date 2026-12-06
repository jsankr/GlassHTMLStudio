#!/usr/bin/env python3
"""Short-lived App Store signing assets for CI, through the App Store Connect API.

    asc_signing.py setup   --bundle-id ID --out DIR   creates a distribution certificate
                                                      (private key generated here, never sent)
                                                      and an App Store provisioning profile
    asc_signing.py cleanup --state DIR                deletes the profile and revokes the certificate

Credentials come from the environment: ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (.p8 file).
Revoking the certificate afterwards doesn't affect builds already uploaded to App Store Connect.
"""
import argparse
import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID

API = "https://api.appstoreconnect.apple.com/v1"


class ASCError(Exception):
    """An App Store Connect API request failed; the message carries Apple's error details."""
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def make_token(key_id, issuer_id, private_key_pem, now=None):
    now = int(now or time.time())
    return jwt.encode({"iss": issuer_id, "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"},
                      private_key_pem, algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})


def make_csr(common_name):
    """New RSA key and a CSR for it. The key stays on this machine."""
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, common_name)]))
           .sign(key, hashes.SHA256()))
    key_pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL,
                                serialization.NoEncryption())
    return key_pem, csr.public_bytes(serialization.Encoding.PEM).decode()


class Client:
    def __init__(self):
        with open(os.environ["ASC_KEY_PATH"], "rb") as f:
            self.key = f.read()
        self.key_id = os.environ["ASC_KEY_ID"]
        self.issuer = os.environ["ASC_ISSUER_ID"]

    def call(self, method, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        url = path if path.startswith("https://") else API + path
        req = urllib.request.Request(url, data=data, method=method, headers={
            "Authorization": "Bearer " + make_token(self.key_id, self.issuer, self.key),
            "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors="replace")
            try:
                errs = json.loads(detail).get("errors", [])
                detail = "; ".join(f"{x.get('code')}: {x.get('title')} - {x.get('detail')}" for x in errs) or detail
            except ValueError:
                pass
            raise ASCError(e.code, f"App Store Connect {method} {path.split('?')[0]} failed ({e.code}): {detail}")


def setup(args):
    c = Client()
    os.makedirs(args.out, exist_ok=True)
    run = os.environ.get("GITHUB_RUN_ID", str(int(time.time())))

    bundles = c.call("GET", "/bundleIds?" + urllib.parse.urlencode({"filter[identifier]": args.bundle_id, "limit": 200}))
    bundle = next((b for b in bundles.get("data", []) if b["attributes"]["identifier"] == args.bundle_id), None)
    if not bundle:
        sys.exit(f"::error::App ID {args.bundle_id} is not registered in Certificates, Identifiers & Profiles")

    key_pem, csr_pem = make_csr(f"Glass HTML Studio CI {run}")
    cert = c.call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
        "certificateType": "DISTRIBUTION", "csrContent": csr_pem}}})["data"]
    state = {"certificate_id": cert["id"]}
    _save(args.out, state)  # saved first so cleanup can revoke it even if a later step fails

    with open(os.path.join(args.out, "dist.key.pem"), "wb") as f:
        f.write(key_pem)
    os.chmod(os.path.join(args.out, "dist.key.pem"), 0o600)
    with open(os.path.join(args.out, "dist.cer"), "wb") as f:
        f.write(base64.b64decode(cert["attributes"]["certificateContent"]))

    name = f"Glass HTML Studio CI {run}"
    profile = c.call("POST", "/profiles", {"data": {"type": "profiles",
        "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}},
                          "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]}}}})["data"]
    state.update(profile_id=profile["id"], profile_name=profile["attributes"]["name"], profile_uuid=profile["attributes"]["uuid"])
    with open(os.path.join(args.out, "app.mobileprovision"), "wb") as f:
        f.write(base64.b64decode(profile["attributes"]["profileContent"]))
    _save(args.out, state)
    print(f"Created certificate {cert['id']} and profile '{name}' ({profile['attributes']['uuid']})")


def cleanup(args):
    path = os.path.join(args.state, "state.json")
    if not os.path.exists(path):
        print("Nothing to clean up")
        return
    with open(path) as f:
        state = json.load(f)
    c = Client()
    if state.get("profile_id"):
        c.call("DELETE", f"/profiles/{state['profile_id']}")
        print("Deleted provisioning profile")
    if state.get("certificate_id"):
        c.call("DELETE", f"/certificates/{state['certificate_id']}")
        print("Revoked temporary certificate")


def _save(out, state):
    with open(os.path.join(out, "state.json"), "w") as f:
        json.dump(state, f)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("setup")
    s.add_argument("--bundle-id", required=True)
    s.add_argument("--out", required=True)
    c = sub.add_parser("cleanup")
    c.add_argument("--state", required=True)
    args = p.parse_args()
    try:
        {"setup": setup, "cleanup": cleanup}[args.cmd](args)
    except ASCError as e:
        sys.exit(f"::error::{e}")


if __name__ == "__main__":
    main()
