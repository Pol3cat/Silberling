#include "AudioKern.h"
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static inline uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}
static inline int16_t le16(const uint8_t *p) { return (int16_t)(p[0] | p[1] << 8); }

// MARK: AccurateRip

#define AR_SKIP (5 * 588)

void sb_accuraterip(const uint8_t *pcm, uint64_t frames, int isFirst, int isLast,
                    uint32_t *v1, uint32_t *v2) {
    uint64_t from = isFirst ? AR_SKIP : 1;
    uint64_t to = frames;
    if (isLast) to = frames > AR_SKIP ? frames - AR_SKIP : 0;
    uint32_t a = 0, b = 0;
    for (uint64_t i = from; i <= to; i++) {
        uint64_t p = (uint64_t)le32(pcm + (i - 1) * 4) * (uint64_t)(uint32_t)i;
        a += (uint32_t)p;
        b += (uint32_t)p + (uint32_t)(p >> 32);
    }
    *v1 = a;
    *v2 = b;
}

void sb_accuraterip_scan(const uint8_t *pcm, uint64_t n, uint32_t range, uint32_t *out) {
    uint32_t crc = 0, sum = 0;
    for (uint64_t i = 0; i < n; i++) {
        uint32_t s = le32(pcm + i * 4);
        crc += s * (uint32_t)(i + 1);
        sum += s;
    }
    out[0] = crc;
    for (uint32_t o = 1; o <= 2 * range; o++) {
        uint32_t leaving = le32(pcm + (uint64_t)(o - 1) * 4);
        uint32_t entering = le32(pcm + (o - 1 + n) * 4);
        crc = crc - sum + entering * (uint32_t)n;
        sum = sum - leaving + entering;
        out[o] = crc;
    }
}

int sb_peak(const uint8_t *pcm, uint64_t frames) {
    int peak = 0;
    for (uint64_t i = 0; i < frames * 2; i++) {
        int v = le16(pcm + i * 2);
        if (v < 0) v = -v;
        if (v > peak) peak = v;
    }
    return peak;
}

// MARK: CRC32, SHA-1, MD5

uint32_t sb_crc32(const uint8_t *d, uint64_t n) {
    uint32_t t[256];
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
        t[i] = c;
    }
    uint32_t c = 0xFFFFFFFFu;
    for (uint64_t i = 0; i < n; i++) c = t[(c ^ d[i]) & 255] ^ (c >> 8);
    return ~c;
}

static inline uint32_t rol(uint32_t x, int n) { return x << n | x >> (32 - n); }

typedef void (*blockfn)(uint32_t *h, const uint8_t *p);

static void run_blocks(uint32_t *h, const uint8_t *d, uint64_t n, int bigEndian, blockfn f) {
    uint64_t full = n / 64;
    for (uint64_t i = 0; i < full; i++) f(h, d + i * 64);
    uint8_t tail[128] = {0};
    size_t r = (size_t)(n % 64);
    memcpy(tail, d + full * 64, r);
    tail[r] = 0x80;
    size_t len = r < 56 ? 64 : 128;
    uint64_t bits = n * 8;
    for (int i = 0; i < 8; i++)
        tail[len - 8 + i] = (uint8_t)(bits >> (bigEndian ? 56 - 8 * i : 8 * i));
    f(h, tail);
    if (len == 128) f(h, tail + 64);
}

static void sha1_block(uint32_t *h, const uint8_t *p) {
    uint32_t w[80];
    for (int i = 0; i < 16; i++)
        w[i] = (uint32_t)p[i*4] << 24 | (uint32_t)p[i*4+1] << 16 | (uint32_t)p[i*4+2] << 8 | p[i*4+3];
    for (int i = 16; i < 80; i++) w[i] = rol(w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16], 1);
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
    for (int i = 0; i < 80; i++) {
        uint32_t f, k;
        if (i < 20)      { f = (b & c) | (~b & d);          k = 0x5A827999; }
        else if (i < 40) { f = b ^ c ^ d;                   k = 0x6ED9EBA1; }
        else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC; }
        else             { f = b ^ c ^ d;                   k = 0xCA62C1D6; }
        uint32_t t = rol(a, 5) + f + e + k + w[i];
        e = d; d = c; c = rol(b, 30); b = a; a = t;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
}

void sb_sha1(const uint8_t *d, uint64_t n, uint8_t out[20]) {
    uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    run_blocks(h, d, n, 1, sha1_block);
    for (int i = 0; i < 20; i++) out[i] = (uint8_t)(h[i / 4] >> (24 - 8 * (i % 4)));
}

