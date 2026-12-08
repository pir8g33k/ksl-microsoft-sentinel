"""Unit tests for imperva_worker (no network, no Azure). Run: python3 -m unittest discover -s tests -v"""
import base64
import hashlib
import json
import os
import sys
import unittest
import zlib

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import imperva_worker as w  # noqa: E402

LINE_ATTACK = (r"CEF:0|Incapsula|SIEMintegration|1|1|Illegal Resource Access|3| fileId=3412 "
               r"sourceServiceName=www.example.com siteid=123 suid=0 requestClientApplication=Mozilla/5.0 "
               r"(Windows NT 10.0; Win64) deviceFacility=hkg cs2=true cs2Label=Javascript Support "
               r"cs6=Chrome cs6Label=clapp act=REQ_BLOCKED_SECURITY request=www.example.com/admin "
               r"requestMethod=GET qstr=a\=1&b\=2 app=HTTPS cn1=403 src=203.0.113.7 cpt=5555 "
               r"start=1765100000000 ccode=HK xff=203.0.113.7 cs9=Block admin cs9Label=Rule name")
LINE_NORMAL = (r"CEF:0|Incapsula|SIEMintegration|1|1|Normal|0| fileId=3413 sourceServiceName=www.example.com "
               r"act=REQ_PASSED request=www.example.com/ requestMethod=GET app=HTTPS cn1=200 src=198.51.100.4 "
               r"cpt=443 start=1765100001000")


def imperva_file(lines, compress=True, header=True, rsa_public=None, key_id="1"):
    body = ("\n".join(lines) + "\n").encode()
    checksum = hashlib.md5(body).hexdigest()
    if compress:
        body = zlib.compress(body)
    extra = ""
    if rsa_public is not None:
        from cryptography.hazmat.primitives.asymmetric import padding
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        aes = os.urandom(16)
        enc_key = base64.b64encode(rsa_public.encrypt(base64.b64encode(aes), padding.PKCS1v15())).decode()
        body += b"\x00" * (-len(body) % 16)            # block-align; zlib ignores trailing bytes
        e = Cipher(algorithms.AES(aes), modes.CBC(b"\x00" * 16)).encryptor()
        body = e.update(body) + e.finalize()
        extra = f"publicKeyId:{key_id}\nkey:{enc_key}\n"
    if not header:
        return body
    hdr = f"accountId:1234\nconfigId:5678\nchecksum:{checksum}\nformat:CEF\nstartTime:1\nendTime:2\n{extra}"
    return hdr.encode() + b"|==|\n" + body


class FakeResponse:
    def __init__(self, status=200, content=b"", payload=None, headers=None):
        self.status_code, self.content, self._payload, self.headers = status, content, payload, headers or {}

    def json(self):
        return self._payload

    def raise_for_status(self):
        if self.status_code >= 400:
            raise RuntimeError(f"HTTP {self.status_code}")


class FakeImperva:
    def __init__(self, files):
        self.files, self.gets = files, []

    def get(self, url, auth=None, timeout=None):
        name = url.rsplit("/", 1)[1]
        self.gets.append(name)
        if name == "logs.index":
            return FakeResponse(content=("\n".join(self.files) + "\n").encode())
        return FakeResponse(content=self.files[name])


class FakeSentinel:
    def __init__(self, fail_first=0):
        self.batches, self.fail_first = [], fail_first

    def post(self, url, data=None, timeout=None, headers=None):
        if "oauth2" in url:
            return FakeResponse(payload={"access_token": "t", "expires_in": 3600})
        if self.fail_first:
            self.fail_first -= 1
            return FakeResponse(status=429, headers={"Retry-After": "0"})
        self.batches.append(json.loads(data))
        return FakeResponse(status=204)


