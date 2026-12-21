#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/bin/cluster-serve"
SITE="$ROOT/examples/demo_site"
OUT="$ROOT/tests/out"
WORK="$OUT/work_site"
rm -rf "$OUT"
mkdir -p "$WORK/cgi-bin"
cp -r "$SITE/." "$WORK/"

# Prepare large 256 KB file for 64KB chunked streaming & Byte-Range tests
python3 - <<PY
data = (b"0123456789ABCDEF" * 16384)
with open("$WORK/big.bin", "wb") as f:
    f.write(data)
import gzip
with gzip.open("$WORK/style.css.gz", "wb") as f:
    f.write(open("$WORK/style.css", "rb").read())
PY

cat > "$WORK/cgi-bin/hello.py" << 'PY'
#!/usr/bin/env python3
import os
print("Content-Type: application/json")
print("")
print('{"cgi":true,"method":"' + os.environ.get("REQUEST_METHOD","") + '","q":"' + os.environ.get("QUERY_STRING","") + '"}')
PY
chmod +x "$WORK/cgi-bin/hello.py"

echo "=== 1. Help & Version ==="
"$BIN" --help | grep -q "cluster-serve v2.0.0"
"$BIN" --version | grep -q "cluster-serve 2.0.0"

echo "=== 2. Basic, Clean URLs, Traversal 403, 404, CORS, Security Headers, Gzip, ETag, 304 ==="
PORT1=18923
"$BIN" "$WORK" -p "$PORT1" --cors --secure --gzip --json --max-reqs 8 > "$OUT/srv1.log" 2>&1 &
PID1=$!
sleep 0.25

curl -sf "http://127.0.0.1:$PORT1/" | grep -q "Hello from cluster-serve"
curl -sfI "http://127.0.0.1:$PORT1/style.css" | grep -iq "X-Content-Type-Options: nosniff"
curl -sf -H "Accept-Encoding: gzip" -D "$OUT/gz_hdr.txt" "http://127.0.0.1:$PORT1/style.css" | gzip -dc | grep -q "body"
grep -iq "Content-Encoding: gzip" "$OUT/gz_hdr.txt"
curl -sf "http://127.0.0.1:$PORT1/about" | grep -q "About Page"
CODE_TRAV=$(curl -s -o /dev/null -w "%{http_code}" --path-as-is "http://127.0.0.1:$PORT1/../LICENSE")
[ "$CODE_TRAV" -eq 403 ]
CODE_404=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:$PORT1/nonexistent.html")
[ "$CODE_404" -eq 404 ]
ETAG=$(curl -sfI "http://127.0.0.1:$PORT1/api.json" | awk -F': ' 'tolower($1)=="etag"{print $2}' | tr -d '\r')
CODE_304=$(curl -s -o /dev/null -w "%{http_code}" -H "If-None-Match: $ETAG" "http://127.0.0.1:$PORT1/api.json")
[ "$CODE_304" -eq 304 ]
wait "$PID1"
grep -q '"status":200' "$OUT/srv1.log"
grep -q '"status":304' "$OUT/srv1.log"

echo "=== 3. Epoll Concurrency, HTTP/1.1 Keep-Alive, 64KB Streaming & Byte-Range (206/416) ==="
PORT2=18924
"$BIN" "$WORK" -p "$PORT2" --max-reqs 6 --quiet &
PID2=$!
sleep 0.25

python3 - <<PY
import socket, urllib.request

# 3a. Open an idle slow socket A, verify socket B still gets served concurrently via epoll!
slow = socket.create_connection(("127.0.0.1", $PORT2), timeout=3)

# 3b. Keep-Alive: 2 requests over a single persistent TCP socket B
s = socket.create_connection(("127.0.0.1", $PORT2), timeout=3)
def recv_one(sock):
    buf = b""
    while b"\r\n\r\n" not in buf:
        c = sock.recv(4096)
        if not c: break
        buf += c
    head, rest = buf.split(b"\r\n\r\n", 1)
    clen = 0
    for ln in head.decode().split("\r\n"):
        if ln.lower().startswith("content-length:"):
            clen = int(ln.split(":", 1)[1].strip())
    while len(rest) < clen:
        c = sock.recv(65536)
        if not c: break
        rest += c
    return head.decode(), rest[:clen]

s.sendall(b"GET /api.json HTTP/1.1\r\nHost: localhost\r\n\r\n")
h1, b1 = recv_one(s)
assert "200 OK" in h1 and "keep-alive" in h1.lower(), h1
assert b"cluster-serve" in b1

# Request 2 on the SAME socket: 256KB file streamed in 64KB chunks
s.sendall(b"GET /big.bin HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
h2, b2 = recv_one(s)
assert "200 OK" in h2 and "Accept-Ranges: bytes" in h2, h2
assert len(b2) == 262144 and b2[:16] == b"0123456789ABCDEF", len(b2)
s.close()
slow.close()

# 3c. Byte-Range 206 Partial Content (bytes=10-25 and suffix bytes=-16) & 416
req = urllib.request.Request(f"http://127.0.0.1:$PORT2/big.bin", headers={"Range": "bytes=10-25"})
with urllib.request.urlopen(req) as resp:
    assert resp.status == 206, resp.status
    assert resp.headers.get("Content-Range") == "bytes 10-25/262144"
    assert resp.read() == b"ABCDEF0123456789"

req2 = urllib.request.Request(f"http://127.0.0.1:$PORT2/big.bin", headers={"Range": "bytes=-16"})
with urllib.request.urlopen(req2) as resp:
    assert resp.status == 206
    assert resp.read() == b"0123456789ABCDEF"
PY

CODE_416=$(curl -s -o /dev/null -w "%{http_code}" -H "Range: bytes=9999999-10000000" "http://127.0.0.1:$PORT2/big.bin")
[ "$CODE_416" -eq 416 ]
# 6th request: SPA/root check to finish --max-reqs 6
curl -sf "http://127.0.0.1:$PORT2/" >/dev/null
wait "$PID2"

echo "=== 4. Auth (--auth), Upload (--upload), CGI (--cgi) & SPA Fallback ==="
PORT3=18925
"$BIN" "$WORK" -p "$PORT3" --auth "admin:secret" --upload --cgi --spa --max-reqs 5 --quiet &
PID3=$!
sleep 0.25

CODE_401=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:$PORT3/")
[ "$CODE_401" -eq 401 ]
CODE_201=$(curl -s -o /dev/null -w "%{http_code}" -u "admin:secret" -X PUT -d "uploaded-body-ok" "http://127.0.0.1:$PORT3/uploads/hello.txt")
[ "$CODE_201" -eq 201 ]
curl -sf -u "admin:secret" "http://127.0.0.1:$PORT3/uploads/hello.txt" | grep -q "uploaded-body-ok"
curl -sf -u "admin:secret" "http://127.0.0.1:$PORT3/cgi-bin/hello.py?foo=bar" | grep -q '"cgi":true'
curl -sf -u "admin:secret" "http://127.0.0.1:$PORT3/dashboard/settings" | grep -q "Hello from cluster-serve"
wait "$PID3"

echo ""
echo "ALL CLUSTER-SERVE v2.0.0 TESTS PASSED!"
