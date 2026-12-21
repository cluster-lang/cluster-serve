// Pure-Cluster concurrent epoll HTTP/1.1 server: Keep-Alive, 64KB Range streaming, ETag, gzip, Auth, Upload, CGI
import std.fs
import std.net
import std.strbuf
import std.sysutil
import src.mime
import src.cgi

struct ServeOptions:
    root_dir: string
    host: string
    port: int
    spa: int
    cors: int
    dir_list: int
    cache_sec: int
    max_reqs: int
    json_log: int
    quiet: int
    gzip_static: int
    auth: string
    upload: int
    cgi: int
    secure_headers: int
    keep_alive: int
    show_help: int
    show_version: int
    err: string

struct ParsedReq:
    ok: int
    complete: int
    method: string
    target: string
    version: string
    keep_alive: int
    range_hdr: string
    if_none_match: string
    accept_enc: string
    auth_hdr: string
    ctype_hdr: string
    content_len: int
    body: string
    total_consumed: int

struct PreparedResp:
    status: int
    bytes_sent: int
    keep_alive: int
    out_str: string
    file_fd: i32
    file_rem: int

fn srv_find_crlfcrlf(s: string) -> int:
    p := str_cstr(s)
    n := len(s)
    mut i := 0
    while i + 3 < n:
        if (ptr_read_u8(ptr_add(p, i)) & 255) == 13:
            if (ptr_read_u8(ptr_add(p, i + 1)) & 255) == 10 and (ptr_read_u8(ptr_add(p, i + 2)) & 255) == 13 and (ptr_read_u8(ptr_add(p, i + 3)) & 255) == 10:
                return i
        i += 1
    return -1

fn srv_parse_decimal(s: string) -> int:
    p := str_cstr(s)
    n := len(s)
    mut v := 0
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c >= 48 and c <= 57:
            v = v * 10 + (c - 48)
        elif c != 32:
            break
        i += 1
    return v