static uint32_t md5_k[64];

static void md5_block(uint32_t *h, const uint8_t *p) {
    static const int s[4][4] = {{7,12,17,22},{5,9,14,20},{4,11,16,23},{6,10,15,21}};
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
    for (int i = 0; i < 64; i++) {
        uint32_t f; int g;
        if (i < 16)      { f = (b & c) | (~b & d); g = i; }
        else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) & 15; }
        else if (i < 48) { f = b ^ c ^ d;          g = (3 * i + 5) & 15; }
        else             { f = c ^ (b | ~d);       g = (7 * i) & 15; }
        uint32_t t = d;
        d = c; c = b;
        b = b + rol(a + f + md5_k[i] + le32(p + g * 4), s[i / 16][i & 3]);
        a = t;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d;
}

void sb_md5(const uint8_t *d, uint64_t n, uint8_t out[16]) {
    for (int i = 0; i < 64; i++) md5_k[i] = (uint32_t)floor(fabs(sin(i + 1.0)) * 4294967296.0);
    uint32_t h[4] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476};
    run_blocks(h, d, n, 0, md5_block);
    for (int i = 0; i < 16; i++) out[i] = (uint8_t)(h[i / 4] >> (8 * (i % 4)));
}

// MARK: FLAC

#define BS 4096
#define MAX_ORDER 8
#define QLP_PREC 14
#define MAX_PART 6

typedef struct { uint8_t *buf; size_t len, cap; uint64_t acc; int bits; int failed; } BitWriter;

static void bw_byte(BitWriter *w, uint8_t b) {
    if (w->len == w->cap) {
        size_t cap = w->cap ? w->cap * 2 : 65536;
        uint8_t *nb = realloc(w->buf, cap);
        if (!nb) { w->failed = 1; return; }
        w->buf = nb; w->cap = cap;
    }
    w->buf[w->len++] = b;
}
static void bw_put(BitWriter *w, uint32_t v, int n) {
    if (n == 0) return;
    if (n < 32) v &= (1u << n) - 1;
    w->acc = w->acc << n | v;
    w->bits += n;
    while (w->bits >= 8) { w->bits -= 8; bw_byte(w, (uint8_t)(w->acc >> w->bits)); }
}
static void bw_zeros(BitWriter *w, uint32_t n) {
    while (n >= 24) { bw_put(w, 0, 24); n -= 24; }
    bw_put(w, 0, (int)n);
}
static void bw_align(BitWriter *w) { if (w->bits) bw_put(w, 0, 8 - w->bits); }

static uint8_t crc8(const uint8_t *p, size_t n) {
    uint8_t c = 0;
    while (n--) { c ^= *p++; for (int k = 0; k < 8; k++) c = (uint8_t)(c & 0x80 ? c << 1 ^ 0x07 : c << 1); }
    return c;
}
static uint16_t crc16_t[256];
static void crc16_init(void) {
    for (int i = 0; i < 256; i++) {
        uint16_t c = (uint16_t)(i << 8);
        for (int k = 0; k < 8; k++) c = (uint16_t)(c & 0x8000 ? c << 1 ^ 0x8005 : c << 1);
        crc16_t[i] = c;
    }
}
static uint16_t crc16(const uint8_t *p, size_t n) {
    uint16_t c = 0;
    while (n--) c = (uint16_t)(c << 8 ^ crc16_t[(c >> 8 ^ *p++) & 255]);
    return c;
}

typedef struct {
    int type;               // 0 konstant, 1 unkomprimiert, 2 fester Prädiktor, 3 LPC
    int order, shift, partOrder;
    int32_t coef[MAX_ORDER];
    uint8_t rice[1 << MAX_PART];
    uint64_t bits;          // geschätzte Größe
    int32_t res[BS];        // Residuen ab Index order
} Sub;

static inline uint32_t zigzag(int32_t v) { return (uint32_t)v << 1 ^ (uint32_t)(v >> 31); }

