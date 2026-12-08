"""Harici bağımlılık gerektirmeyen saf Python QR Kod (ISO/IEC 18004 Byte modu -> SVG) üreteci."""
from __future__ import annotations

import html

# Versiyon 1..6 (21x21 .. 41x41) EC Level L toplam veri kod sözcüğü kapasiteleri ve sabitleri
_VERSION_SPECS: dict[int, tuple[int, int, list[int]]] = {
    # version: (size, data_codewords_L, ec_codewords_per_block, alignment_coords)
    # Burada 1..6 sürümlerinin tümünde EC Level L tek bloktur.
    1: (19, 7, []),
    2: (34, 10, [6, 18]),
    3: (55, 15, [6, 22]),
    4: (80, 20, [6, 26]),
    5: (108, 26, [6, 30]),
    6: (136, 18, [6, 34]),  # V6: 2 blok x (68 data + 18 EC) -> özel ele alınır
}

_FORMAT_INFOS_L = [
    0x77C4,  # mask 0
    0x72F3,  # mask 1
    0x7DAA,  # mask 2
    0x789D,  # mask 3
    0x662F,  # mask 4
    0x6318,  # mask 5
    0x6C41,  # mask 6
    0x6976,  # mask 7
]


def _gf_init() -> tuple[list[int], list[int]]:
    exp = [0] * 512
    log = [0] * 256
    x = 1
    for i in range(255):
        exp[i] = x
        log[x] = i
        x <<= 1
        if x & 0x100:
            x ^= 0x11D
    for i in range(255, 512):
        exp[i] = exp[i - 255]
    return exp, log


_GF_EXP, _GF_LOG = _gf_init()


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _rs_generator(degree: int) -> list[int]:
    poly = [1]
    for i in range(degree):
        root = _GF_EXP[i]
        nxt = [0] * (len(poly) + 1)
        for j, coeff in enumerate(poly):
            nxt[j] ^= coeff
            nxt[j + 1] ^= _gf_mul(coeff, root)
        poly = nxt
    return poly


def _rs_encode(data: list[int], ec_len: int) -> list[int]:
    gen = _rs_generator(ec_len)
    res = list(data) + [0] * ec_len
    for i in range(len(data)):
        factor = res[i]
        if factor != 0:
            for j in range(1, len(gen)):
                res[i + j] ^= _gf_mul(gen[j], factor)
    return res[len(data) :]


def _encode_bytes(text: str) -> tuple[int, list[int]]:
    raw = text.encode("utf-8")
    n = len(raw)
    for ver in range(1, 7):
        total_data_cw, ec_cw, _ = _VERSION_SPECS[ver]
        # 4 bit mod (0100) + 8 bit uzunluk + 8*n veri + en fazla 4 bit sonlandırıcı
        max_bytes = total_data_cw - 2
        if n <= max_bytes:
            bits: list[int] = []

            def push(val: int, width: int) -> None:
                for shift in range(width - 1, -1, -1):
                    bits.append((val >> shift) & 1)

            push(0b0100, 4)
            push(n, 8)
            for b in raw:
                push(b, 8)
            # Sonlandırıcı ve byte hizalama
            cap_bits = total_data_cw * 8
            term = min(4, cap_bits - len(bits))
            push(0, term)
            while len(bits) % 8 != 0:
                bits.append(0)
            cw: list[int] = []
            for i in range(0, len(bits), 8):
                byte_val = 0
                for bit in bits[i : i + 8]:
                    byte_val = (byte_val << 1) | bit
                cw.append(byte_val)
            pad_bytes = (0xEC, 0x11)
            idx = 0
            while len(cw) < total_data_cw:
                cw.append(pad_bytes[idx % 2])
                idx += 1
            if ver == 6:
                b1 = cw[:68]
                b2 = cw[68:136]
                ec1 = _rs_encode(b1, ec_cw)
                ec2 = _rs_encode(b2, ec_cw)
                interleaved = []
                for i in range(68):
                    interleaved.append(b1[i])
                    interleaved.append(b2[i])
                for i in range(ec_cw):
                    interleaved.append(ec1[i])
                    interleaved.append(ec2[i])
                return ver, interleaved
            ec = _rs_encode(cw, ec_cw)
            return ver, cw + ec
    raise ValueError("QR içerik uzunluğu maksimum sınırı (134 bayt) aşıyor.")


