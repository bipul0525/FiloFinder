#!/usr/bin/env python3
"""A tiny S3 and WebDAV server for testing FiloFinder's cloud accounts.

  scripts/mock_cloud.py [port]        S3 on <port> (default 18790), WebDAV on <port>+1

S3: path-style, keys TESTKEY / TESTSECRET, region "auto", buckets "photos"
and "docs". Every request must carry a valid AWS Signature Version 4 in
its query string; the signature is checked here from the specification,
independently of the app's own signing code.

WebDAV: user "dav", password "davpass", files kept in a temporary folder.

Everything lives in memory or a temporary folder and is gone on exit.
MOCK_PAGE=<n> makes S3 listings come in pages of n (default 1000).
"""
import base64, hashlib, hmac, os, shutil, sys, tempfile, time, urllib.parse as up
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape

ACCESS, SECRET = "TESTKEY", "TESTSECRET"
PAGE = int(os.environ.get("MOCK_PAGE", "1000"))
buckets = {"photos": {}, "docs": {}}      # bucket -> key -> (bytes, mtime)
uploads = {}                               # upload id -> {part number: bytes}


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(t))


class S3(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, status, body=b"", headers=None, kind="application/xml"):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def error(self, status, code, message):
        self.reply(status, f"<?xml version='1.0'?><Error><Code>{code}</Code><Message>{escape(message)}</Message></Error>")

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def signed(self, url, query):
        """Checks the Signature Version 4 in the query string."""
        q = dict(query)
        try:
            given = q["X-Amz-Signature"]
            access, date, region, service, _ = q["X-Amz-Credential"].split("/")
            names = q["X-Amz-SignedHeaders"].split(";")
            stamp = q["X-Amz-Date"]
        except (KeyError, ValueError):
            self.error(403, "AccessDenied", "The request is not signed.")
            return False
        if access != ACCESS:
            self.error(403, "InvalidAccessKeyId", "The access key is not known.")
            return False
        enc = lambda s: up.quote(s, safe="-_.~")
        cq = "&".join(f"{k}={v}" for k, v in sorted((enc(k), enc(v)) for k, v in query if k != "X-Amz-Signature"))
        ch = "".join(f"{n}:{(self.headers.get(n) or '').strip()}\n" for n in names)
        path = up.quote(up.unquote(url.path), safe="/-_.~")
        request = "\n".join([self.command, path, cq, ch, ";".join(names), "UNSIGNED-PAYLOAD"])
        scope = f"{date}/{region}/{service}/aws4_request"
        to_sign = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(request.encode()).hexdigest()])
        key = ("AWS4" + SECRET).encode()
        for part in (date, region, service, "aws4_request"):
            key = hmac.new(key, part.encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest(), given):
            self.error(403, "SignatureDoesNotMatch", "The signature does not match.")
            return False
        return True

    def handle_any(self):
        url = up.urlsplit(self.path)
        query = up.parse_qsl(url.query, keep_blank_values=True)
        data = self.body() if self.command in ("PUT", "POST") else b""
        if len(data) != int(self.headers.get("Content-Length") or 0):
            return  # the sender gave up part-way: nothing is stored
        if not self.signed(url, query):
            return
        q = dict(query)
        parts = up.unquote(url.path).lstrip("/").split("/", 1)
        bucket, key = parts[0], (parts[1] if len(parts) > 1 else "")
        if not bucket:
            items = "".join(f"<Bucket><Name>{b}</Name><CreationDate>{iso(0)}</CreationDate></Bucket>" for b in sorted(buckets))
            return self.reply(200, f"<?xml version='1.0'?><ListAllMyBucketsResult><Buckets>{items}</Buckets></ListAllMyBucketsResult>")
        if bucket not in buckets:
            return self.error(404, "NoSuchBucket", "The bucket does not exist.")
        store = buckets[bucket]
        if self.command == "GET" and not key:
            return self.listing(bucket, store, q)
        if self.command == "POST" and "uploads" in q:
            uid = hashlib.md5(os.urandom(8)).hexdigest()
            uploads[uid] = {}
            return self.reply(200, f"<?xml version='1.0'?><InitiateMultipartUploadResult><UploadId>{uid}</UploadId></InitiateMultipartUploadResult>")
        if self.command == "PUT" and "uploadId" in q:
            uploads[q["uploadId"]][int(q["partNumber"])] = data
            return self.reply(200, headers={"ETag": '"%s"' % hashlib.md5(data).hexdigest()})
        if self.command == "POST" and "uploadId" in q:
            got = uploads.pop(q["uploadId"])
            store[key] = (b"".join(got[n] for n in sorted(got)), time.time())
            return self.reply(200, "<?xml version='1.0'?><CompleteMultipartUploadResult/>")
        if self.command == "DELETE" and "uploadId" in q:
            uploads.pop(q["uploadId"], None)
            return self.reply(204)
        if self.command == "PUT":
            source = self.headers.get("x-amz-copy-source")
            if source:
                sb, sk = up.unquote(source).lstrip("/").split("/", 1)
                if sk not in buckets.get(sb, {}):
                    return self.error(404, "NoSuchKey", "The key to copy does not exist.")
                store[key] = (buckets[sb][sk][0], time.time())
                return self.reply(200, "<?xml version='1.0'?><CopyObjectResult/>")
            store[key] = (data, time.time())
            return self.reply(200, headers={"ETag": '"%s"' % hashlib.md5(data).hexdigest()})
        if self.command in ("GET", "HEAD"):
            if key not in store:
                return self.error(404, "NoSuchKey", "The key does not exist.")
            return self.reply(200, store[key][0], kind="application/octet-stream")
        if self.command == "DELETE":
            store.pop(key, None)
            return self.reply(204)
        self.error(400, "BadRequest", "Not understood.")

    def listing(self, bucket, store, q):
        prefix, delimiter = q.get("prefix", ""), q.get("delimiter", "")
        start = int(q.get("continuation-token") or 0)
        rows, seen = [], set()
        for key in sorted(store):
            if not key.startswith(prefix):
                continue
            rest = key[len(prefix):]
            if delimiter and delimiter in rest:
                folder = prefix + rest.split(delimiter)[0] + delimiter
                if folder not in seen:
                    seen.add(folder)
                    rows.append(("p", folder))
            else:
                rows.append(("k", key))
        page, more = rows[start:start + PAGE], len(rows) > start + PAGE
        out = "".join(
            f"<CommonPrefixes><Prefix>{escape(v)}</Prefix></CommonPrefixes>" if kind == "p" else
            f"<Contents><Key>{escape(v)}</Key><LastModified>{iso(store[v][1])}</LastModified><Size>{len(store[v][0])}</Size></Contents>"
            for kind, v in page)
        token = f"<NextContinuationToken>{start + PAGE}</NextContinuationToken>" if more else ""
        self.reply(200, f"<?xml version='1.0'?><ListBucketResult><Name>{bucket}</Name><IsTruncated>{'true' if more else 'false'}</IsTruncated>{token}{out}</ListBucketResult>")

    do_GET = do_PUT = do_POST = do_DELETE = do_HEAD = handle_any