/// Sucht die beste Rice-Aufteilung, liefert die Bitzahl.
static uint64_t rice_plan(const int32_t *res, int n, int order, int *partOrder, uint8_t *params) {
    int maxP = 0;
    while (maxP < MAX_PART && n % (1 << (maxP + 1)) == 0 && (n >> (maxP + 1)) > order) maxP++;
    uint64_t sums[1 << MAX_PART];
    int parts = 1 << maxP, size = n >> maxP;
    for (int p = 0; p < parts; p++) {
        uint64_t s = 0;
        for (int i = p ? p * size : order; i < (p + 1) * size; i++) s += zigzag(res[i]);
        sums[p] = s;
    }
    uint64_t best = UINT64_MAX;
    for (int po = maxP; po >= 0; po--) {
        int cnt = 1 << po;
        uint64_t total = 6;
        uint8_t ks[1 << MAX_PART];
        for (int p = 0; p < cnt; p++) {
            uint64_t m = (uint64_t)(n >> po) - (p ? 0 : (uint64_t)order);
            int k = 0;
            uint64_t bb = UINT64_MAX;
            for (int t = 0; t <= 14; t++) {
                uint64_t e = m * (uint64_t)(t + 1) + (sums[p] >> t);
                if (e < bb) { bb = e; k = t; }
            }
            ks[p] = (uint8_t)k;
            total += 4 + bb;
        }
        if (total < best) { best = total; *partOrder = po; memcpy(params, ks, (size_t)cnt); }
        for (int p = 0; p < cnt / 2; p++) sums[p] = sums[2 * p] + sums[2 * p + 1];
    }
    return best;
}

static void plan_sub(const int32_t *x, int n, int bps, const double *window, Sub *best, Sub *tmp) {
    int same = 1;
    for (int i = 1; i < n; i++) if (x[i] != x[0]) { same = 0; break; }
    if (same) { best->type = 0; best->order = 0; best->bits = 8 + (uint64_t)bps; return; }

    best->type = 1; best->order = 0; best->bits = 8 + (uint64_t)bps * (uint64_t)n;

    // Feste Prädiktoren 0–4
    if (n > 4) {
        uint64_t s[5] = {0};
        for (int i = 4; i < n; i++) {
            int32_t e0 = x[i], e1 = e0 - x[i-1], e2 = e1 - (x[i-1] - x[i-2]);
            int32_t e3 = x[i] - 3*x[i-1] + 3*x[i-2] - x[i-3];
            int32_t e4 = x[i] - 4*x[i-1] + 6*x[i-2] - 4*x[i-3] + x[i-4];
            s[0] += (uint64_t)abs(e0); s[1] += (uint64_t)abs(e1); s[2] += (uint64_t)abs(e2);
            s[3] += (uint64_t)abs(e3); s[4] += (uint64_t)abs(e4);
        }
        int o = 0;
        for (int i = 1; i < 5; i++) if (s[i] < s[o]) o = i;
        tmp->type = 2; tmp->order = o;
        for (int i = o; i < n; i++) {
            switch (o) {
                case 0: tmp->res[i] = x[i]; break;
                case 1: tmp->res[i] = x[i] - x[i-1]; break;
                case 2: tmp->res[i] = x[i] - 2*x[i-1] + x[i-2]; break;
                case 3: tmp->res[i] = x[i] - 3*x[i-1] + 3*x[i-2] - x[i-3]; break;
                default: tmp->res[i] = x[i] - 4*x[i-1] + 6*x[i-2] - 4*x[i-3] + x[i-4];
            }
        }
        tmp->bits = 8 + (uint64_t)(o * bps) + rice_plan(tmp->res, n, o, &tmp->partOrder, tmp->rice);
        if (tmp->bits < best->bits) *best = *tmp;
    }

    // LPC
    if (n < 64) return;
    double wx[BS], ac[MAX_ORDER + 1];
    for (int i = 0; i < n; i++) wx[i] = x[i] * window[i];
    for (int l = 0; l <= MAX_ORDER; l++) {
        double a = 0;
        for (int i = l; i < n; i++) a += wx[i] * wx[i - l];
        ac[l] = a;
    }
    if (ac[0] <= 0) return;
    double lpc[MAX_ORDER][MAX_ORDER], a[MAX_ORDER] = {0}, err = ac[0];
    int maxOrder = 0;
    for (int i = 0; i < MAX_ORDER; i++) {
        double r = ac[i + 1];
        for (int j = 0; j < i; j++) r -= a[j] * ac[i - j];
        r /= err;
        double old[MAX_ORDER];
        memcpy(old, a, sizeof a);
        a[i] = r;
        for (int j = 0; j < i; j++) a[j] = old[j] - r * old[i - 1 - j];
        err *= 1 - r * r;
        memcpy(lpc[i], a, sizeof a);
        maxOrder = i + 1;
        if (err <= 0 || !isfinite(err)) { maxOrder = i; break; }
    }
    static const int tryOrders[] = {8, 6, 4};
    for (int t = 0; t < 3; t++) {
        int o = tryOrders[t];
        if (o > maxOrder || o >= n) continue;
        double cmax = 0;
        for (int j = 0; j < o; j++) if (fabs(lpc[o-1][j]) > cmax) cmax = fabs(lpc[o-1][j]);
        if (cmax <= 0) continue;
        int e;
        frexp(cmax, &e);
        int shift = QLP_PREC - 1 - e;
        if (shift > 15) shift = 15;
        if (shift < 0) continue;
        double carry = 0;
        const int32_t lim = (1 << (QLP_PREC - 1)) - 1;
        for (int j = 0; j < o; j++) {
            carry += lpc[o-1][j] * (double)(1 << shift);
            long q = lround(carry);
            if (q > lim) q = lim;
            if (q < -lim - 1) q = -lim - 1;
            tmp->coef[j] = (int32_t)q;
            carry -= (double)q;
        }
        int ok = 1;
        for (int i = o; i < n; i++) {
            int64_t p = 0;
            for (int j = 0; j < o; j++) p += (int64_t)tmp->coef[j] * x[i - 1 - j];
            int64_t r = x[i] - (p >> shift);
            if (r > (1 << 28) || r < -(1 << 28)) { ok = 0; break; }
            tmp->res[i] = (int32_t)r;
        }
        if (!ok) continue;
        tmp->type = 3; tmp->order = o; tmp->shift = shift;
        tmp->bits = 8 + (uint64_t)(o * bps) + 9 + (uint64_t)(o * QLP_PREC)
                  + rice_plan(tmp->res, n, o, &tmp->partOrder, tmp->rice);
        if (tmp->bits < best->bits) *best = *tmp;
    }
}