fn srv_parse_http_req(raw: string, opt_ka: int) -> ParsedReq:
    hend := srv_find_crlfcrlf(raw)
    if hend < 0:
        return ParsedReq(ok: 1, complete: 0, method: "", target: "", version: "HTTP/1.1", keep_alive: opt_ka, range_hdr: "", if_none_match: "", accept_enc: "", auth_hdr: "", ctype_hdr: "", content_len: 0, body: "", total_consumed: 0)

    p := str_cstr(raw)
    n := len(raw)

    mut i := 0
    mut msb := strbuf_new(16)
    while i < hend:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 32 or c == 13 or c == 10: break
        strbuf_push_char(&msb, c)
        i += 1
    method := strbuf_finish(&msb)
    strbuf_free(&msb)

    while i < hend and (ptr_read_u8(ptr_add(p, i)) & 255) == 32: i += 1
    mut tsb := strbuf_new(128)
    while i < hend:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 32 or c == 13 or c == 10: break
        strbuf_push_char(&tsb, c)
        i += 1
    target := strbuf_finish(&tsb)
    strbuf_free(&tsb)

    while i < hend and (ptr_read_u8(ptr_add(p, i)) & 255) == 32: i += 1
    mut vsb := strbuf_new(16)
    while i < hend:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 13 or c == 10: break
        strbuf_push_char(&vsb, c)
        i += 1
    version := strbuf_finish(&vsb)
    strbuf_free(&vsb)

    if method == "" or target == "":
        return ParsedReq(ok: 0, complete: 1, method: "", target: "", version: "", keep_alive: 0, range_hdr: "", if_none_match: "", accept_enc: "", auth_hdr: "", ctype_hdr: "", content_len: 0, body: "", total_consumed: hend + 4)

    while i < hend and (ptr_read_u8(ptr_add(p, i)) & 255) != 10: i += 1
    if i < hend: i += 1

    mut ka := if opt_ka != 0: (if version == "HTTP/1.0": 0 else: 1) else: 0
    mut range_hdr := ""
    mut inm := ""
    mut accept_enc := ""
    mut auth_hdr := ""
    mut ctype_hdr := ""
    mut clen := 0

    while i < hend:
        mut le := i
        while le < hend and (ptr_read_u8(ptr_add(p, le)) & 255) != 10:
            le += 1
        mut line_end := le
        if line_end > i and (ptr_read_u8(ptr_add(p, line_end - 1)) & 255) == 13:
            line_end -= 1
        if line_end > i:
            mut colon := -1
            mut k := i
            while k < line_end:
                if (ptr_read_u8(ptr_add(p, k)) & 255) == 58:
                    colon = k
                    break
                k += 1
            if colon > i:
                mut nsb := strbuf_new(colon - i + 1)
                strbuf_push_bytes(&nsb, ptr_add(p, i), colon - i)
                hname := srv_lower(strbuf_finish(&nsb))
                strbuf_free(&nsb)

                mut vs := strbuf_new(line_end - colon + 1)
                if line_end > colon + 1:
                    strbuf_push_bytes(&vs, ptr_add(p, colon + 1), line_end - colon - 1)
                hval := srv_trim(strbuf_finish(&vs))
                strbuf_free(&vs)

                if hname == "connection":
                    if opt_ka != 0:
                        if srv_header_has_token(hval, "close") != 0:
                            ka = 0
                        elif srv_header_has_token(hval, "keep-alive") != 0:
                            ka = 1
                elif hname == "range":
                    range_hdr = hval
                elif hname == "if-none-match":
                    inm = hval
                elif hname == "accept-encoding":
                    accept_enc = hval
                elif hname == "authorization":
                    auth_hdr = hval
                elif hname == "content-type":
                    ctype_hdr = hval
                elif hname == "content-length":
                    clen = srv_parse_decimal(hval)
        i = le + 1

    body_start := hend + 4
    if n < body_start + clen:
        return ParsedReq(ok: 1, complete: 0, method: method, target: target, version: version, keep_alive: ka, range_hdr: range_hdr, if_none_match: inm, accept_enc: accept_enc, auth_hdr: auth_hdr, ctype_hdr: ctype_hdr, content_len: clen, body: "", total_consumed: 0)

    mut body := ""
    if clen > 0:
        mut bsb := strbuf_new(clen + 1)
        strbuf_push_bytes(&bsb, ptr_add(p, body_start), clen)
        body = strbuf_finish(&bsb)
        strbuf_free(&bsb)

    return ParsedReq(ok: 1, complete: 1, method: method, target: target, version: version, keep_alive: ka, range_hdr: range_hdr, if_none_match: inm, accept_enc: accept_enc, auth_hdr: auth_hdr, ctype_hdr: ctype_hdr, content_len: clen, body: body, total_consumed: body_start + clen)

fn srv_build_headers(status: int, status_text: string, ctype: string, body_len: int, ka: int, extra: string, opt: ServeOptions) -> string:
    mut hdr := strbuf_new(512)
    strbuf_push(&hdr, "HTTP/1.1 " + str(status) + " " + status_text + "\r\n")
    strbuf_push(&hdr, "Server: cluster-serve/2.0\r\n")
    if ctype != "":
        strbuf_push(&hdr, "Content-Type: " + ctype + "\r\n")
    strbuf_push(&hdr, "Content-Length: " + str(body_len) + "\r\n")
    if opt.cors != 0:
        strbuf_push(&hdr, "Access-Control-Allow-Origin: *\r\n")
        strbuf_push(&hdr, "Access-Control-Allow-Methods: GET, HEAD, POST, PUT, OPTIONS\r\n")
        strbuf_push(&hdr, "Access-Control-Allow-Headers: Content-Type, Authorization, Range\r\n")
    if opt.secure_headers != 0:
        strbuf_push(&hdr, "X-Content-Type-Options: nosniff\r\n")
        strbuf_push(&hdr, "X-Frame-Options: SAMEORIGIN\r\n")
        strbuf_push(&hdr, "Referrer-Policy: no-referrer\r\n")
    if opt.cache_sec > 0:
        strbuf_push(&hdr, "Cache-Control: public, max-age=" + str(opt.cache_sec) + "\r\n")
    else:
        strbuf_push(&hdr, "Cache-Control: no-cache\r\n")
    if extra != "":
        strbuf_push(&hdr, extra)
    if ka != 0:
        strbuf_push(&hdr, "Connection: keep-alive\r\n\r\n")
    else:
        strbuf_push(&hdr, "Connection: close\r\n\r\n")
    res := strbuf_finish(&hdr)
    strbuf_free(&hdr)
    return res

