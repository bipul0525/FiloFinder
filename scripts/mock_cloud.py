#!/usr/bin/env python3
"""A tiny S3, WebDAV and Google Drive server for testing FiloFinder's cloud accounts.

  scripts/mock_cloud.py [port]        S3 on <port> (default 18790), WebDAV on <port>+1,
                                      Google Drive on <port>+2

S3: path-style, keys TESTKEY / TESTSECRET, region "auto", buckets "photos"
and "docs". Every request must carry a valid AWS Signature Version 4 in
its query string; the signature is checked here from the specification,
independently of the app's own signing code.

WebDAV: user "dav", password "davpass", files kept in a temporary folder.

Google Drive: client "TESTCLIENT" / "TESTCLIENTSECRET". The sign-in page
says yes at once (no at once for the client "REFUSED"). "TESTCOMPANY" is a company's
account with shared drives; "TESTOFF" has the Drive API switched off for its
first three requests. Every key is good
for 25 requests, uploads break off now and then, and some requests are
told to wait, as the real one does; what the app sends is checked against
Google's documentation (PKCE, piece sizes, fields asked for).

Everything lives in memory or a temporary folder and is gone on exit.
MOCK_PAGE=<n> makes S3 listings come in pages of n (default 1000).
"""
import base64, hashlib, hmac, json, os, re, shutil, sys, tempfile, threading, time, urllib.parse as up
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


