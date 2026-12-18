#!/usr/bin/env python3
"""The recovery-blob vector the Apple apps test against (jagajaga/suslik frontdesk/PROTOCOL.md §6), made with the
reference Argon2 (argon2-cffi) and pyca/cryptography, not with the Swift code it checks. Every value is invented and
fixed, so the file is the same on every run. The server's vectors have no recovery blob yet; when they do, this goes.
  python3 scripts/circles_recovery_vector.py > Tests/CirclesCoreTests/Vectors/app/recovery.json
Needs argon2-cffi and cryptography (>= 47, for X-Wing)."""
import base64
import hashlib
import json

from argon2.low_level import Type, hash_secret_raw
from cryptography.hazmat.primitives.asymmetric import mlkem, x25519
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def head(major, n):
    if n < 24:
        return bytes([(major << 5) | n])
    for info, size in ((24, 1), (25, 2), (26, 4), (27, 8)):
        if n < 1 << (8 * size):
            return bytes([(major << 5) | info]) + n.to_bytes(size, "big")


def dcbor(v):
    if isinstance(v, int):
        return head(0, v) if v >= 0 else head(1, -1 - v)
    if isinstance(v, str):
        b = v.encode()
        return head(3, len(b)) + b
    if isinstance(v, list):
        return head(4, len(v)) + b"".join(dcbor(x) for x in v)
    items = sorted((dcbor(k), dcbor(x)) for k, x in v.items())
    return head(5, len(items)) + b"".join(k + x for k, x in items)


def xwing_pub(seed):
    ex = hashlib.shake_256(seed).digest(96)
    m = mlkem.MLKEM768PrivateKey.from_seed_bytes(ex[:64]).public_key().public_bytes_raw()
    x = x25519.X25519PrivateKey.from_private_bytes(ex[64:]).public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    return b64u(m + x)


code = bytes.fromhex("5a17c0de5a17c0de5a17c0de5a17c0de")
salt = bytes.fromhex("0f1e2d3c4b5a69788796a5b4c3d2e1f0")
nonce = bytes.fromhex("a0a1a2a3a4a5a6a7a8a9aaab")
out = hash_secret_raw(code, salt, time_cost=3, memory_cost=262144, parallelism=1, hash_len=64, type=Type.ID)
contents = {"recovery_approver": "4faa9aa967d29edb4087415526ee3b30c9b09d78310fe0b3b000abb6d14298c0",
            "audit_seeds": ["7ecd83ec11a48ae672ba29f1be295442ab77f742e2b2053bd0e168b5238537fe"],
            "pins": {"components": "5e3c08c6f076f98326ba447327ae412e93e7878f096a36eb98e18537dc1e956d",
                     "recovery_pub": xwing_pub(out[:32]), "genesis": hashlib.sha256(b"an invented genesis").hexdigest()}}
ct = AESGCM(out[32:]).encrypt(nonce, dcbor(contents), b"suslik-recovery-blob-v1")
print(json.dumps({
    "about": "PROTOCOL.md §6: Argon2id(code, salt, t=3, m=262144 KiB, p=1, 64); [0:32] recovery seed, [32:64] blob key; "
             "ct = AES-256-GCM(blob key, nonce, dCBOR(contents), aad 'suslik-recovery-blob-v1')",
    "code_hex": code.hex(), "argon2id_hex": out.hex(), "recovery_pub": xwing_pub(out[:32]),
    "blob": {"v": 1, "salt": b64u(salt), "nonce": b64u(nonce), "ct": b64u(ct)}, "contents": contents,
}, indent=1, ensure_ascii=False))
