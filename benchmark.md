# `cluster-serve` v2.0.0 Benchmark & Comparison

Measured on Linux (`x86_64`), comparing the standalone **139 KB** pure-Cluster `bin/cluster-serve` binary (`--llvm -O2`, zero runtime dependencies) against **`python3 -m http.server`**, Node.js **`serve`**, C/C++ **`mongoose` / `httplib`**, Rust **`miniserve`**, and Go **`caddy`**.

---

## 1. Speed & Wake-up Benchmark (including Combined Total)

| Task | `cluster-serve` (Fresh) | `cluster-serve` (Keep-Alive) | `python3 -m http.server` | Speedup |
| --- | --- | --- | --- | --- |
| **Wake-up / Cold-Start Overhead (5 runs)** | **0.42 ms min / 0.50 ms avg** | **0.42 ms min / 0.50 ms avg** | 81.84 ms min / 86.20 ms avg | **172× faster wake-up** |
| **300 HTTP GETs (`/index.html`)** | **53.7 ms (5,589 req/s)** | **40.3 ms (7,443 req/s)** | 407.7 ms (736 req/s) | **7.59× – 10.12× faster** |
| **OVERALL COMBINED TOTAL (wake + 300 GETs)** | **54.2 ms** | **40.8 ms** | **493.9 ms** | **9.11× – 12.11× faster overall** |

---

## 2. Direct Feature & Footprint Comparison

| Feature / Metric | `cluster-serve` v2.0 (Cluster) | `python3 -m http.server` | `miniserve` (Rust) | `caddy file-server` (Go) | `serve` (Node.js) |
| --- | --- | --- | --- | --- | --- |
| **Binary / Runtime Size** | **139 KB** (Linux) / **237 KB** (`.exe`) | 40+ MB (`python3`) | ~5–10 MB | ~40 MB | 80+ MB (`node` + `npm`) |
| **External Dependencies** | **0** | `python3` | None | None | Node.js + npm |
| **Concurrency Model** | **Non-blocking `epoll` (128 slots)** | ThreadingHTTPServer | Async (`actix`/`tokio`) | Goroutines | Event loop |
| **HTTP/1.1 Keep-Alive** | **Yes** (`--no-keepalive` opt) | HTTP/1.0 close default | Yes | Yes | Yes |
| **64 KB Chunked Streaming** | **Yes** (constant RAM) | Buffered | Yes | Yes | Yes |
| **Byte-Range (`206` / `416`)** | **Yes** (`Accept-Ranges: bytes`) | No | Yes | Yes | Yes |
| **`ETag` & `304 Not Modified`** | **Yes** (`If-None-Match`) | `Last-Modified` only | Yes | Yes | Yes |
| **Pre-compressed `--gzip`** | **Yes** (`.gz` negotiation) | No | Precompressed opt | Yes (`zstd`/`gzip`) | No |
| **HTTP Basic Auth (`--auth`)** | **Yes** (`user:pass`) | No | Yes | Yes | No |
| **File Upload (`--upload`)** | **Yes** (`PUT`/`POST` + Web UI) | No | Yes (`--upload-files`) | No | No |
| **CGI/1.1 (`--cgi`)** | **Yes** (`cgi-bin/`, `.py`, `.sh`) | Yes (`--cgi`) | No | No | No |
| **Clean URLs & SPA (`--spa`)** | **Yes** | No | SPA fallback | Manual | Yes |
| **Security Headers (`--secure`)** | **Yes** (`nosniff`, `SAMEORIGIN`) | No | Manual | Manual | No |
| **Windows `.exe` & macOS `.o`** | **Yes** (`237 KB .exe` + `darwin-arm64`) | Cross-platform | Cross-platform | Cross-platform | Cross-platform |