class Drive(BaseHTTPRequestHandler):
    """Google Drive v3, as far as the app uses it, and Google's sign-in."""
    protocol_version = "HTTP/1.1"
    FOLDER = "application/vnd.google-apps.folder"
    lock = threading.RLock()
    files = {}       # id -> dict(name, mimeType, parents, data, trashed, shared, …)
    codes = {}       # code -> (challenge, redirect address)
    refresh = {"TESTREFRESH": "TESTCLIENT", "TESTREFRESH2": "TESTCOMPANY"}   # lasting key -> client
    tokens = {}      # access token -> requests left
    owners = {}      # access token -> client
    chosen = {}      # lasting key or access token for chosen files only -> True
    seen = set()     # files such keys may see: added with one, or picked
    SCOPE_CHOSEN = "https://www.googleapis.com/auth/drive.file"
    off = 3          # how often "TESTOFF" is still turned away
    sessions = {}    # upload id -> dict(file id or None, about, size, data)
    count = 0

    @classmethod
    def put(cls, name, mime="application/octet-stream", parents=("root",), data=b"", **more):
        cls.count += 1
        fid = more.pop("id", f"id{cls.count:05d}")
        now = iso(time.time())
        cls.files[fid] = dict(id=fid, name=name, mimeType=mime, parents=list(parents), data=data, trashed=False, shared=False,
                              createdTime=f"2026-01-01T00:00:00.{cls.count % 1000:03d}Z", modifiedTime=now, versions=1, **more)
        return fid

    def log_message(self, *a):
        pass

    def reply(self, status, body=b"", kind="application/json; charset=UTF-8", headers=None):
        if isinstance(body, dict):
            body = json.dumps(body)
        if isinstance(body, str):
            body = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def error(self, status, reason, message):
        self.reply(status, {"error": {"code": status, "message": message, "errors": [{"reason": reason, "message": message}]}})

    def shape(self, f, fields):
        out = {k: f[k] for k in ("id", "name", "mimeType", "modifiedTime", "createdTime", "shortcutDetails") if k in f and re.search(rf"\b{k}\b", fields)}
        if "size" in fields and not (f["mimeType"] == self.FOLDER):
            out["size"] = str(len(f["data"]))
        if "quotaBytesUsed" in fields:
            out["quotaBytesUsed"] = str(len(f["data"]))
        if "parents" in fields:
            out["parents"] = f["parents"]
        if "webViewLink" in fields:
            out["webViewLink"] = f"https://drive.google.com/file/d/{f['id']}/view"
        return out

    def sign_in(self, url, q, data):
        if url.path == "/auth":
            need = {"client_id", "redirect_uri", "response_type", "scope", "code_challenge", "code_challenge_method", "state"}
            if not need <= set(q) or q["code_challenge_method"] != "S256" or not q["redirect_uri"].startswith("http://127.0.0.1:"):
                return self.reply(400, "bad request", "text/plain")
            if "trigger_onepick" in q:
                if q["scope"] != self.SCOPE_CHOSEN or q.get("prompt") != "consent":
                    return self.reply(400, "the picker works with drive.file alone", "text/plain")
                self.seen.add(next(i for i, f in self.files.items() if f["name"] == "map.txt"))
            if q["client_id"] == "REFUSED":
                back = up.urlencode({"error": "access_denied", "state": q["state"]})
            else:
                code = "4/" + hashlib.md5(os.urandom(8)).hexdigest()
                self.codes[code] = (q["code_challenge"], q["redirect_uri"], q["scope"])
                back = up.urlencode({"state": q["state"], "code": code, "scope": q["scope"]})
            return self.reply(302, headers={"Location": q["redirect_uri"] + "/?" + back})
        f = dict(up.parse_qsl(data.decode()))
        if url.path == "/revoke":
            ok = f.get("token") in self.refresh
            self.refresh.pop(f.get("token"), None)
            return self.reply(200, {}) if ok else self.reply(400, {"error": "invalid_token"})
        if f.get("client_id") not in ("TESTCLIENT", "TESTCOMPANY", "TESTOFF", "TESTQUICK") or f.get("client_secret") != "TESTCLIENTSECRET":
            return self.reply(401, {"error": "invalid_client", "error_description": "The OAuth client was not found."})
        answer = {"expires_in": 3599, "token_type": "Bearer"}
        if f.get("grant_type") == "authorization_code":
            challenge, back, scope = self.codes.pop(f.get("code"), (None, None, None))
            sum_ = base64.urlsafe_b64encode(hashlib.sha256(f.get("code_verifier", "").encode()).digest()).rstrip(b"=").decode()
            if challenge is None or sum_ != challenge or back != f.get("redirect_uri"):
                return self.reply(400, {"error": "invalid_grant", "error_description": "Bad Request"})
            key = "1//" + hashlib.md5(os.urandom(8)).hexdigest()
            self.refresh[key] = f["client_id"]
            answer.update(refresh_token=key, scope=scope)
            f["refresh_token"] = key
            if scope == self.SCOPE_CHOSEN:
                self.chosen[key] = True
        elif f.get("grant_type") != "refresh_token" or self.refresh.get(f.get("refresh_token")) != f["client_id"]:
            return self.reply(400, {"error": "invalid_grant", "error_description": "Token has been expired or revoked."})
        token = "ya29." + hashlib.md5(os.urandom(8)).hexdigest()
        self.tokens[token] = 25
        self.owners[token] = f["client_id"]
        if f["refresh_token"] in self.chosen:
            self.chosen[token] = True
        answer["access_token"] = token
        return self.reply(200, answer)

    def handle_any(self):
        url = up.urlsplit(self.path)
        q = dict(up.parse_qsl(url.query, keep_blank_values=True))
        length = int(self.headers.get("Content-Length") or 0)
        data = self.rfile.read(length)
        if len(data) != length:
            return
        with self.lock:
            if url.path in ("/auth", "/token", "/revoke"):
                return self.sign_in(url, q, data)
            if url.path.startswith("/session/"):
                return self.piece(url.path[9:], data)
            token = (self.headers.get("Authorization") or "").removeprefix("Bearer ")
            if self.tokens.get(token, 0) <= 0:
                return self.error(401, "authError", "Invalid Credentials")
            self.tokens[token] -= 1
            if self.owners[token] == "TESTOFF" and Drive.off > 0:
                Drive.off -= 1
                return self.error(403, "accessNotConfigured", "Google Drive API has not been used in project 123 before or it is disabled.")
            if self.tokens[token] == 11:
                return self.error(403, "userRateLimitExceeded", "User Rate Limit Exceeded")
            path = url.path
            if path == "/drive/v3/about" and self.command == "GET":
                if "fields" not in q:
                    return self.error(400, "required", "The 'fields' parameter is required for this method.")
                drive = sum(len(f["data"]) for f in self.files.values())
                trash = sum(len(f["data"]) for f in self.files.values() if f["trashed"])
                used = 5_000_000_000 + drive
                return self.reply(200, {"user": {"emailAddress": {"TESTCOMPANY": "boss@company.example", "TESTOFF": "late@example.com", "TESTQUICK": "quick@example.com"}.get(self.owners[token], "someone@example.com")}, "storageQuota": {"limit": "15000000000", "usage": str(used), "usageInDrive": str(drive), "usageInDriveTrash": str(trash)}})
            if path == "/drive/v3/drives":
                drives = [{"id": f["id"], "name": f["name"]} for f in self.files.values() if f.get("drive")] if self.owners[token] == "TESTCOMPANY" else []
                return self.reply(200, {"drives": drives})
            few = token in self.chosen
            if path == "/drive/v3/files" and self.command == "GET":
                return self.listing(q, few)
            if path == "/drive/v3/files/trash" and self.command == "DELETE":
                if few:
                    return self.error(403, "insufficientPermissions", "Request had insufficient authentication scopes.")
                for i in [i for i, f in self.files.items() if f["trashed"]]:
                    del self.files[i]
                return self.reply(204)
            if path == "/drive/v3/files" and self.command == "POST":
                about = json.loads(data)
                fid = self.create(about, b"")
                if few:
                    self.seen.add(fid)
                return self.reply(200, self.shape(self.files[fid], q.get("fields", "id")))
            m = re.fullmatch(r"/(upload/)?drive/v3/files(?:/([^/]+))?(/export)?", path)
            if not m:
                return self.error(404, "notFound", "Not found: " + path)
            fid = m[2]
            f = self.files.get(fid)
            if few and fid not in self.seen:
                f = None
            if m[1]:
                if fid and not f:
                    return self.error(404, "notFound", "File not found: " + fid)
                if q.get("uploadType") == "media" and self.command == "PATCH":
                    f.update(data=data, modifiedTime=iso(time.time()), versions=f["versions"] + 1)
                    return self.reply(200, self.shape(f, q.get("fields", "id")))
                if q.get("uploadType") != "resumable" or self.command != ("PATCH" if fid else "POST"):
                    return self.error(400, "badRequest", "Bad upload")
                uid = hashlib.md5(os.urandom(8)).hexdigest()
                self.sessions[uid] = dict(file=fid, about=json.loads(data), size=int(self.headers["X-Upload-Content-Length"]), data=b"", fields=q.get("fields", "id"), hiccup=0, few=few)
                return self.reply(200, headers={"Location": f"http://127.0.0.1:{self.server.server_port}/session/{uid}"})
            if not f or f["trashed"] and self.command == "GET":
                return self.error(404, "notFound", "File not found: " + str(fid))
            if m[3]:
                if not f["mimeType"].startswith("application/vnd.google-apps."):
                    return self.error(403, "fileNotExportable", "Export only supports Docs Editors files.")
                return self.reply(200, b"exported as " + q["mimeType"].encode(), kind=q["mimeType"])
            if self.command == "GET" and q.get("alt") == "media":
                if f["mimeType"].startswith("application/vnd.google-apps."):
                    return self.error(403, "fileNotDownloadable", "Only files with binary content can be downloaded.")
                return self.reply(200, f["data"], kind=f["mimeType"])
            if self.command == "PATCH":
                if f.get("locked"):
                    return self.error(403, "insufficientFilePermissions", "The user does not have sufficient permissions for this file.")
                about = json.loads(data)
                f.update({k: v for k, v in about.items() if k in ("name", "trashed", "modifiedTime")})
                if "trashed" in about:
                    self.trash_inside(fid, about["trashed"])
                for p in filter(None, q.get("removeParents", "").split(",")):
                    f["parents"].remove(p)
                f["parents"] += [p for p in q.get("addParents", "").split(",") if p]
                return self.reply(200, self.shape(f, q.get("fields", "id")))
            self.error(400, "badRequest", "Not understood.")

    def trash_inside(self, fid, on):
        """What is in a folder goes with it."""
        for f in [f for f in self.files.values() if fid in f["parents"]]:
            f["trashed"] = on
            self.trash_inside(f["id"], on)

    def create(self, about, data):
        parents = about.get("parents") or ["root"]
        assert all(p == "root" or p in self.files for p in parents), parents
        fid = self.put(about["name"], about.get("mimeType", "application/octet-stream"), parents, data)
        if "modifiedTime" in about:
            self.files[fid]["modifiedTime"] = about["modifiedTime"]
        return fid

    def listing(self, q, few):
        if q.get("supportsAllDrives") != "true" or q.get("includeItemsFromAllDrives") != "true":
            return self.error(400, "badRequest", "Shared drives would be left out")
        m = re.fullmatch(r"'([^']+)' in parents and trashed = false", q["q"])
        if m:
            rows = [f for f in self.files.values() if m[1] in f["parents"] and not f["trashed"]]
        elif q["q"] == "sharedWithMe = true and trashed = false":
            rows = [f for f in self.files.values() if f["shared"] and not f["trashed"]]
        elif q["q"] in ("trashed = false", "'me' in owners and trashed = false"):
            rows = [f for f in self.files.values() if not f["trashed"] and not f["shared"] and not f.get("drive")]
        else:
            return self.error(400, "invalid", "Invalid Value: " + q["q"])
        if few:
            rows = [f for f in rows if f["id"] in self.seen]
        order = q.get("orderBy", "createdTime")
        if order not in ("createdTime", "quotaBytesUsed desc"):
            return self.error(400, "invalid", "Invalid Value: " + order)
        rows.sort(key=(lambda f: f["createdTime"]) if order == "createdTime" else (lambda f: -len(f["data"])))
        size = min(int(q.get("pageSize", "100")), PAGE)
        start = int(q.get("pageToken") or 0)
        out = {"files": [self.shape(f, q["fields"]) for f in rows[start:start + size]]}
        if len(rows) > start + size:
            out["nextPageToken"] = str(start + size)
        self.reply(200, out)

    def piece(self, uid, data):
        s = self.sessions.get(uid)
        if not s:
            return self.error(404, "notFound", "No such upload")
        if self.command == "DELETE":
            del self.sessions[uid]
            return self.reply(499)
        got = lambda: {"Range": f"bytes=0-{len(s['data']) - 1}"} if s["data"] else {}
        where = self.headers.get("Content-Range", "")
        if where == f"bytes */{s['size']}":
            return self.reply(308, headers=got())
        m = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", where)
        if not m or int(m[3]) != s["size"] or int(m[1]) != len(s["data"]) or int(m[2]) - int(m[1]) + 1 != len(data):
            return self.error(400, "badRequest", "Bad Content-Range: " + where)
        if int(m[2]) + 1 != s["size"] and len(data) % (256 * 1024):
            return self.error(400, "badRequest", "Pieces must be multiples of 256 KB")
        s["hiccup"] += 1
        if s["size"] > 1 << 20 and s["hiccup"] == 1:       # only part of it arrives
            s["data"] += data[:256 * 1024]
            return self.reply(503, "try again", "text/plain")
        if s["size"] > 1 << 20 and s["hiccup"] == 2:       # takes less than was sent
            s["data"] += data[:512 * 1024]
            return self.reply(308, headers=got())
        s["data"] += data
        if len(s["data"]) < s["size"]:
            return self.reply(308, headers=got())
        del self.sessions[uid]
        if s["file"]:
            f = self.files[s["file"]]
            f.update(data=s["data"], versions=f["versions"] + 1)
            f.update({k: v for k, v in s["about"].items() if k == "modifiedTime"})
        else:
            f = self.files[self.create(s["about"], s["data"])]
            if s["few"]:
                self.seen.add(f["id"])
        self.reply(200, self.shape(f, s["fields"]))

    do_GET = do_PUT = do_POST = do_PATCH = do_DELETE = handle_any

    @classmethod
    def fill(cls):
        """What is there from the start: Google's own documents, twins, a shortcut, things shared by others."""
        own = "application/vnd.google-apps."
        work = cls.put("Work", cls.FOLDER)
        cls.put("Budget", own + "spreadsheet", [work])
        cls.put("Letter", own + "document", [work])
        cls.put("Sign-up", own + "form", [work])
        cls.put("twin.txt", "text/plain", [work], b"first")
        cls.put("twin.txt", "text/plain", [work], b"second")
        cls.put("in/out.txt", "text/plain", [work], b"slash")
        trip = cls.put("Trip", cls.FOLDER, [work])
        cls.put("map.txt", "text/plain", [trip], b"a map")
        cls.put("To the trip", own + "shortcut", [work], shortcutDetails={"targetId": trip, "targetMimeType": cls.FOLDER})
        cls.put("binned.txt", "text/plain", [work], b"old")
        cls.files[f"id{cls.count:05d}"]["trashed"] = True
        theirs = cls.put("From a friend", cls.FOLDER, [], shared_=True)
        cls.files[theirs].update(shared=True, locked=True)
        cls.put("..", cls.FOLDER, [theirs])
        cls.put("hello.txt", "text/plain", [theirs], b"hi there")
        team = cls.put("Team", cls.FOLDER, [], drive=True)
        cls.put("plan.txt", "text/plain", [team], b"the plan")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18790
    Dav.root = tempfile.mkdtemp(prefix="filofinder-dav-")
    s3 = ThreadingHTTPServer(("127.0.0.1", port), S3)
    dav = ThreadingHTTPServer(("127.0.0.1", port + 1), Dav)
    threading.Thread(target=dav.serve_forever, daemon=True).start()
    Drive.fill()
    drive = ThreadingHTTPServer(("127.0.0.1", port + 2), Drive)
    threading.Thread(target=drive.serve_forever, daemon=True).start()
    print(f"S3 on http://127.0.0.1:{port} (TESTKEY / TESTSECRET), WebDAV on http://127.0.0.1:{port + 1} (dav / davpass), "
          f"Google Drive on http://127.0.0.1:{port + 2} (TESTCLIENT / TESTCLIENTSECRET)", flush=True)
    try:
        s3.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        shutil.rmtree(Dav.root, ignore_errors=True)
