// MIME type lookup, URL decoding, and path-traversal-safe path resolver for cluster-serve
import std.fs
import std.strbuf

fn srv_lower(s: string) -> string:
    n := len(s)
    p := str_cstr(s)
    mut sb := strbuf_new(n + 1)
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c >= 65 and c <= 90:
            strbuf_push_char(&sb, c + 32)
        else:
            strbuf_push_char(&sb, c)
        i += 1
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

fn srv_trim(s: string) -> string:
    n := len(s)
    p := str_cstr(s)
    mut a := 0
    while a < n:
        c := ptr_read_u8(ptr_add(p, a)) & 255
        if c != 32 and c != 9 and c != 10 and c != 13: break
        a += 1
    mut b := n - 1
    while b >= a:
        c := ptr_read_u8(ptr_add(p, b)) & 255
        if c != 32 and c != 9 and c != 10 and c != 13: break
        b -= 1
    if b < a: return ""
    mut sb := strbuf_new(b - a + 2)
    strbuf_push_bytes(&sb, ptr_add(p, a), b - a + 1)
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

fn srv_hex_val(c: int) -> int:
    if c >= 48 and c <= 57: return c - 48
    if c >= 65 and c <= 70: return c - 55
    if c >= 97 and c <= 102: return c - 87
    return -1

fn srv_url_decode(s: string) -> string:
    n := len(s)
    p := str_cstr(s)
    mut sb := strbuf_new(n + 1)
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 37 and i + 2 < n:
            h1 := srv_hex_val(ptr_read_u8(ptr_add(p, i + 1)) & 255)
            h2 := srv_hex_val(ptr_read_u8(ptr_add(p, i + 2)) & 255)
            if h1 >= 0 and h2 >= 0:
                strbuf_push_char(&sb, (h1 << 4) | h2)
                i += 3
                continue
        strbuf_push_char(&sb, c)
        i += 1
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

fn srv_join(a: string, b: string) -> string:
    if a == "" or a == ".": return b
    if b == "": return a
    if (ptr_read_u8(ptr_add(str_cstr(a), len(a) - 1)) & 255) == 47:
        return a + b
    return a + "/" + b

fn srv_ext_lower(path: string) -> string:
    n := len(path)
    p := str_cstr(path)
    mut i := n - 1
    while i >= 0:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 46:
            mut sb := strbuf_new(n - i + 1)
            strbuf_push_bytes(&sb, ptr_add(p, i), n - i)
            res := srv_lower(strbuf_finish(&sb))
            strbuf_free(&sb)
            return res
        if c == 47: break
        i -= 1
    return ""

fn srv_mime_type(path: string) -> string:
    ext := srv_ext_lower(path)
    if ext == ".html" or ext == ".htm": return "text/html; charset=utf-8"
    if ext == ".css": return "text/css; charset=utf-8"
    if ext == ".js" or ext == ".mjs": return "application/javascript; charset=utf-8"
    if ext == ".json": return "application/json; charset=utf-8"
    if ext == ".xml": return "application/xml; charset=utf-8"
    if ext == ".svg": return "image/svg+xml"
    if ext == ".png": return "image/png"
    if ext == ".jpg" or ext == ".jpeg": return "image/jpeg"
    if ext == ".webp": return "image/webp"
    if ext == ".gif": return "image/gif"
    if ext == ".ico": return "image/x-icon"
    if ext == ".woff2": return "font/woff2"
    if ext == ".woff": return "font/woff"
    if ext == ".ttf": return "font/ttf"
    if ext == ".pdf": return "application/pdf"
    if ext == ".txt" or ext == ".md" or ext == ".cld" or ext == ".cl": return "text/plain; charset=utf-8"
    if ext == ".csv": return "text/csv; charset=utf-8"
    if ext == ".wasm": return "application/wasm"
    if ext == ".mp4": return "video/mp4"
    if ext == ".webm": return "video/webm"
    if ext == ".mp3": return "audio/mpeg"
    if ext == ".wav": return "audio/wav"
    if ext == ".ogg": return "audio/ogg"
    if ext == ".avif": return "image/avif"
    if ext == ".map": return "application/json"
    if ext == ".webmanifest": return "application/manifest+json"
    if ext == ".yaml" or ext == ".yml": return "text/yaml; charset=utf-8"
    if ext == ".toml": return "text/plain; charset=utf-8"
    return "application/octet-stream"