static void write_sub(BitWriter *w, const Sub *s, const int32_t *x, int n, int bps) {
    int t = s->type == 0 ? 0 : s->type == 1 ? 1 : s->type == 2 ? 8 | s->order : 32 | (s->order - 1);
    bw_put(w, (uint32_t)t << 1, 8);
    if (s->type == 0) { bw_put(w, (uint32_t)x[0], bps); return; }
    if (s->type == 1) { for (int i = 0; i < n; i++) bw_put(w, (uint32_t)x[i], bps); return; }
    for (int i = 0; i < s->order; i++) bw_put(w, (uint32_t)x[i], bps);
    if (s->type == 3) {
        bw_put(w, QLP_PREC - 1, 4);
        bw_put(w, (uint32_t)s->shift, 5);
        for (int i = 0; i < s->order; i++) bw_put(w, (uint32_t)s->coef[i], QLP_PREC);
    }
    bw_put(w, 0, 2);
    bw_put(w, (uint32_t)s->partOrder, 4);
    int size = n >> s->partOrder;
    for (int p = 0; p < 1 << s->partOrder; p++) {
        int k = s->rice[p];
        bw_put(w, (uint32_t)k, 4);
        for (int i = p ? p * size : s->order; i < (p + 1) * size; i++) {
            uint32_t v = zigzag(s->res[i]);
            bw_zeros(w, v >> k);
            bw_put(w, 1, 1);
            bw_put(w, v, k);
        }
    }
}

static void put_frame_number(BitWriter *w, uint32_t v) {
    if (v < 0x80) { bw_put(w, v, 8); return; }
    int extra = v < 0x800 ? 1 : v < 0x10000 ? 2 : v < 0x200000 ? 3 : v < 0x4000000 ? 4 : 5;
    uint32_t lead = (0xFF00u >> (extra + 1)) & 0xFF;
    bw_put(w, lead | v >> (6 * extra), 8);
    for (int i = extra - 1; i >= 0; i--) bw_put(w, 0x80 | (v >> (6 * i) & 0x3F), 8);
}

static void make_window(double *win, int n) {   // Tukey 0,5
    int taper = n / 4;
    for (int i = 0; i < n; i++) win[i] = 1;
    for (int i = 0; i < taper; i++) {
        double v = 0.5 - 0.5 * cos(M_PI * (i + 0.5) / taper);
        win[i] = v; win[n - 1 - i] = v;
    }
}