def _place_finder(grid: list[list[int | None]], locked: list[list[bool]], r0: int, c0: int) -> None:
    size = len(grid)
    for dr in range(-1, 8):
        for dc in range(-1, 8):
            r, c = r0 + dr, c0 + dc
            if not (0 <= r < size and 0 <= c < size):
                continue
            if 0 <= dr <= 6 and 0 <= dc <= 6:
                is_dark = (
                    dr in (0, 6)
                    or dc in (0, 6)
                    or (2 <= dr <= 4 and 2 <= dc <= 4)
                )
                grid[r][c] = 1 if is_dark else 0
            else:
                grid[r][c] = 0
            locked[r][c] = True


def _place_alignment(grid: list[list[int | None]], locked: list[list[bool]], cr: int, cc: int) -> None:
    for dr in range(-2, 3):
        for dc in range(-2, 3):
            r, c = cr + dr, cc + dc
            if locked[r][c]:
                return
    for dr in range(-2, 3):
        for dc in range(-2, 3):
            r, c = cr + dr, cc + dc
            is_dark = max(abs(dr), abs(dc)) in (0, 2)
            grid[r][c] = 1 if is_dark else 0
            locked[r][c] = True


def _build_base_matrix(version: int) -> tuple[list[list[int | None]], list[list[bool]]]:
    size = version * 4 + 17
    grid: list[list[int | None]] = [[None] * size for _ in range(size)]
    locked: list[list[bool]] = [[False] * size for _ in range(size)]

    _place_finder(grid, locked, 0, 0)
    _place_finder(grid, locked, 0, size - 7)
    _place_finder(grid, locked, size - 7, 0)

    coords = _VERSION_SPECS[version][2]
    for r in coords:
        for c in coords:
            _place_alignment(grid, locked, r, c)

    # Zamanlama desenleri
    for i in range(8, size - 8):
        val = 1 if (i % 2 == 0) else 0
        if not locked[6][i]:
            grid[6][i] = val
            locked[6][i] = True
        if not locked[i][6]:
            grid[i][6] = val
            locked[i][6] = True

    # Karanlık modül + format bilgisi yer tutucuları
    grid[4 * version + 9][8] = 1
    locked[4 * version + 9][8] = True
    for i in range(9):
        if i != 6:
            locked[8][i] = True
            locked[i][8] = True
    for i in range(8):
        locked[8][size - 1 - i] = True
        locked[size - 1 - i][8] = True

    return grid, locked


def _fill_data(grid: list[list[int | None]], locked: list[list[bool]], codewords: list[int]) -> list[list[int]]:
    size = len(grid)
    bits: list[int] = []
    for cw in codewords:
        for shift in range(7, -1, -1):
            bits.append((cw >> shift) & 1)
    # V2-V6 için kalan 7 bit (remainder bits)
    while len(bits) < size * size:
        bits.append(0)

    out = [[0 if v is None else v for v in row] for row in grid]
    bit_idx = 0
    col = size - 1
    upward = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(size - 1, -1, -1) if upward else range(size)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if not locked[r][c]:
                    out[r][c] = bits[bit_idx] if bit_idx < len(bits) else 0
                    bit_idx += 1
        upward = not upward
        col -= 2
    return out