fn srv_starts_with(s: string, pref: string) -> int:
    ls := len(s)
    lp := len(pref)
    if lp > ls: return 0
    if lp == 0: return 1
    ps := str_cstr(s)
    pp := str_cstr(pref)
    mut i := 0
    while i < lp:
        if (ptr_read_u8(ptr_add(ps, i)) & 255) != (ptr_read_u8(ptr_add(pp, i)) & 255):
            return 0
        i += 1
    return 1

fn srv_ends_with(s: string, suf: string) -> int:
    ls := len(s)
    lf := len(suf)
    if lf > ls: return 0
    if lf == 0: return 1
    ps := str_cstr(s)
    pf := str_cstr(suf)
    off := ls - lf
    mut i := 0
    while i < lf:
        if (ptr_read_u8(ptr_add(ps, off + i)) & 255) != (ptr_read_u8(ptr_add(pf, i)) & 255):
            return 0
        i += 1
    return 1

fn srv_header_has_token(hdr_val: string, token: string) -> int:
    lh := srv_lower(hdr_val)
    lt := srv_lower(token)
    nh := len(lh)
    nt := len(lt)
    if nt == 0 or nh < nt: return 0
    ph := str_cstr(lh)
    pt := str_cstr(lt)
    mut i := 0
    while i <= nh - nt:
        mut ok := 1
        mut j := 0
        while j < nt:
            if (ptr_read_u8(ptr_add(ph, i + j)) & 255) != (ptr_read_u8(ptr_add(pt, j)) & 255):
                ok = 0
                break
            j += 1
        if ok != 0: return 1
        i += 1
    return 0

fn srv_base64_encode(s: string) -> string:
    alpha := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    ap := str_cstr(alpha)
    p := str_cstr(s)
    n := len(s)
    mut sb := strbuf_new(((n + 2) / 3) * 4 + 4)
    mut i := 0
    while i < n:
        b0 := ptr_read_u8(ptr_add(p, i)) & 255
        b1 := if i + 1 < n: (ptr_read_u8(ptr_add(p, i + 1)) & 255) else: 0
        b2 := if i + 2 < n: (ptr_read_u8(ptr_add(p, i + 2)) & 255) else: 0
        triple := (b0 << 16) | (b1 << 8) | b2
        strbuf_push_char(&sb, ptr_read_u8(ptr_add(ap, (triple >> 18) & 63)) & 255)
        strbuf_push_char(&sb, ptr_read_u8(ptr_add(ap, (triple >> 12) & 63)) & 255)
        if i + 1 < n:
            strbuf_push_char(&sb, ptr_read_u8(ptr_add(ap, (triple >> 6) & 63)) & 255)
        else:
            strbuf_push_char(&sb, 61)
        if i + 2 < n:
            strbuf_push_char(&sb, ptr_read_u8(ptr_add(ap, triple & 63)) & 255)
        else:
            strbuf_push_char(&sb, 61)
        i += 3
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

fn srv_human_size(sz: int) -> string:
    if sz < 1024: return str(sz) + " B"
    if sz < 1048576:
        whole := sz / 1024
        frac := ((sz % 1024) * 10) / 1024
        return str(whole) + "." + str(frac) + " KB"
    if sz < 1073741824:
        whole := sz / 1048576
        frac := ((sz % 1048576) * 10) / 1048576
        return str(whole) + "." + str(frac) + " MB"
    whole := sz / 1073741824
    frac := ((sz % 1073741824) * 10) / 1073741824
    return str(whole) + "." + str(frac) + " GB"

struct RangeSpec:
    has_range: int   // 1 if Range header present
    valid: int       // 1 if satisfiable, 0 if 416
    start: int
    end: int