int sb_flac_write(const char *path, const uint8_t *pcm, uint64_t frames,
                  const uint8_t *meta, size_t metaLength) {
    FILE *f = fopen(path, "wb");
    if (!f) return errno;
    crc16_init();
    int rc = 0;
    int32_t (*ch)[BS] = malloc(sizeof(int32_t) * 4 * BS);
    Sub *subs = malloc(sizeof(Sub) * 5);
    double *win = malloc(sizeof(double) * BS);
    BitWriter w = {0};
    uint32_t minF = 0xFFFFFF, maxF = 0;
    uint8_t head[42] = {'f', 'L', 'a', 'C', 0, 0, 0, 34};
    if (!ch || !subs || !win) { rc = ENOMEM; goto done; }
    if (metaLength == 0) head[4] = 0x80;
    if (fwrite(head, 1, 42, f) != 42 ||
        (metaLength && fwrite(meta, 1, metaLength, f) != metaLength)) { rc = errno ? errno : EIO; goto done; }

    int winSize = 0;
    uint32_t number = 0;
    for (uint64_t pos = 0; pos < frames; number++) {
        int n = frames - pos < BS ? (int)(frames - pos) : BS;
        if (n != winSize) { make_window(win, n); winSize = n; }
        for (int i = 0; i < n; i++) {
            int32_t l = le16(pcm + (pos + (uint64_t)i) * 4), r = le16(pcm + (pos + (uint64_t)i) * 4 + 2);
            ch[0][i] = l; ch[1][i] = r; ch[2][i] = (l + r) >> 1; ch[3][i] = l - r;
        }
        for (int c = 0; c < 4; c++) plan_sub(ch[c], n, c == 3 ? 17 : 16, win, &subs[c], &subs[4]);
        uint64_t L = subs[0].bits, R = subs[1].bits, M = subs[2].bits, S = subs[3].bits;
        int mode = 1, a = 0, b = 1;               // links/rechts
        uint64_t best = L + R;
        if (L + S < best) { best = L + S; mode = 8;  a = 0; b = 3; }
        if (S + R < best) { best = S + R; mode = 9;  a = 3; b = 1; }
        if (M + S < best) { best = M + S; mode = 10; a = 2; b = 3; }

        w.len = 0; w.acc = 0; w.bits = 0;
        bw_put(&w, 0xFFF8, 16);
        bw_put(&w, n == BS ? 12 : 7, 4);
        bw_put(&w, 9, 4);
        bw_put(&w, (uint32_t)mode, 4);
        bw_put(&w, 4 << 1, 4);
        put_frame_number(&w, number);
        if (n != BS) bw_put(&w, (uint32_t)(n - 1), 16);
        if (w.failed) { rc = ENOMEM; goto done; }
        bw_put(&w, crc8(w.buf, w.len), 8);
        write_sub(&w, &subs[a], ch[a], n, a == 3 ? 17 : 16);
        write_sub(&w, &subs[b], ch[b], n, b == 3 ? 17 : 16);
        bw_align(&w);
        if (w.failed) { rc = ENOMEM; goto done; }
        bw_put(&w, crc16(w.buf, w.len), 16);
        if (w.failed) { rc = ENOMEM; goto done; }
        if (fwrite(w.buf, 1, w.len, f) != w.len) { rc = errno ? errno : EIO; goto done; }
        if (w.len < minF) minF = (uint32_t)w.len;
        if (w.len > maxF) maxF = (uint32_t)w.len;
        pos += (uint64_t)n;
    }

    uint8_t *si = head + 8;
    si[0] = BS >> 8; si[1] = BS & 255; si[2] = BS >> 8; si[3] = BS & 255;
    if (maxF == 0) minF = 0;
    si[4] = (uint8_t)(minF >> 16); si[5] = (uint8_t)(minF >> 8); si[6] = (uint8_t)minF;
    si[7] = (uint8_t)(maxF >> 16); si[8] = (uint8_t)(maxF >> 8); si[9] = (uint8_t)maxF;
    uint64_t q = (uint64_t)44100 << 44 | (uint64_t)1 << 41 | (uint64_t)15 << 36 | (frames & 0xFFFFFFFFFull);
    for (int i = 0; i < 8; i++) si[10 + i] = (uint8_t)(q >> (56 - 8 * i));
    sb_md5(pcm, frames * 4, si + 18);
    if (fseek(f, 0, SEEK_SET) != 0 || fwrite(head, 1, 42, f) != 42) rc = errno ? errno : EIO;
done:
    free(w.buf); free(win); free(subs); free(ch);
    if (fclose(f) != 0 && rc == 0) rc = errno;
    return rc;
}
