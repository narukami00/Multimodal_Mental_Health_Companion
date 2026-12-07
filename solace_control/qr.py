"""Zero-dependency pure-Python QR Code (ISO/IEC 18004) SVG encoder.

Supports byte mode with Error Correction Level M, Versions 1 through 10
(up to 213 UTF-8 bytes — plenty for Tailscale HTTPS URLs and pairing links).
"""
from __future__ import annotations

from typing import List, Tuple

# (version, total_codewords, ec_codewords_per_block, group1_blocks, group1_data, group2_blocks, group2_data)
# Error Correction Level M tables from ISO/IEC 18004 Table 9.
_EC_M_TABLE: List[Tuple[int, int, int, int, int, int, int]] = [
    (1, 26, 10, 1, 16, 0, 0),
    (2, 44, 16, 1, 28, 0, 0),
    (3, 70, 26, 1, 44, 0, 0),
    (4, 100, 18, 2, 32, 0, 0),
    (5, 134, 24, 2, 43, 0, 0),
    (6, 172, 16, 4, 27, 0, 0),
    (7, 196, 18, 4, 31, 0, 0),
    (8, 242, 22, 2, 38, 2, 39),
    (9, 292, 22, 3, 36, 2, 37),
    (10, 346, 26, 4, 43, 1, 44),
]

_ALIGNMENT_POSITIONS = {
    1: [],
    2: [6, 18],
    3: [6, 22],
    4: [6, 26],
    5: [6, 30],
    6: [6, 34],
    7: [6, 22, 38],
    8: [6, 24, 42],
    9: [6, 26, 46],
    10: [6, 28, 50],
}

# Precomputed Version information bits (versions 7..10) per ISO/IEC 18004 Annex D.
_VERSION_BITS = {
    7: 0x07C94,
    8: 0x085BC,
    9: 0x09A99,
    10: 0x0A4D3,
}

# GF(256) log/exp tables with primitive polynomial 0x11D.
_GF_EXP = [0] * 512
_GF_LOG = [0] * 256
_x = 1
for _i in range(255):
    _GF_EXP[_i] = _x
    _GF_LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _GF_EXP[_i] = _GF_EXP[_i - 255]


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _rs_generator(degree: int) -> List[int]:
    poly = [1]
    for i in range(degree):
        root = _GF_EXP[i]
        nxt = [0] * (len(poly) + 1)
        for j, coeff in enumerate(poly):
            nxt[j] ^= coeff
            nxt[j + 1] ^= _gf_mul(coeff, root)
        poly = nxt
    return poly


def _rs_remainder(data: List[int], ec_len: int) -> List[int]:
    gen = _rs_generator(ec_len)
    rem = list(data) + [0] * ec_len
    for i in range(len(data)):
        factor = rem[i]
        if factor != 0:
            for j in range(len(gen)):
                rem[i + j] ^= _gf_mul(gen[j], factor)
    return rem[len(data):]


def _format_bits(mask: int) -> int:
    # EC level M = 00 (2 bits), mask = 3 bits.
    data = (0b00 << 3) | (mask & 0b111)
    rem = data << 10
    for shift in range(4, -1, -1):
        if rem & (1 << (shift + 10)):
            rem ^= 0x537 << shift
    return ((data << 10) | rem) ^ 0x5412


def _select_version(payload_len: int) -> Tuple[int, int, int, int, int, int, int]:
    for row in _EC_M_TABLE:
        ver, _total, _ec, g1_b, g1_d, g2_b, g2_d = row
        capacity_bytes = g1_b * g1_d + g2_b * g2_d
        # Mode (4 bits) + char count (8 bits for v1..9, 16 bits for v10)
        header_bits = 4 + (8 if ver <= 9 else 16)
        if header_bits + payload_len * 8 <= capacity_bytes * 8:
            return row
    raise ValueError(f"QR payload too long ({payload_len} bytes; max 213 bytes)")