fn srv_parse_range(range_hdr: string, total: int) -> RangeSpec:
    if range_hdr == "":
        return RangeSpec(has_range: 0, valid: 1, start: 0, end: total - 1)
    lr := srv_lower(srv_trim(range_hdr))
    if srv_starts_with(lr, "bytes=") == 0 or total <= 0:
        return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
    // Slice after "bytes=" (6 chars), take first range if comma-separated
    p := str_cstr(lr)
    n := len(lr)
    mut dash := -1
    mut comma := n
    mut i := 6
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 44:
            comma = i
            break
        if c == 45 and dash < 0:
            dash = i
        i += 1
    if dash < 0:
        return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
    // Parse left (6..dash) and right (dash+1..comma)
    mut has_s := 0
    mut s_val := 0
    i = 6
    while i < dash:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c >= 48 and c <= 57:
            has_s = 1
            s_val = s_val * 10 + (c - 48)
        elif c != 32:
            return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
        i += 1
    mut has_e := 0
    mut e_val := 0
    i = dash + 1
    while i < comma:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c >= 48 and c <= 57:
            has_e = 1
            e_val = e_val * 10 + (c - 48)
        elif c != 32:
            return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
        i += 1
    if has_s == 0 and has_e == 0:
        return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
    if has_s == 0:
        // Suffix range: bytes=-N
        if e_val <= 0:
            return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
        mut st := total - e_val
        if st < 0: st = 0
        return RangeSpec(has_range: 1, valid: 1, start: st, end: total - 1)
    if s_val >= total:
        return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
    mut en := if has_e != 0: e_val else: (total - 1)
    if en >= total: en = total - 1
    if en < s_val:
        return RangeSpec(has_range: 1, valid: 0, start: 0, end: 0)
    return RangeSpec(has_range: 1, valid: 1, start: s_val, end: en)

fn srv_extract_query(raw_target: string) -> string:
    p := str_cstr(raw_target)
    n := len(raw_target)
    mut q := -1
    mut f := n
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 63 and q < 0:
            q = i
        elif c == 35:
            f = i
            break
        i += 1
    if q < 0 or q + 1 >= f: return ""
    mut sb := strbuf_new(f - q)
    strbuf_push_bytes(&sb, ptr_add(p, q + 1), f - q - 1)
    res := strbuf_finish(&sb)
    strbuf_free(&sb)
    return res

struct SafePathRes:
    ok: int         // 1 = ok, 0 = traversal blocked (403)
    rel_clean: string

fn srv_sanitize_url_path(raw_target: string) -> SafePathRes:
    // Strip ?query and #fragment
    p := str_cstr(raw_target)
    n := len(raw_target)
    mut end_i := n
    mut i := 0
    while i < n:
        c := ptr_read_u8(ptr_add(p, i)) & 255
        if c == 63 or c == 35:
            end_i = i
            break
        i += 1
    mut psb := strbuf_new(end_i + 1)
    if end_i > 0: strbuf_push_bytes(&psb, p, end_i)
    dec := srv_url_decode(strbuf_finish(&psb))
    strbuf_free(&psb)

    // Split segments and block any ".." or null byte
    dp := str_cstr(dec)
    dn := len(dec)
    segs := vector[string]()
    mut start := 0
    i = 0
    while i <= dn:
        c := if i < dn: (ptr_read_u8(ptr_add(dp, i)) & 255) else: 47
        if c == 0:
            return SafePathRes(ok: 0, rel_clean: "")
        if c == 47 or c == 92:
            if i > start:
                mut ssb := strbuf_new(i - start + 1)
                strbuf_push_bytes(&ssb, ptr_add(dp, start), i - start)
                seg := strbuf_finish(&ssb)
                strbuf_free(&ssb)
                if seg == "..":
                    return SafePathRes(ok: 0, rel_clean: "")
                if seg != ".":
                    segs.push(seg)
            start = i + 1
        i += 1

    mut out := strbuf_new(dn + 2)
    mut k := 0
    while k < segs.len():
        if k > 0: strbuf_push_char(&out, 47)
        strbuf_push(&out, segs[k])
        k += 1
    res := strbuf_finish(&out)
    strbuf_free(&out)
    return SafePathRes(ok: 1, rel_clean: res)