def _mask_cond(mask_id: int, r: int, c: int) -> bool:
    if mask_id == 0:
        return (r + c) % 2 == 0
    if mask_id == 1:
        return r % 2 == 0
    if mask_id == 2:
        return c % 3 == 0
    if mask_id == 3:
        return (r + c) % 3 == 0
    if mask_id == 4:
        return ((r // 2) + (c // 3)) % 2 == 0
    if mask_id == 5:
        return ((r * c) % 2) + ((r * c) % 3) == 0
    if mask_id == 6:
        return (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
    return (((r + c) % 2) + ((r * c) % 3)) % 2 == 0


def _apply_format(mat: list[list[int]], mask_id: int) -> None:
    size = len(mat)
    fmt = _FORMAT_INFOS_L[mask_id]
    for i in range(15):
        bit = (fmt >> (14 - i)) & 1
        if i < 6:
            mat[8][i] = bit
        elif i < 8:
            mat[8][i + 1] = bit
        elif i == 8:
            mat[7][8] = bit
        else:
            mat[14 - i][8] = bit

        if i < 7:
            mat[size - 1 - i][8] = bit
        else:
            mat[8][size - 15 + i] = bit


def _penalty(mat: list[list[int]]) -> int:
    size = len(mat)
    score = 0
    # Kural 1: aynı renkte 5+ ardışık hücre
    for r in range(size):
        run = 1
        for c in range(1, size):
            if mat[r][c] == mat[r][c - 1]:
                run += 1
                if run == 5:
                    score += 3
                elif run > 5:
                    score += 1
            else:
                run = 1
    for c in range(size):
        run = 1
        for r in range(1, size):
            if mat[r][c] == mat[r - 1][c]:
                run += 1
                if run == 5:
                    score += 3
                elif run > 5:
                    score += 1
            else:
                run = 1
    # Kural 2: 2x2 aynı renk blok
    for r in range(size - 1):
        for c in range(size - 1):
            v = mat[r][c]
            if v == mat[r][c + 1] == mat[r + 1][c] == mat[r + 1][c + 1]:
                score += 3
    # Kural 3: 1:1:3:1:1 desenleri
    pat1 = (1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0)
    pat2 = (0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1)
    for r in range(size):
        row = mat[r]
        for c in range(size - 10):
            seg = tuple(row[c : c + 11])
            if seg == pat1 or seg == pat2:
                score += 40
    for c in range(size):
        col_vals = [mat[r][c] for r in range(size)]
        for r in range(size - 10):
            seg = tuple(col_vals[r : r + 11])
            if seg == pat1 or seg == pat2:
                score += 40
    # Kural 4: koyu modül oranı
    dark = sum(sum(row) for row in mat)
    pct = (dark * 100) / (size * size)
    score += int(abs(pct - 50) // 5) * 10
    return score


def build_qr_matrix(text: str) -> list[list[int]]:
    version, codewords = _encode_bytes(text)
    grid, locked = _build_base_matrix(version)
    data_mat = _fill_data(grid, locked, codewords)
    size = len(data_mat)

    best_mat: list[list[int]] | None = None
    best_score = 10**9
    for mask_id in (0, 1, 3, 4, 5, 6, 7):
        cand = [
            [
                (data_mat[r][c] ^ (1 if (not locked[r][c] and _mask_cond(mask_id, r, c)) else 0))
                for c in range(size)
            ]
            for r in range(size)
        ]
        _apply_format(cand, mask_id)
        sc = _penalty(cand)
        if sc < best_score:
            best_score = sc
            best_mat = cand
    assert best_mat is not None
    return best_mat


def build_qr_svg(text: str, module_px: int = 8, margin: int = 4) -> str:
    """Verilen metin/URL için taranabilir beyaz zeminli SVG QR kod üretir."""
    mat = build_qr_matrix(text)
    n = len(mat)
    full = n + margin * 2
    rects: list[str] = []
    for r, row in enumerate(mat):
        for c, val in enumerate(row):
            if val:
                rects.append(f'<rect x="{c + margin}" y="{r + margin}" width="1" height="1"/>')
    px_size = full * module_px
    safe_title = html.escape(text)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {full} {full}" '
        f'width="{px_size}" height="{px_size}" shape-rendering="crispEdges">'
        f"<title>{safe_title}</title>"
        f'<rect width="{full}" height="{full}" fill="#ffffff"/>'
        f'<g fill="#0b1019">{"".join(rects)}</g>'
        f"</svg>"
    )