fn srv_render_dir_html(dir_path: string, url_path: string, opt: ServeOptions) -> string:
    entries := list_dir(dir_path)
    sorted := vector[string]()
    mut i := 0
    while i < entries.len():
        if entries[i] != "." and entries[i] != "..":
            sorted.push(entries[i])
        i += 1
    mut a := 1
    while a < sorted.len():
        key := sorted[a]
        mut b := a - 1
        while b >= 0 and sorted[b] > key:
            sorted[b + 1] = sorted[b]
            b -= 1
        sorted[b + 1] = key
        a += 1

    mut sb := strbuf_new(2048)
    disp := if url_path == "": "/" else: ("/" + url_path)
    strbuf_push(&sb, "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>Index of " + disp + "</title>")
    strbuf_push(&sb, "<style>body{font-family:system-ui,sans-serif;max-width:820px;margin:2rem auto;padding:0 1rem;color:#111}table{width:100%;border-collapse:collapse}td,th{padding:.4rem .6rem;border-bottom:1px solid #e5e7eb;text-align:left}a{color:#2563eb;text-decoration:none}a:hover{text-decoration:underline}.sz{color:#6b7280;text-align:right;font-variant-numeric:tabular-nums}.up{margin:1rem 0;padding:.75rem;background:#f9fafb;border:1px solid #e5e7eb;border-radius:6px}</style></head><body>")
    strbuf_push(&sb, "<h1>Index of " + disp + "</h1>")
    if opt.upload != 0:
        strbuf_push(&sb, "<div class=\"up\"><strong>Upload file (PUT):</strong> <input id=\"uf\" type=\"file\"> <button onclick=\"const f=document.getElementById('uf').files[0];if(!f)return;fetch(location.pathname.replace(/\\/?$/,'/')+encodeURIComponent(f.name),{method:'PUT',body:f}).then(()=>location.reload())\">Upload</button></div>")
    strbuf_push(&sb, "<table><thead><tr><th>Name</th><th class=\"sz\">Size</th></tr></thead><tbody>")
    if url_path != "":
        strbuf_push(&sb, "<tr><td><a href=\"../\">../</a></td><td class=\"sz\">-</td></tr>")
    mut k := 0
    while k < sorted.len():
        name := sorted[k]
        full := srv_join(dir_path, name)
        is_d := dir_exists(full)
        suf := if is_d != 0: "/" else: ""
        href := if url_path == "": ("/" + name + suf) else: ("/" + url_path + "/" + name + suf)
        mut sz_str := "-"
        if is_d == 0:
            rfd := sys_posix_open_ro(full)
            if rfd >= 0:
                fsz := sys_posix_lseek(rfd, 0, 2)
                _c := sys_posix_close(rfd)
                if fsz >= 0: sz_str = srv_human_size(fsz)
        strbuf_push(&sb, "<tr><td><a href=\"" + href + "\">" + name + suf + "</a></td><td class=\"sz\">" + sz_str + "</td></tr>")
        k += 1
    strbuf_push(&sb, "</tbody></table><hr><small>cluster-serve 2.0.0</small></body></html>\n")
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

fn srv_log_req(method: string, target: string, status: int, bytes_sent: int, elapsed_ms: int, opt: ServeOptions):
    if opt.quiet != 0: return
    if opt.json_log != 0:
        println("{\"method\":\"" + method + "\",\"path\":\"" + target + "\",\"status\":" + str(status) + ",\"bytes\":" + str(bytes_sent) + ",\"ms\":" + str(elapsed_ms) + "}")
    else:
        println(method + " " + target + " -> " + str(status) + " (" + str(bytes_sent) + " B, " + str(elapsed_ms) + " ms)")

