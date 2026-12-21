// cluster-serve v2.0.0 - Zero-Dependency Pure-Cluster Concurrent HTTP/1.1 Server

import std.fs
import std.strbuf
import std.sysutil
import src.mime
import src.cgi
import src.http_srv

fn default_serve_options() -> ServeOptions:
    return ServeOptions(
        root_dir: ".", host: "127.0.0.1", port: 8080, spa: 0, cors: 0,
        dir_list: 1, cache_sec: 0, max_reqs: 0, json_log: 0, quiet: 0,
        gzip_static: 0, auth: "", upload: 0, cgi: 0, secure_headers: 0,
        keep_alive: 1, show_help: 0, show_version: 0, err: ""
    )

fn print_usage():
    println("cluster-serve v2.0.0 - Pure-Cluster Concurrent HTTP/1.1, Range, ETag & Dev Server")
    println("")
    println("Usage:")
    println("  cluster-serve [dir] [options]")
    println("")
    println("Options:")
    println("  -p, --port <N>       Port to listen on (default: 8080)")
    println("  --host <addr>        Display host label (default: 127.0.0.1)")
    println("  --spa                Serve index.html fallback for SPA routes")
    println("  --cors               Enable Access-Control-Allow-Origin: *")
    println("  --gzip               Serve pre-compressed <file>.gz when client accepts gzip")
    println("  --auth <user:pass>   Require HTTP Basic Auth on all routes")
    println("  --upload             Enable PUT/POST file uploads & browser upload bar")
    println("  --cgi                Enable CGI/1.1 execution for cgi-bin/ & .cgi/.py/.sh")
    println("  --secure             Add nosniff, SAMEORIGIN & Referrer-Policy headers")
    println("  --no-keepalive       Disable HTTP/1.1 Keep-Alive (use Connection: close)")
    println("  --no-index           Disable directory listing when index.html is absent")
    println("  --cache <sec>        Set Cache-Control max-age=<sec> (default: 0)")
    println("  --max-reqs <N>       Stop cleanly after serving N requests")
    println("  --json               Emit structured JSON request logs")
    println("  --quiet              Suppress startup banner and request logs")
    println("  --help, --version    Show help or version")

fn parse_int_srv(s: string) -> int:
    mut v := 0
    p := str_cstr(s)
    mut i := 0
    while i < len(s):
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c >= 48 and c <= 57:
            v = v * 10 + (c - 48)
        i += 1
    return v

fn parse_cli_options() -> ServeOptions:
    mut opt := default_serve_options()
    argc := sys_argc()
    pos := vector[string]()
    mut i := 0
    while i < argc:
        a := sys_arg(i)
        if a == "--help" or a == "-h":
            opt.show_help = 1
            return opt
        elif a == "--version" or a == "-v":
            opt.show_version = 1
            return opt
        elif a == "-p" or a == "--port":
            i += 1
            if i >= argc:
                opt.err = "missing value for --port"
                return opt
            opt.port = parse_int_srv(sys_arg(i))
        elif a == "--host":
            i += 1
            if i >= argc:
                opt.err = "missing value for --host"
                return opt
            opt.host = sys_arg(i)
        elif a == "--spa":
            opt.spa = 1
        elif a == "--cors":
            opt.cors = 1
        elif a == "--gzip":
            opt.gzip_static = 1
        elif a == "--auth":
            i += 1
            if i >= argc:
                opt.err = "missing value for --auth"
                return opt
            opt.auth = sys_arg(i)
        elif a == "--upload":
            opt.upload = 1
        elif a == "--cgi":
            opt.cgi = 1
        elif a == "--secure":
            opt.secure_headers = 1
        elif a == "--no-keepalive":
            opt.keep_alive = 0
        elif a == "--no-index":
            opt.dir_list = 0
        elif a == "--cache":
            i += 1
            if i >= argc:
                opt.err = "missing value for --cache"
                return opt
            opt.cache_sec = parse_int_srv(sys_arg(i))
        elif a == "--max-reqs":
            i += 1
            if i >= argc:
                opt.err = "missing value for --max-reqs"
                return opt
            opt.max_reqs = parse_int_srv(sys_arg(i))
        elif a == "--json":
            opt.json_log = 1
        elif a == "--quiet":
            opt.quiet = 1
        else:
            pos.push(a)
        i += 1

    if pos.len() > 0:
        opt.root_dir = pos[0]
    return opt

fn main() -> int:
    opt := parse_cli_options()
    if opt.show_help != 0:
        print_usage()
        return 0
    if opt.show_version != 0:
        println("cluster-serve 2.0.0 (pure Cluster)")
        return 0
    if opt.err != "":
        println("Error: " + opt.err)
        return 1
    return run_http_server(opt)