class ParseTests(unittest.TestCase):
    def test_attack_row(self):
        r = w.to_row(LINE_ATTACK)
        self.assertEqual(r["DeviceVendor"], "Incapsula")
        self.assertEqual(r["EventName"], "Illegal Resource Access")
        self.assertEqual(r["Severity"], "3")
        self.assertEqual(r["Action"], "REQ_BLOCKED_SECURITY")
        self.assertEqual(r["SourceIP"], "203.0.113.7")
        self.assertEqual(r["SourcePort"], 5555)
        self.assertEqual(r["HttpStatus"], 403)
        self.assertEqual(r["QueryString"], "a=1&b=2")
        self.assertEqual(r["UserAgent"], "Mozilla/5.0 (Windows NT 10.0; Win64)")
        self.assertEqual(r["SiteName"], "www.example.com")
        self.assertEqual(r["Extension"]["cs9"], "Block admin")
        self.assertEqual(r["Extension"]["cs2Label"], "Javascript Support")
        self.assertTrue(r["TimeGenerated"].startswith("2025-12-07T09:33:20"))

    def test_not_cef(self):
        self.assertIsNone(w.to_row("accountId:1234"))

    def test_escaped_pipe_in_header(self):
        r = w.to_row(r"CEF:0|Incapsula|SIEMintegration|1|1|Name with \| pipe|3| act=REQ_PASSED src=1.1.1.1")
        self.assertEqual(r["EventName"], r"Name with \| pipe")
        self.assertEqual(r["SourceIP"], "1.1.1.1")


class DecodeTests(unittest.TestCase):
    def test_compressed(self):
        self.assertEqual(list(w.cef_lines(w.decode_file(imperva_file([LINE_ATTACK, LINE_NORMAL])))),
                         [LINE_ATTACK, LINE_NORMAL])

    def test_uncompressed(self):
        self.assertEqual(len(list(w.cef_lines(w.decode_file(imperva_file([LINE_NORMAL], compress=False))))), 1)

    def test_no_header(self):
        self.assertEqual(len(list(w.cef_lines(w.decode_file(imperva_file([LINE_NORMAL], False, False))))), 1)

    def test_encrypted(self):
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import rsa
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL,
                                serialization.NoEncryption())
        raw = imperva_file([LINE_ATTACK], rsa_public=key.public_key(), key_id="2")
        text = w.decode_file(raw, lambda kid: pem if kid == "2" else None)
        self.assertEqual(list(w.cef_lines(text)), [LINE_ATTACK])
        with self.assertRaises(ValueError):
            w.decode_file(raw)


class RunTests(unittest.TestCase):
    def setUp(self):
        files = {"1234_2.log": imperva_file([LINE_NORMAL]), "1234_10.log": imperva_file([LINE_ATTACK, LINE_NORMAL]),
                 "1234_1.log": imperva_file([LINE_ATTACK])}
        self.imp_http = FakeImperva(files)
        self.imperva = w.ImpervaClient("https://logs1.incapsula.com/1234_5678", "id", "key", session=self.imp_http)

    def sentinel(self, http):
        return w.LogsIngestionClient("tenant", "app", "secret", "https://dce.example.ingest.monitor.azure.com",
                                     "dcr-1", "Custom-ImpervaWAFPush", session=http)

    def test_index_sorted_by_sequence(self):
        self.assertEqual(self.imperva.index(), ["1234_1.log", "1234_2.log", "1234_10.log"])

    def test_run_once_and_state(self):
        http, saved = FakeSentinel(fail_first=1), []
        stats = w.run_once(self.imperva, self.sentinel(http), set(), lambda d, l: saved.append(sorted(d)))
        self.assertEqual((stats["files"], stats["events"], stats["failed"]), (3, 4, []))
        self.assertEqual(saved[-1], sorted(["1234_1.log", "1234_2.log", "1234_10.log"]))
        self.assertEqual(sum(len(b) for b in http.batches), 4)
        # second run: nothing new, no file downloads
        self.imp_http.gets.clear()
        stats = w.run_once(self.imperva, self.sentinel(FakeSentinel()), set(saved[-1]), lambda d, l: None)
        self.assertEqual((stats["new"], self.imp_http.gets), (0, ["logs.index"]))

    def test_batches_respect_limit(self):
        rows = [w.to_row(LINE_ATTACK)] * 5000
        sizes = [len(json.dumps(b, separators=(",", ":"))) for b in w.batches(rows)]
        self.assertTrue(all(s <= w.MAX_BATCH_BYTES for s in sizes))
        self.assertEqual(sum(len(b) for b in w.batches(rows)), 5000)


if __name__ == "__main__":
    unittest.main()