fn srv_prepare_file_response(file_path: string, mime_override: string, extra_hdr: string, pr: ParsedReq, is_head: int, opt: ServeOptions) -> PreparedResp:
    rfd := sys_posix_open_ro(file_path)
    if rfd < 0:
        msg := "404 Not Found\n"
        out := srv_build_headers(404, "Not Found", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + (if is_head != 0: "" else: msg)
        return PreparedResp(status: 404, bytes_sent: len(msg), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    total := sys_posix_lseek(rfd, 0, 2)
    mtime := file_mtime_ns(file_path)
    etag := "W/\"" + str(total) + "-" + str(mtime) + "\""

    if pr.if_none_match != "" and pr.if_none_match == etag:
        _c := sys_posix_close(rfd)
        out := srv_build_headers(304, "Not Modified", "", 0, pr.keep_alive, "ETag: " + etag + "\r\n", opt)
        return PreparedResp(status: 304, bytes_sent: 0, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    rng := srv_parse_range(pr.range_hdr, total)
    if rng.has_range != 0 and rng.valid == 0:
        _c := sys_posix_close(rfd)
        out := srv_build_headers(416, "Range Not Satisfiable", "text/plain; charset=utf-8", 0, pr.keep_alive, "Content-Range: bytes */" + str(total) + "\r\nAccept-Ranges: bytes\r\n", opt)
        return PreparedResp(status: 416, bytes_sent: 0, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    mut start_off := 0
    mut send_len := total
    mut status := 200
    mut status_text := "OK"
    mut ex := extra_hdr + "ETag: " + etag + "\r\nAccept-Ranges: bytes\r\n"

    if rng.has_range != 0 and rng.valid != 0:
        start_off = rng.start
        send_len = rng.end - rng.start + 1
        status = 206
        status_text = "Partial Content"
        ex = ex + "Content-Range: bytes " + str(rng.start) + "-" + str(rng.end) + "/" + str(total) + "\r\n"

    mime := if mime_override != "": mime_override else: srv_mime_type(file_path)
    out := srv_build_headers(status, status_text, mime, send_len, pr.keep_alive, ex, opt)
    bsent := if is_head != 0: 0 else: send_len

    if is_head != 0 or send_len <= 0:
        _c := sys_posix_close(rfd)
        return PreparedResp(status: status, bytes_sent: bsent, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    _sk := sys_posix_lseek(rfd, start_off, 0)
    return PreparedResp(status: status, bytes_sent: bsent, keep_alive: pr.keep_alive, out_str: out, file_fd: rfd, file_rem: send_len)

fn srv_handle_parsed_req(pr: ParsedReq, opt: ServeOptions, req_seq: int) -> PreparedResp:
    if opt.auth != "" and pr.method != "OPTIONS":
        expected := "Basic " + srv_base64_encode(opt.auth)
        if pr.auth_hdr != expected:
            msg := "401 Unauthorized\n"
            out := srv_build_headers(401, "Unauthorized", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "WWW-Authenticate: Basic realm=\"cluster-serve\"\r\n", opt) + msg
            return PreparedResp(status: 401, bytes_sent: len(msg), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    if pr.method == "OPTIONS":
        out := srv_build_headers(204, "No Content", "text/plain", 0, pr.keep_alive, "", opt)
        return PreparedResp(status: 204, bytes_sent: 0, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    sp := srv_sanitize_url_path(pr.target)
    if sp.ok == 0:
        msg := "403 Forbidden\n"
        out := srv_build_headers(403, "Forbidden", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + msg
        return PreparedResp(status: 403, bytes_sent: len(msg), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    fs_path := if sp.rel_clean == "": opt.root_dir else: srv_join(opt.root_dir, sp.rel_clean)

    if (pr.method == "PUT" or pr.method == "POST") and opt.upload != 0 and (opt.cgi == 0 or cgi_is_target(sp.rel_clean, fs_path) == 0):
        if sp.rel_clean == "" or dir_exists(fs_path) != 0:
            msg := "400 Bad Request: specify a file path for upload\n"
            out := srv_build_headers(400, "Bad Request", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + msg
            return PreparedResp(status: 400, bytes_sent: len(msg), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)
        mut last_sl := -1
        fp := str_cstr(fs_path)
        mut k := 0
        while k < len(fs_path):
            if (ptr_read_u8(ptr_add(fp, k)) & 255) == 47: last_sl = k
            k += 1
        if last_sl > 0:
            mut psb := strbuf_new(last_sl + 1)
            strbuf_push_bytes(&psb, fp, last_sl)
            _md := ensure_dir(strbuf_finish(&psb))
            strbuf_free(&psb)
        wfd := sys_posix_open_wo_trunc(fs_path)
        if wfd < 0:
            msg := "500 Internal Server Error\n"
            out := srv_build_headers(500, "Internal Server Error", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + msg
            return PreparedResp(status: 500, bytes_sent: len(msg), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)
        if len(pr.body) > 0:
            _wr := sys_posix_write(wfd, str_cstr(pr.body), len(pr.body))
        _cl := sys_posix_close(wfd)
        jres := "{\"ok\":true,\"path\":\"/" + sp.rel_clean + "\",\"bytes\":" + str(len(pr.body)) + "}\n"
        out := srv_build_headers(201, "Created", "application/json; charset=utf-8", len(jres), pr.keep_alive, "", opt) + jres
        return PreparedResp(status: 201, bytes_sent: len(jres), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    if opt.cgi != 0 and cgi_is_target(sp.rel_clean, fs_path) != 0:
        qry := srv_extract_query(pr.target)
        cres := cgi_run(fs_path, pr.method, sp.rel_clean, qry, pr.ctype_hdr, pr.body, opt.port, req_seq)
        is_h := if pr.method == "HEAD": 1 else: 0
        bsent := if is_h != 0: 0 else: len(cres.body)
        out := srv_build_headers(cres.status, cres.status_text, cres.ctype, len(cres.body), pr.keep_alive, cres.extra_headers, opt) + (if is_h != 0: "" else: cres.body)
        return PreparedResp(status: cres.status, bytes_sent: bsent, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    if pr.method != "GET" and pr.method != "HEAD":
        msg := "405 Method Not Allowed\n"
        out := srv_build_headers(405, "Method Not Allowed", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + msg
        return PreparedResp(status: 405, bytes_sent: len(msg), keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    is_head := if pr.method == "HEAD": 1 else: 0

    if path_exists(fs_path) != 0 and dir_exists(fs_path) == 0:
        if opt.gzip_static != 0 and pr.range_hdr == "" and srv_header_has_token(pr.accept_enc, "gzip") != 0 and path_exists(fs_path + ".gz") != 0:
            return srv_prepare_file_response(fs_path + ".gz", srv_mime_type(fs_path), "Content-Encoding: gzip\r\nVary: Accept-Encoding\r\n", pr, is_head, opt)
        return srv_prepare_file_response(fs_path, "", "", pr, is_head, opt)

    if dir_exists(fs_path) != 0:
        idx1 := srv_join(fs_path, "index.html")
        idx2 := srv_join(fs_path, "index.htm")
        if path_exists(idx1) != 0:
            return srv_prepare_file_response(idx1, "", "", pr, is_head, opt)
        if path_exists(idx2) != 0:
            return srv_prepare_file_response(idx2, "", "", pr, is_head, opt)
        if opt.dir_list != 0:
            html := srv_render_dir_html(fs_path, sp.rel_clean, opt)
            bsent := if is_head != 0: 0 else: len(html)
            out := srv_build_headers(200, "OK", "text/html; charset=utf-8", len(html), pr.keep_alive, "", opt) + (if is_head != 0: "" else: html)
            return PreparedResp(status: 200, bytes_sent: bsent, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)
        msg := "403 Forbidden\n"
        bsent := if is_head != 0: 0 else: len(msg)
        out := srv_build_headers(403, "Forbidden", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + (if is_head != 0: "" else: msg)
        return PreparedResp(status: 403, bytes_sent: bsent, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

    if path_exists(fs_path + ".html") != 0:
        return srv_prepare_file_response(fs_path + ".html", "", "", pr, is_head, opt)

    if opt.spa != 0 and path_exists(srv_join(opt.root_dir, "index.html")) != 0:
        return srv_prepare_file_response(srv_join(opt.root_dir, "index.html"), "", "", pr, is_head, opt)

    f404 := srv_join(opt.root_dir, "404.html")
    if path_exists(f404) != 0:
        r := srv_prepare_file_response(f404, "text/html; charset=utf-8", "", pr, is_head, opt)
        return PreparedResp(status: 404, bytes_sent: r.bytes_sent, keep_alive: r.keep_alive, out_str: r.out_str, file_fd: r.file_fd, file_rem: r.file_rem)

    msg := "404 Not Found\n"
    bsent := if is_head != 0: 0 else: len(msg)
    out := srv_build_headers(404, "Not Found", "text/plain; charset=utf-8", len(msg), pr.keep_alive, "", opt) + (if is_head != 0: "" else: msg)
    return PreparedResp(status: 404, bytes_sent: bsent, keep_alive: pr.keep_alive, out_str: out, file_fd: -1, file_rem: 0)

fn run_http_server(opt: ServeOptions) -> int:
    if dir_exists(opt.root_dir) == 0:
        println("Error: directory not found: " + opt.root_dir)
        return 1

    lfd := tcp_listen(opt.port)
    if lfd < 0:
        println("Error: failed to bind port " + str(opt.port))
        return 1

    _nb := tcp_set_nonblocking(lfd)
    epfd := epoll_create()
    if epfd < 0:
        println("Error: failed to create epoll reactor")
        tcp_close(lfd)
        return 1
    _ea := epoll_add(epfd, lfd, 1)

    if opt.quiet == 0:
        println("cluster-serve v2.0.0 serving '" + opt.root_dir + "' at http://" + opt.host + ":" + str(opt.port) + " (epoll concurrent, keep-alive, Range)")
        println("READY")

    max_conns := 128
    s_fd := vector[int]()
    s_state := vector[int]()
    s_ka := vector[int]()
    s_out_off := vector[int]()
    s_file_fd := vector[int]()
    s_file_rem := vector[int]()
    s_status := vector[int]()
    s_bytes := vector[int]()
    s_t0 := vector[int]()
    s_last := vector[int]()
    s_req := vector[string]()
    s_out := vector[string]()
    s_meth := vector[string]()
    s_tgt := vector[string]()

    mut init_i := 0
    while init_i < max_conns:
        s_fd.push(-1)
        s_state.push(0)
        s_ka.push(1)
        s_out_off.push(0)
        s_file_fd.push(-1)
        s_file_rem.push(0)
        s_status.push(200)
        s_bytes.push(0)
        s_t0.push(0)
        s_last.push(0)
        s_req.push("")
        s_out.push("")
        s_meth.push("")
        s_tgt.push("")
        init_i += 1

    stream_buf := mem_alloc(65536)
    mut req_cnt := 0
    mut last_sweep := sys_mono_ms()

    while opt.max_reqs <= 0 or req_cnt < opt.max_reqs:
        while 1 == 1:
            cfd := tcp_accept(lfd)
            if cfd < 0: break
            _cnb := tcp_set_nonblocking(cfd)
            mut free_idx := -1
            mut s := 0
            while s < max_conns:
                if s_state[s] == 0:
                    free_idx = s
                    break
                s += 1
            if free_idx < 0:
                tcp_close(cfd)
            else:
                now := sys_mono_ms()
                s_fd[free_idx] = cfd
                s_state[free_idx] = 1
                s_req[free_idx] = ""
                s_ka[free_idx] = opt.keep_alive
                s_out[free_idx] = ""
                s_out_off[free_idx] = 0
                s_file_fd[free_idx] = -1
                s_file_rem[free_idx] = 0
                s_last[free_idx] = now
                _ca := epoll_add(epfd, cfd, 1)

        ready_fd := epoll_wait(epfd, 250)
        now_ms := sys_mono_ms()

        if ready_fd > 0 and ready_fd != lfd:
            mut idx := -1
            mut s := 0
            while s < max_conns:
                if s_state[s] != 0 and s_fd[s] == ready_fd:
                    idx = s
                    break
                s += 1
            if idx >= 0:
                s_last[idx] = now_ms
                if s_state[idx] == 1:
                    mut eof := 0
                    while 1 == 1:
                        chunk := tcp_read(s_fd[idx], 16384)
                        if len(chunk) > 0:
                            s_req[idx] = s_req[idx] + chunk
                            if len(chunk) < 16384: break
                        else:
                            if len(s_req[idx]) == 0:
                                eof = 1
                            break
                    if eof != 0:
                        if s_file_fd[idx] >= 0:
                            _cf := sys_posix_close(s_file_fd[idx])
                            s_file_fd[idx] = -1
                        _ed := epoll_del(epfd, s_fd[idx])
                        tcp_close(s_fd[idx])
                        s_fd[idx] = -1
                        s_state[idx] = 0
                        s_req[idx] = ""
                        s_out[idx] = ""
                    else:
                        while s_state[idx] == 1 and len(s_req[idx]) > 0:
                            pr := srv_parse_http_req(s_req[idx], opt.keep_alive)
                            if pr.ok == 0:
                                s_t0[idx] = now_ms
                                s_meth[idx] = "BAD"
                                s_tgt[idx] = "/"
                                s_ka[idx] = 0
                                s_status[idx] = 400
                                msg := "400 Bad Request\n"
                                s_bytes[idx] = len(msg)
                                s_out[idx] = srv_build_headers(400, "Bad Request", "text/plain; charset=utf-8", len(msg), 0, "", opt) + msg
                                s_out_off[idx] = 0
                                s_file_fd[idx] = -1
                                s_file_rem[idx] = 0
                                s_state[idx] = 2
                                s_req[idx] = ""
                            elif pr.complete == 0:
                                break
                            else:
                                rlen := len(s_req[idx])
                                if pr.total_consumed < rlen:
                                    s_req[idx] = str_from_parts(ptr_add(str_cstr(s_req[idx]), pr.total_consumed), rlen - pr.total_consumed)
                                else:
                                    s_req[idx] = ""
                                resp := srv_handle_parsed_req(pr, opt, req_cnt + 1)
                                s_t0[idx] = now_ms
                                s_meth[idx] = pr.method
                                s_tgt[idx] = pr.target
                                s_ka[idx] = resp.keep_alive
                                s_status[idx] = resp.status
                                s_bytes[idx] = resp.bytes_sent
                                s_out[idx] = resp.out_str
                                s_out_off[idx] = 0
                                s_file_fd[idx] = resp.file_fd
                                s_file_rem[idx] = resp.file_rem
                                s_state[idx] = 2

                            if s_state[idx] == 2:
                                mut write_done := 0
                                while 1 == 1:
                                    olen := len(s_out[idx])
                                    if s_out_off[idx] < olen:
                                        rem := olen - s_out_off[idx]
                                        slice := if s_out_off[idx] == 0: s_out[idx] else: str_from_parts(ptr_add(str_cstr(s_out[idx]), s_out_off[idx]), rem)
                                        nw := tcp_write(s_fd[idx], slice)
                                        if nw > 0:
                                            s_out_off[idx] = s_out_off[idx] + nw
                                            if s_out_off[idx] < olen:
                                                write_done = 0
                                                break
                                            s_out[idx] = ""
                                            s_out_off[idx] = 0
                                        else:
                                            write_done = 0
                                            break
                                    if s_file_fd[idx] >= 0 and s_file_rem[idx] > 0:
                                        to_read := if s_file_rem[idx] < 65536: s_file_rem[idx] else: 65536
                                        nr := sys_posix_read(s_file_fd[idx], stream_buf, to_read)
                                        if nr <= 0:
                                            _cf := sys_posix_close(s_file_fd[idx])
                                            s_file_fd[idx] = -1
                                            s_file_rem[idx] = 0
                                            write_done = 1
                                            break
                                        s_file_rem[idx] = s_file_rem[idx] - nr
                                        s_out[idx] = str_from_parts(stream_buf, nr)
                                        s_out_off[idx] = 0
                                        if s_file_rem[idx] <= 0:
                                            _cf := sys_posix_close(s_file_fd[idx])
                                            s_file_fd[idx] = -1
                                    else:
                                        write_done = 1
                                        break
                                if write_done == 1:
                                    srv_log_req(s_meth[idx], s_tgt[idx], s_status[idx], s_bytes[idx], sys_mono_ms() - s_t0[idx], opt)
                                    req_cnt += 1
                                    if (opt.max_reqs > 0 and req_cnt >= opt.max_reqs) or s_ka[idx] == 0:
                                        if s_file_fd[idx] >= 0:
                                            _cf := sys_posix_close(s_file_fd[idx])
                                            s_file_fd[idx] = -1
                                        _ed := epoll_del(epfd, s_fd[idx])
                                        tcp_close(s_fd[idx])
                                        s_fd[idx] = -1
                                        s_state[idx] = 0
                                        s_req[idx] = ""
                                        s_out[idx] = ""
                                        break
                                    else:
                                        s_state[idx] = 1
                                else:
                                    _ed := epoll_del(epfd, s_fd[idx])
                                    _ea2 := epoll_add(epfd, s_fd[idx], 4)
                                    break
                elif s_state[idx] == 2:
                    mut write_done := 0
                    while 1 == 1:
                        olen := len(s_out[idx])
                        if s_out_off[idx] < olen:
                            rem := olen - s_out_off[idx]
                            slice := if s_out_off[idx] == 0: s_out[idx] else: str_from_parts(ptr_add(str_cstr(s_out[idx]), s_out_off[idx]), rem)
                            nw := tcp_write(s_fd[idx], slice)
                            if nw > 0:
                                s_out_off[idx] = s_out_off[idx] + nw
                                if s_out_off[idx] < olen:
                                    write_done = 0
                                    break
                                s_out[idx] = ""
                                s_out_off[idx] = 0
                            else:
                                write_done = 0
                                break
                        if s_file_fd[idx] >= 0 and s_file_rem[idx] > 0:
                            to_read := if s_file_rem[idx] < 65536: s_file_rem[idx] else: 65536
                            nr := sys_posix_read(s_file_fd[idx], stream_buf, to_read)
                            if nr <= 0:
                                _cf := sys_posix_close(s_file_fd[idx])
                                s_file_fd[idx] = -1
                                s_file_rem[idx] = 0
                                write_done = 1
                                break
                            s_file_rem[idx] = s_file_rem[idx] - nr
                            s_out[idx] = str_from_parts(stream_buf, nr)
                            s_out_off[idx] = 0
                            if s_file_rem[idx] <= 0:
                                _cf := sys_posix_close(s_file_fd[idx])
                                s_file_fd[idx] = -1
                        else:
                            write_done = 1
                            break
                    if write_done == 1:
                        srv_log_req(s_meth[idx], s_tgt[idx], s_status[idx], s_bytes[idx], sys_mono_ms() - s_t0[idx], opt)
                        req_cnt += 1
                        if (opt.max_reqs > 0 and req_cnt >= opt.max_reqs) or s_ka[idx] == 0:
                            if s_file_fd[idx] >= 0:
                                _cf := sys_posix_close(s_file_fd[idx])
                                s_file_fd[idx] = -1
                            _ed := epoll_del(epfd, s_fd[idx])
                            tcp_close(s_fd[idx])
                            s_fd[idx] = -1
                            s_state[idx] = 0
                            s_req[idx] = ""
                            s_out[idx] = ""
                        else:
                            s_state[idx] = 1
                            _ed := epoll_del(epfd, s_fd[idx])
                            _ea2 := epoll_add(epfd, s_fd[idx], 1)

        if now_ms - last_sweep >= 1000:
            last_sweep = now_ms
            mut s := 0
            while s < max_conns:
                if s_state[s] == 1 and (now_ms - s_last[s]) > 15000:
                    if s_file_fd[s] >= 0:
                        _cf := sys_posix_close(s_file_fd[s])
                        s_file_fd[s] = -1
                    _ed := epoll_del(epfd, s_fd[s])
                    tcp_close(s_fd[s])
                    s_fd[s] = -1
                    s_state[s] = 0
                    s_req[s] = ""
                    s_out[s] = ""
                s += 1

    mut cl_i := 0
    while cl_i < max_conns:
        if s_state[cl_i] != 0:
            if s_file_fd[cl_i] >= 0:
                _cf := sys_posix_close(s_file_fd[cl_i])
            _ed := epoll_del(epfd, s_fd[cl_i])
            tcp_close(s_fd[cl_i])
        cl_i += 1
    mem_free(stream_buf)
    tcp_close(epfd)
    tcp_close(lfd)
    return 0
