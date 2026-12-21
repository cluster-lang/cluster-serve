// Pure-Cluster CGI/1.1 script runner for cluster-serve (--cgi)
import std.fs
import std.strbuf
import std.sysutil
import src.mime

struct CgiResult:
    ok: int
    status: int
    status_text: string
    ctype: string
    extra_headers: string
    body: string

fn cgi_shell_quote(s: string) -> string:
    mut sb := strbuf_new(len(s) + 8)
    strbuf_push_char(&sb, 39)
    p := str_cstr(s)
    n := len(s)
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 39:
            strbuf_push(&sb, "'\\''")
        else:
            strbuf_push_char(&sb, c)
        i += 1
    strbuf_push_char(&sb, 39)
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

fn cgi_is_target(rel_clean: string, fs_path: string) -> int:
    if path_exists(fs_path) == 0 or dir_exists(fs_path) != 0:
        return 0
    if srv_starts_with(rel_clean, "cgi-bin/") != 0:
        return 1
    ext := srv_ext_lower(fs_path)
    if ext == ".cgi" or ext == ".py" or ext == ".sh" or ext == ".pl":
        return 1
    return 0

fn cgi_find_header_end(raw: string) -> int:
    p := str_cstr(raw)
    n := len(raw)
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 13 and i + 3 < n:
            if (ptr_read_u8(ptr_add(p, i + 1)) & 255) == 10 and (ptr_read_u8(ptr_add(p, i + 2)) & 255) == 13 and (ptr_read_u8(ptr_add(p, i + 3)) & 255) == 10:
                return i
        if c == 10 and i + 1 < n:
            if (ptr_read_u8(ptr_add(p, i + 1)) & 255) == 10:
                return i
        i += 1
    return -1

fn cgi_parse_int_prefix(s: string) -> int:
    p := str_cstr(s)
    n := len(s)
    mut v := 0
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c >= 48 and c <= 57:
            v = v * 10 + (c - 48)
        else:
            break
        i += 1
    return v

fn cgi_run(fs_path: string, method: string, script_name: string, query: string, ctype_in: string, body: string, port: int, seq: int) -> CgiResult:
    ext := srv_ext_lower(fs_path)
    mut runner := cgi_shell_quote(fs_path)
    if ext == ".py":
        runner = "python3 " + runner
    elif ext == ".sh":
        runner = "sh " + runner
    elif ext == ".pl":
        runner = "perl " + runner

    mut cmd := "GATEWAY_INTERFACE='CGI/1.1' SERVER_PROTOCOL='HTTP/1.1' SERVER_SOFTWARE='cluster-serve/2.0' "
    cmd = cmd + "REQUEST_METHOD=" + cgi_shell_quote(method) + " "
    cmd = cmd + "SCRIPT_NAME=" + cgi_shell_quote("/" + script_name) + " "
    cmd = cmd + "QUERY_STRING=" + cgi_shell_quote(query) + " "
    cmd = cmd + "SERVER_PORT=" + cgi_shell_quote(str(port)) + " "
    cmd = cmd + "CONTENT_LENGTH=" + cgi_shell_quote(str(len(body))) + " "
    if ctype_in != "":
        cmd = cmd + "CONTENT_TYPE=" + cgi_shell_quote(ctype_in) + " "
    cmd = cmd + runner

    mut tmp_in := ""
    if len(body) > 0:
        tmp_in = "/tmp/cluster_cgi_" + str(port) + "_" + str(seq) + ".in"
        _w := write_text(tmp_in, body)
        cmd = cmd + " < " + cgi_shell_quote(tmp_in)

    raw := sys_exec_capture(cmd + " 2>&1")
    if tmp_in != "":
        _u := sys_posix_unlink(tmp_in)

    hend := cgi_find_header_end(raw)
    if hend < 0:
        return CgiResult(ok: 1, status: 200, status_text: "OK", ctype: "text/plain; charset=utf-8", extra_headers: "", body: raw)

    p := str_cstr(raw)
    n := len(raw)
    mut body_off := hend + 2
    if (ptr_read_u8(ptr_add(p, hend)) & 255) == 13:
        body_off = hend + 4

    mut hdr_sb := strbuf_new(hend + 1)
    if hend > 0: strbuf_push_bytes(&hdr_sb, p, hend)
    hdr_block := strbuf_finish(&hdr_sb)
    strbuf_free(&hdr_sb)

    mut body_sb := strbuf_new(n - body_off + 1)
    if body_off < n: strbuf_push_bytes(&body_sb, ptr_add(p, body_off), n - body_off)
    out_body := strbuf_finish(&body_sb)
    strbuf_free(&body_sb)

    mut status := 200
    mut status_text := "OK"
    mut out_ctype := "text/html; charset=utf-8"
    mut extra_sb := strbuf_new(256)

    hp := str_cstr(hdr_block)
    hn := len(hdr_block)
    mut ls := 0
    mut i := 0
    while i <= hn:
        c := if i < hn: (ptr_read_u8(ptr_add(hp, i)) & 255) else: 10
        if c == 10:
            mut le := i
            if le > ls and (ptr_read_u8(ptr_add(hp, le - 1)) & 255) == 13:
                le -= 1
            if le > ls:
                mut line_sb := strbuf_new(le - ls + 1)
                strbuf_push_bytes(&line_sb, ptr_add(hp, ls), le - ls)
                line := strbuf_finish(&line_sb)
                strbuf_free(&line_sb)
                ll := srv_lower(line)
                if srv_starts_with(ll, "content-type:") != 0:
                    mut v_sb := strbuf_new(len(line))
                    if len(line) > 13: strbuf_push_bytes(&v_sb, ptr_add(str_cstr(line), 13), len(line) - 13)
                    out_ctype = srv_trim(strbuf_finish(&v_sb))
                    strbuf_free(&v_sb)
                elif srv_starts_with(ll, "status:") != 0:
                    mut v_sb := strbuf_new(len(line))
                    if len(line) > 7: strbuf_push_bytes(&v_sb, ptr_add(str_cstr(line), 7), len(line) - 7)
                    st_str := srv_trim(strbuf_finish(&v_sb))
                    strbuf_free(&v_sb)
                    parsed := cgi_parse_int_prefix(st_str)
                    if parsed >= 100 and parsed < 600:
                        status = parsed
                        status_text = "CGI"
                else:
                    strbuf_push(&extra_sb, line + "\r\n")
            ls = i + 1
        i += 1

    extra := strbuf_finish(&extra_sb)
    strbuf_free(&extra_sb)
    return CgiResult(ok: 1, status: status, status_text: status_text, ctype: out_ctype, extra_headers: extra, body: out_body)