def _encode_codewords(payload: bytes, spec: Tuple[int, int, int, int, int, int, int]) -> List[int]:
    ver, _total, ec_len, g1_b, g1_d, g2_b, g2_d = spec
    data_cap = g1_b * g1_d + g2_b * g2_d

    bits: List[int] = []

    def push(val: int, width: int) -> None:
        for shift in range(width - 1, -1, -1):
            bits.append((val >> shift) & 1)

    # Byte mode = 0100
    push(0b0100, 4)
    push(len(payload), 8 if ver <= 9 else 16)
    for b in payload:
        push(b, 8)

    # Terminator up to 4 zero bits
    rem_bits = data_cap * 8 - len(bits)
    push(0, min(4, rem_bits))
    # Byte-align
    if len(bits) % 8:
        push(0, 8 - (len(bits) % 8))

    codewords: List[int] = []
    for i in range(0, len(bits), 8):
        byte = 0
        for b in bits[i : i + 8]:
            byte = (byte << 1) | b
        codewords.append(byte)

    pad_cycle = (0xEC, 0x11)
    idx = 0
    while len(codewords) < data_cap:
        codewords.append(pad_cycle[idx % 2])
        idx += 1

    # Split into blocks and compute RS ECC
    blocks: List[List[int]] = []
    ec_blocks: List[List[int]] = []
    offset = 0
    for count, size in ((g1_b, g1_d), (g2_b, g2_d)):
        for _ in range(count):
            blk = codewords[offset : offset + size]
            offset += size
            blocks.append(blk)
            ec_blocks.append(_rs_remainder(blk, ec_len))

    # Interleave data codewords, then EC codewords
    interleaved: List[int] = []
    max_data = max(len(b) for b in blocks)
    for i in range(max_data):
        for blk in blocks:
            if i < len(blk):
                interleaved.append(blk[i])
    for i in range(ec_len):
        for ec in ec_blocks:
            interleaved.append(ec[i])
    return interleaved


def _place_finder(modules: List[List[int]], is_func: List[List[bool]], r0: int, c0: int) -> None:
    size = len(modules)
    for dr in range(-1, 8):
        for dc in range(-1, 8):
            r, c = r0 + dr, c0 + dc
            if 0 <= r < size and 0 <= c < size:
                dist = max(abs(dr - 3), abs(dc - 3))
                dark = dist in (0, 1, 3) and 0 <= dr <= 6 and 0 <= dc <= 6
                modules[r][c] = 1 if dark else 0
                is_func[r][c] = True


def _place_alignment(modules: List[List[int]], is_func: List[List[bool]], r0: int, c0: int) -> None:
    for dr in range(-2, 3):
        for dc in range(-2, 3):
            dist = max(abs(dr), abs(dc))
            modules[r0 + dr][c0 + dc] = 1 if dist in (0, 2) else 0
            is_func[r0 + dr][c0 + dc] = True


def _build_base_matrix(ver: int) -> Tuple[List[List[int]], List[List[bool]]]:
    size = 17 + 4 * ver
    modules = [[0] * size for _ in range(size)]
    is_func = [[False] * size for _ in range(size)]

    _place_finder(modules, is_func, 0, 0)
    _place_finder(modules, is_func, 0, size - 7)
    _place_finder(modules, is_func, size - 7, 0)

    # Timing patterns
    for i in range(8, size - 8):
        bit = 1 if i % 2 == 0 else 0
        modules[6][i] = bit
        is_func[6][i] = True
        modules[i][6] = bit
        is_func[i][6] = True

    # Alignment patterns
    pos = _ALIGNMENT_POSITIONS[ver]
    for r in pos:
        for c in pos:
            if is_func[r][c]:
                continue
            _place_alignment(modules, is_func, r, c)

    # Reserve format info strips + dark module
    for i in range(9):
        if i != 6:
            is_func[8][i] = True
            is_func[i][8] = True
    for i in range(8):
        is_func[8][size - 1 - i] = True
        is_func[size - 1 - i][8] = True
    modules[size - 8][8] = 1
    is_func[size - 8][8] = True

    # Version info for v >= 7
    if ver >= 7:
        vbits = _VERSION_BITS[ver]
        for i in range(18):
            bit = (vbits >> i) & 1
            r, c = i // 3, size - 11 + (i % 3)
            modules[r][c] = bit
            is_func[r][c] = True
            modules[c][r] = bit
            is_func[c][r] = True

    return modules, is_func


