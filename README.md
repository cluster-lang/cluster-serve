# `cluster-serve` v2.0.0

> **Status:** This project is under active development — new features will be continuously added over time, and it is **ready for testing and real-world use**.

A fast, zero-dependency, pure-Cluster **Concurrent `epoll` HTTP/1.1 Static, Streaming, SPA, Upload & CGI Web Server** compiled into a single **139 KB** native Linux binary (**237 KB** standalone Windows `.exe`, plus `arm64-apple-darwin` object).

---

## Features

- **Ultra-Light & Concurrent:** **`139 KB`** binary, **~0.42 ms** cold start, non-blocking **`epoll`** reactor (up to 128 concurrent connections) with **HTTP/1.1 Keep-Alive**, reaching **7,443 req/s** (**12.1× faster overall** than `python3 -m http.server`).
- **64 KB Streaming & Byte-Range (`206` / `416`):** Streams large files and videos in constant 64 KB chunks with full `Range: bytes=...`, suffix ranges (`bytes=-N`), and `Accept-Ranges: bytes` seeking support.
- **Caching & Compression:** Automatic `ETag` + `304 Not Modified` (`If-None-Match`), `--cache <sec>`, and `--gzip` pre-compressed `.gz` content negotiation (`Vary: Accept-Encoding`).
- **Upload, Auth & CGI/1.1:**
  - `--upload`: `PUT`/`POST` file uploads + built-in upload bar in directory listings.
  - `--auth user:pass`: HTTP Basic Authentication (`401 Unauthorized`).
  - `--cgi`: Executes `cgi-bin/` scripts and `.cgi` / `.py` / `.sh` / `.pl` scripts with CGI/1.1 environment variables.
- **Clean URLs, SPA & Security:** Resolves `/about` → `about/index.html` or `about.html`, `--spa` fallback to `index.html`, `..` path-traversal guard (`403`), `--cors`, `--secure` (`X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy: no-referrer`), `--json` logs, `--max-reqs <N>`.

---

## Quick Start

```bash
# Build
cl build -O2 src/main.cl -o bin/cluster-serve

# Serve the current folder on port 8080 (like python3 -m http.server)
./bin/cluster-serve .

# Serve any folder on a custom port
./bin/cluster-serve /path/to/folder -p 3000

# Full dev / media / upload server
./bin/cluster-serve dist/ -p 3000 --spa --cors --gzip --upload --secure
```

---

## Tests & Benchmarks

Run the live HTTP integration test suite (concurrency, Keep-Alive, Range 206/416, ETag 304, gzip, Basic Auth, PUT upload, CGI, SPA):
```bash
bash tests/run_all.sh
```

See [benchmark.md](benchmark.md) for throughput, wake-up time, combined totals, and feature comparisons against `python3 -m http.server`, `miniserve`, `caddy`, and Node `serve`.

---

## License

Non-Commercial License — see [LICENSE](LICENSE). For commercial licensing, contact `zk-mohammad@proton.me`.