class Dav(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    root = ""

    def log_message(self, *a):
        pass

    def reply(self, status, body=b"", kind="application/xml"):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def local(self, path=None):
        rel = up.unquote(up.urlsplit(path or self.path).path).strip("/")
        return os.path.join(self.root, rel) if rel else self.root

    def handle_any(self):
        data = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if len(data) != int(self.headers.get("Content-Length") or 0):
            return
        expected = "Basic " + base64.b64encode(b"dav:davpass").decode()
        if self.headers.get("Authorization") != expected:
            return self.reply(401)
        p = self.local()
        if self.command == "PROPFIND":
            if not os.path.exists(p):
                return self.reply(404)
            names = [None] + (sorted(os.listdir(p)) if os.path.isdir(p) and self.headers.get("Depth") != "0" else [])
            base = up.unquote(up.urlsplit(self.path).path).rstrip("/")
            out = ""
            for n in names:
                full = p if n is None else os.path.join(p, n)
                href = up.quote(base + ("" if n is None else "/" + n)) + ("/" if os.path.isdir(full) else "")
                kind = "<d:resourcetype><d:collection/></d:resourcetype>" if os.path.isdir(full) else "<d:resourcetype/>"
                size = "" if os.path.isdir(full) else f"<d:getcontentlength>{os.path.getsize(full)}</d:getcontentlength>"
                quota = "<d:quota-used-bytes>123456</d:quota-used-bytes><d:quota-available-bytes>1000000</d:quota-available-bytes>" if n is None else ""
                out += (f"<d:response><d:href>{escape(href or '/')}</d:href><d:propstat><d:prop>{kind}{size}"
                        f"<d:getlastmodified>{formatdate(os.path.getmtime(full), usegmt=True)}</d:getlastmodified>{quota}"
                        f"</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>")
            return self.reply(207, f'<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">{out}</d:multistatus>')
        if self.command == "GET":
            if not os.path.isfile(p):
                return self.reply(404)
            return self.reply(200, open(p, "rb").read(), kind="application/octet-stream")
        if self.command == "PUT":
            if not os.path.isdir(os.path.dirname(p)):
                return self.reply(409)
            open(p, "wb").write(data)
            return self.reply(201)
        if self.command == "MKCOL":
            if os.path.exists(p):
                return self.reply(405)
            os.mkdir(p)
            return self.reply(201)
        if self.command == "DELETE":
            if not os.path.exists(p):
                return self.reply(404)
            shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
            return self.reply(204)
        if self.command == "MOVE":
            to = self.local(self.headers.get("Destination"))
            if os.path.exists(to):
                return self.reply(412)
            os.rename(p, to)
            return self.reply(201)
        self.reply(400)

    do_GET = do_PUT = do_DELETE = do_PROPFIND = do_MKCOL = do_MOVE = handle_any


if __name__ == "__main__":
    import threading
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18790
    Dav.root = tempfile.mkdtemp(prefix="filofinder-dav-")
    s3 = ThreadingHTTPServer(("127.0.0.1", port), S3)
    dav = ThreadingHTTPServer(("127.0.0.1", port + 1), Dav)
    threading.Thread(target=dav.serve_forever, daemon=True).start()
    print(f"S3 on http://127.0.0.1:{port} (TESTKEY / TESTSECRET), WebDAV on http://127.0.0.1:{port + 1} (dav / davpass)", flush=True)
    try:
        s3.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        shutil.rmtree(Dav.root, ignore_errors=True)