def _write_format(modules: List[List[int]], mask: int) -> None:
    size = len(modules)
    bits = _format_bits(mask)
    for i in range(6):
        modules[8][i] = (bits >> (14 - i)) & 1
    modules[8][7] = (bits >> 8) & 1
    modules[8][8] = (bits >> 7) & 1
    modules[7][8] = (bits >> 6) & 1
    for i in range(6):
        modules[5 - i][8] = (bits >> (5 - i)) & 1

    for i in range(8):
        modules[8][size - 1 - i] = (bits >> i) & 1
    for i in range(7):
        modules[size - 7 + i][8] = (bits >> (14 - i)) & 1


def _mask_cond(mask: int, r: int, c: int) -> bool:
    if mask == 0:
        return (r + c) % 2 == 0
    if mask == 1:
        return r % 2 == 0
    if mask == 2:
        return c % 3 == 0
    if mask == 3:
        return (r + c) % 3 == 0
    if mask == 4:
        return ((r // 2) + (c // 3)) % 2 == 0
    if mask == 5:
        return ((r * c) % 2) + ((r * c) % 3) == 0
    if mask == 6:
        return (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
    return (((r + c) % 2) + ((r * c) % 3)) % 2 == 0


def _penalty(modules: List[List[int]]) -> int:
    size = len(modules)
    score = 0
    # Rule 1: adjacent runs >= 5
    for line in modules:
        run_val, run_len = line[0], 1
        for val in line[1:]:
            if val == run_val:
                run_len += 1
            else:
                if run_len >= 5:
                    score += run_len - 2
                run_val, run_len = val, 1
        if run_len >= 5:
            score += run_len - 2
    for c in range(size):
        run_val, run_len = modules[0][c], 1
        for r in range(1, size):
            val = modules[r][c]
            if val == run_val:
                run_len += 1
            else:
                if run_len >= 5:
                    score += run_len - 2
                run_val, run_len = val, 1
        if run_len >= 5:
            score += run_len - 2
    # Rule 2: 2x2 blocks
    for r in range(size - 1):
        for c in range(size - 1):
            v = modules[r][c]
            if v == modules[r][c + 1] == modules[r + 1][c] == modules[r + 1][c + 1]:
                score += 3
    # Rule 4: dark ratio balance
    dark = sum(sum(row) for row in modules)
    pct = dark * 100 // (size * size)
    score += (abs(pct - 50) // 5) * 10
    return score


def encode_qr_matrix(text: str) -> List[List[int]]:
    """Encode a UTF-8 string into a square 0/1 QR code matrix."""
    payload = text.encode("utf-8")
    spec = _select_version(len(payload))
    ver = spec[0]
    codewords = _encode_codewords(payload, spec)
    base, is_func = _build_base_matrix(ver)
    size = len(base)

    # Place data bits in upward/downward 2-column zig-zag
    bit_idx = 0
    total_bits = len(codewords) * 8
    up = True
    col = size - 1
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(size - 1, -1, -1) if up else range(size)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if not is_func[r][c]:
                    bit = 0
                    if bit_idx < total_bits:
                        bit = (codewords[bit_idx >> 3] >> (7 - (bit_idx & 7))) & 1
                        bit_idx += 1
                    base[r][c] = bit
        up = not up
        col -= 2

    best_matrix = None
    best_score = 10**9
    for mask in range(8):
        cand = [row[:] for row in base]
        for r in range(size):
            for c in range(size):
                if not is_func[r][c] and _mask_cond(mask, r, c):
                    cand[r][c] ^= 1
        _write_format(cand, mask)
        sc = _penalty(cand)
        if sc < best_score:
            best_score = sc
            best_matrix = cand
    assert best_matrix is not None
    return best_matrix


def qr_svg(text: str, *, fg: str = "#3A3125", bg: str = "#FFFDF8", quiet: int = 3) -> str:
    """Render a crisp, rounded-corner Solace-styled QR code SVG."""
    matrix = encode_qr_matrix(text)
    n = len(matrix)
    dim = n + quiet * 2
    rects: List[str] = []
    for r, row in enumerate(matrix):
        for c, val in enumerate(row):
            if val:
                rects.append(f'<rect x="{c + quiet}" y="{r + quiet}" width="1" height="1" rx="0.18"/>')
    body = "".join(rects)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {dim} {dim}" '
        f'shape-rendering="crispEdges" role="img" aria-label="Solace pairing QR code">'
        f'<rect width="{dim}" height="{dim}" fill="{bg}" rx="1.5"/>'
        f'<g fill="{fg}">{body}</g>'
        f'</svg>'
    )
