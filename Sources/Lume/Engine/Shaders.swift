// Shader Metal compilati all'avvio da sorgente (device.makeLibrary(source:)).
// Niente passaggi di build per i .metal, e in futuro si potranno caricare shader scritti dall'utente.
//
// Convenzioni:
//  - u.resTime = (larghezza, altezza, tempo, impulso battuta)
//  - u.phase   = (fase velocità, fase rotazione): integrate sulla CPU, così cambiare velocità non fa saltare l'immagine
//  - u.audio   = (bassi, medi, alti, volume)
//  - u.p0, u.p1 = parametri del generatore/effetto, normalizzati 0...1
//    (generatori: p1 = luminosità, reattività, saturazione, gradiente)
//  - u.p2 = parametri 9-12 dei generatori, u.p3 = parametri 13-16
//  - u.extra   = (tonalità, opacità, modalità di fusione, libero)
//  - texture(1) nei generatori = texture di rumore 512x512 tileable (campionamento bilineare hardware)

let lumeShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };
struct U { float4 resTime; float4 audio; float4 p0; float4 p1; float4 extra; float4 phase; float4 p2; float4 p3; };

constexpr sampler sLin(filter::linear, address::clamp_to_edge);
constexpr sampler sRep(filter::linear, address::mirrored_repeat);
constexpr sampler sNoise(filter::linear, address::repeat);

vertex VOut vmain(uint vid [[vertex_id]]) {
    const float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    VOut o;
    o.pos = float4(p[vid], 0.0, 1.0);
    o.uv = float2(p[vid].x * 0.5 + 0.5, 0.5 - p[vid].y * 0.5);
    return o;
}

// ---------- utilità ----------

float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

// Generatore PCG32 a catena: 100% scorrelato in 5D (zero strisce o reticoli anche su 200.000 particelle 3D).
uint pcg(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

float hash1u(uint n) {
    return float(pcg(n)) * (1.0 / 4294967296.0);
}

// Occlusione analitica raggio-sfera 3D: nasconde le particelle dietro o dentro la sfera nera senza depth buffer.
bool occludedBySphere(float3 camPos, float3 P, float3 sphC, float sphR) {
    if (sphR <= 0.005) return false;
    float3 v = P - camPos;
    float dist = length(v);
    float3 rd = v / max(dist, 1e-5);
    float3 oc = camPos - sphC;
    float b = dot(oc, rd);
    float c = dot(oc, oc) - sphR * sphR;
    float disc = b * b - c;
    if (disc <= 0.0) return false;
    float tHit = -b - sqrt(disc);
    return (tHit > 0.0 && tHit < dist);
}

// Campo di turbolenza 3D fluido (curl-like) senza fetch texture, leggerissimo nel vertex shader.
float3 curl3(float3 p, float t) {
    float3 q = p * 2.1 + float3(t * 0.45, -t * 0.35, t * 0.28);
    float3 a = float3(sin(q.y + cos(q.z * 1.3)),
                      sin(q.z + cos(q.x * 1.3)),
                      sin(q.x + cos(q.y * 1.3)));
    float3 r = p * 4.3 + a * 0.7 - float3(t * 0.6, t * 0.4, -t * 0.5);
    float3 b = float3(cos(r.z - sin(r.y)),
                      cos(r.x - sin(r.z)),
                      cos(r.y - sin(r.x)));
    return a * 0.65 + b * 0.35;
}

// Value noise cubico via campionamento bilineare hardware su LUT 512x512 (1 fetch invece di 4 hash21).
float vnoise(float2 p, texture2d<float> ntex) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    return ntex.sample(sNoise, (i + w + 0.5) * (1.0 / 512.0), level(0)).r;
}

float fbm(float2 p, int oct, texture2d<float> ntex) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 8; i++) {
        if (i >= oct) break;
        v += a * vnoise(p, ntex);
        p = p * 2.03 + float2(1.7, 9.2);
        a *= 0.5;
    }
    return v;
}

half3 hsv2rgb(half3 c) {
    half3 p = abs(fract(c.xxx + half3(1.0h, 2.0h / 3.0h, 1.0h / 3.0h)) * 6.0h - 3.0h);
    return c.z * mix(half3(1.0h), clamp(p - 1.0h, 0.0h, 1.0h), c.y);
}

half3 rgb2hsv(half3 c) {
    half4 K = half4(0.0h, -1.0h / 3.0h, 2.0h / 3.0h, -1.0h);
    half4 p = mix(half4(c.bg, K.wz), half4(c.gb, K.xy), step(c.b, c.g));
    half4 q = mix(half4(p.xyw, c.r), half4(c.r, p.yzx), step(p.x, c.r));
    half d = q.x - min(q.w, q.y);
    half e = 1.0e-5h;
    return half3(abs(q.z + (q.w - q.y) / (6.0h * d + e)), d / (q.x + e), q.x);
}

// Palette a coseno ruotata dalla tonalità del livello (FP16 per 2x throughput su Apple Silicon).
half3 pal(float t, float hue, float sat) {
    half3 c = 0.5h + 0.5h * half3(cos(6.28318 * (float3(t) + float3(0.0, 0.33, 0.67) + hue)));
    half l = dot(c, half3(0.299h, 0.587h, 0.114h));
    return mix(half3(l), c, half(sat));
}

float2 centered(float2 uv, float4 rt) {
    float2 p = uv * 2.0 - 1.0;
    p.x *= rt.x / rt.y;
    p.y = -p.y;
    return p;
}

float2x2 rot(float a) {
    float c = cos(a);
    float s = sin(a);
    return float2x2(c, s, -s, c);
}

float brightnessOf(float x) { return 0.3 + x * 1.7; }

// ---------- generatori ----------
// Parametri dei generatori: p0 = i quattro propri, p1 = (luminosità, reattività, saturazione, gradiente).
// Il Plasma, più vecchio, ha la saturazione in p0.w e il gradiente in p1.z.
// Ogni generatore moltiplica il risultato per u.extra.y (opacità, 1.0 quando passa per blend_layer).

half3 palG(float t, float hue, float sat, float span) {
    return pal(0.5 + (t - 0.5) * span * 2.0, hue, sat);
}

fragment half4 gen_plasma(VOut in [[stage_in]], constant U& u [[buffer(0)]]) {
    float2 p = centered(in.uv, u.resTime);
    float t = u.phase.x;
    float react = u.p1.y;
    float2 q = p * (1.0 + u.p0.x * 8.0);
    float w = u.p0.z * 2.0;
    q += w * float2(sin(q.y * 0.8 + t), cos(q.x * 0.7 - t * 1.1));
    float v = sin(q.x + t) + sin(q.y * 0.9 - t * 1.3) + sin((q.x + q.y) * 0.6 + t * 0.7)
            + sin(length(q) * 1.2 - t * 1.7 - u.audio.x * react * 3.0);
    half3 col = palG(v * 0.125 + 0.5, u.extra.x + t * 0.03, u.p0.w, u.p1.z);
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.audio.w * react * 0.8));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

fragment half4 gen_flow(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<float> ntex [[texture(1)]]) {
    float2 p = centered(in.uv, u.resTime) * (0.5 + u.p0.x * 4.0);
    float t = u.phase.x;
    int oct = 2 + int(u.p0.z * 6.0);
    // Le ottave altissime nei primi due warp sono quasi invisibili: limitarle riduce il costo senza perdere dettaglio.
    int octQ = min(oct, 4);
    int octR = min(oct, 5);
    float2 q = float2(fbm(p + t, octQ, ntex), fbm(p + float2(5.2, 1.3) - t, octQ, ntex));
    float push = u.audio.x * u.p1.y;
    float2 r = float2(fbm(p + 4.0 * q + float2(1.7, 9.2) + t * 1.5 + push, octR, ntex),
                      fbm(p + 4.0 * q + float2(8.3, 2.8) - t, octR, ntex));
    float v = clamp(fbm(p + 4.0 * r, oct, ntex), 0.0, 1.0);
    v = pow(v, 0.6 + u.p0.w * 2.5);
    half3 col = palG(v + length(q) * 0.5, u.extra.x, u.p1.z, u.p1.w) * half(v * 1.6 + 0.05);
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.audio.w * u.p1.y * 0.5));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

fragment half4 gen_stars(VOut in [[stage_in]], constant U& u [[buffer(0)]]) {
    float2 p = centered(in.uv, u.resTime);
    float t = u.phase.x;
    p = rot(u.phase.y) * p;
    half3 col = half3(0.0h);
    float size = (0.02 + u.p0.z * 0.08) * (1.0 + u.audio.z * u.p1.y * 1.5);
    for (int i = 0; i < 6; i++) {
        float fi = float(i);
        float depth = fract(fi / 6.0 + t);
        float scale = mix(18.0, 0.6, depth) * (0.5 + u.p0.x * 1.5);
        float fade = depth * (1.0 - smoothstep(0.85, 1.0, depth));
        float2 gp = p * scale + fi * float2(17.3, 31.7);
        float2 id = floor(gp);
        float2 gv = fract(gp) - 0.5;
        float h = hash21(id + fi * 13.1);
        float2 off = float2(hash21(id + 3.1), hash21(id + 7.7)) - 0.5;
        float d = length(gv - off * 0.7);
        float star = (1.0 - smoothstep(0.0, size, d)) * step(0.4, h);
        col += half(star * fade * 1.5) * palG(h + fi * 0.1, u.extra.x, u.p1.z, u.p1.w);
    }
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.6));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

// Interferenza: onde circolari da più sorgenti che si sommano (figure di moiré).
// p2 = (distorsione liquida, iridescenza, smorzamento con la distanza)
fragment half4 gen_waves(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<float> ntex [[texture(1)]]) {
    float2 p = centered(in.uv, u.resTime);
    float t = u.phase.x;
    float warp = u.p2.x;
    if (warp > 0.001) {
        p += warp * 0.35 * float2(fbm(p * 1.3 + float2(t * 0.02, 3.1), 3, ntex) - 0.5,
                                  fbm(p * 1.3 + float2(7.7, -t * 0.02), 3, ntex) - 0.5);
    }
    int n = 2 + int(u.p0.x * 7.0);
    float freq = 8.0 + u.p0.z * 50.0;
    float disp = u.p2.y * 0.06;
    float damp = u.p2.z * 2.5;
    float spread = 0.55 + u.audio.x * u.p1.y * 0.25;
    float3 s = float3(0.0);
    for (int i = 0; i < 9; i++) {
        if (i >= n) break;
        float fi = float(i);
        float a = fi * 6.28318 / float(n) + t * 0.04 * (1.0 + fi * 0.17);
        float2 src = float2(cos(a), sin(a)) * spread * (1.0 + 0.3 * sin(t * 0.05 + fi * 1.7));
        float d = length(p - src);
        float amp = exp(-d * damp);
        float3 ph = d * freq * float3(1.0 - disp, 1.0, 1.0 + disp) - t;
        s += cos(ph) * amp;
    }
    s /= sqrt(float(n)) * mix(1.0, 0.55, u.p2.z);
    float3 w = mix(float3(0.9), fwidth(s) * 1.2 + 0.001, u.p0.w);
    float3 v = smoothstep(-w, w, s);
    half3 col;
    if (disp < 0.0005) {
        col = palG(s.g * 0.3 + 0.5, u.extra.x, u.p1.z, u.p1.w) * half(0.08 + 0.92 * v.g);
    } else {
        col.r = palG(s.r * 0.3 + 0.5, u.extra.x, u.p1.z, u.p1.w).r * half(0.08 + 0.92 * v.r);
        col.g = palG(s.g * 0.3 + 0.5, u.extra.x, u.p1.z, u.p1.w).g * half(0.08 + 0.92 * v.g);
        col.b = palG(s.b * 0.3 + 0.5, u.extra.x, u.p1.z, u.p1.w).b * half(0.08 + 0.92 * v.b);
    }
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.6));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

// Grana: granelli che nascono, brillano e si spengono, trascinati da una corrente.
// p2 = (nuvole: i granelli si addensano in forme di fumo, vortice, scintillio, buco nero)
fragment half4 gen_grain(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<float> ntex [[texture(1)]]) {
    float2 p = centered(in.uv, u.resTime);
    float t = u.phase.x;
    float cur = u.p0.w;
    float r0 = length(p);
    float vort = (u.p2.y - 0.5) * 2.0;
    if (abs(vort) > 0.001) {
        p = rot(vort * 2.2 * sin(t * 0.03) / (0.35 + r0)) * p;
    }
    float2 q = p + cur * 0.25 * float2(vnoise(p * 1.7 + float2(t * 0.03, 0.0), ntex) - 0.5,
                                        vnoise(p * 1.7 + float2(4.1, t * 0.03), ntex) - 0.5);
    float clouds = u.p2.x;
    float stains = clouds * u.p3.x;
    float cloud = (clouds > 0.001 || stains > 0.001)
        ? smoothstep(0.40, 0.62, fbm(q * (2.3 - u.p3.y * 1.8) + float2(t * 0.012, -t * 0.009), 5, ntex))
        : 0.5;
    float bhRaw = u.p2.w;
    // Curva esponenziale: il vecchio 0-10% occupa 0-41% del cursore per controllo fine ai livelli bassi.
    float bh = bhRaw > 0.0001 ? pow(bhRaw, 2.6) : 0.0;
    float bhBlend = smoothstep(0.0, 0.12, bhRaw);
    float br = max(length(q), 0.001);
    float logBr = bhBlend > 0.001 ? log(br) : 0.0;
    float angBase = bhBlend > 0.001 ? atan2(q.y, q.x) / 6.28318 + logBr * bh * 0.35 : 0.0;
    float fq = bhBlend > 0.001 ? length(fwidth(q)) * 0.7 : 0.0;
    float dens = saturate(u.p0.x * 0.9 + u.audio.z * u.p1.y * 0.4);
    dens = mix(dens, saturate(dens * 2.0 * cloud * cloud), clouds);
    float size = 0.04 + u.p0.z * 0.22;
    float sharp = 1.0 + u.p2.z * 8.0;
    float invStretch = 1.0 / (1.0 + bh * 5.0);
    half3 colCart = half3(0.0h);
    half3 colPolar = half3(0.0h);
    if (bhBlend < 0.999) {
        for (int L = 0; L < 4; L++) {
            float fl = float(L);
            float scale = 14.0 + fl * 11.0;
            float2 gp = q * scale + fl * 13.7 + float2(t * cur * 0.6 * (1.0 + fl * 0.5), t * cur * 0.25);
            float2 id = floor(gp);
            float2 gv = fract(gp) - 0.5;
            float aa = fwidth(gp.x) * 0.7;
            float h = hash21(id + fl * 5.3);
            float cyc = t * 0.35 * (0.5 + h) * (0.6 + u.p2.z) + h * 7.0;
            float life = fract(cyc);
            float alive = step(hash21(id + floor(cyc) * 0.731 + fl), dens);
            float2 off = (float2(hash21(id + 2.2), hash21(id + 8.8)) - 0.5) * 0.5;
            float rr = length(gv - off);
            float g = 1.0 - smoothstep(max(size - aa, 0.0), size + aa, rr);
            float env = pow(sin(life * 3.14159), sharp);
            colCart += palG(h * 0.6 + cloud * 0.4, u.extra.x, u.p1.z, u.p1.w) * half(g * alive * env * (1.3 - fl * 0.25));
        }
    }
    if (bhBlend > 0.001) {
        for (int L = 0; L < 4; L++) {
            float fl = float(L);
            float scale = 14.0 + fl * 11.0;
            float nang = floor(scale * 4.4);
            float spin = t * (0.05 + cur * 0.4) * (1.0 + fl * 0.3) * bh;
            float ang = angBase + spin / (0.3 + br);
            float rad = logBr * nang / 6.28318 + t * cur * 0.8 * bh;
            float2 gp = float2(ang * nang, rad) + fl * 13.7;
            float2 id = floor(gp);
            id.x = id.x - nang * floor(id.x / nang);
            float2 gv = fract(gp) - 0.5;
            gv.x *= invStretch;
            float aa = fq * scale;
            float h = hash21(id + fl * 5.3);
            float cyc = t * 0.35 * (0.5 + h) * (0.6 + u.p2.z) + h * 7.0;
            float life = fract(cyc);
            float alive = step(hash21(id + floor(cyc) * 0.731 + fl), dens);
            float2 off = (float2(hash21(id + 2.2), hash21(id + 8.8)) - 0.5) * 0.5;
            float rr = length(gv - off * float2(invStretch, 1.0));
            float g = 1.0 - smoothstep(max(size - aa, 0.0), size + aa, rr);
            float env = pow(sin(life * 3.14159), sharp);
            colPolar += palG(h * 0.6 + cloud * 0.4, u.extra.x, u.p1.z, u.p1.w) * half(g * alive * env * (1.3 - fl * 0.25));
        }
    }
    half3 col = mix(colCart, colPolar, half(bhBlend));
    col *= half(mix(1.0, smoothstep(0.06, 0.28, br), bh));
    if (stains > 0.001) {
        col += palG(cloud, u.extra.x, u.p1.z * 0.6, u.p1.w) * half(cloud * cloud * stains * 0.08);
        float2 pix = floor(in.uv * u.resTime.xy);
        float dust = step(hash21(pix + floor(t * 3.0) * 17.31), cloud * cloud * (0.15 + u.p0.x * 0.5));
        col += palG(cloud * 0.5 + hash21(pix) * 0.3, u.extra.x, u.p1.z, u.p1.w) * half(dust * stains * 0.7);
    }
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

// Cromo: superficie liquida che riflette, con colori a pellicola sottile (come l'olio sull'acqua).
// p0 = (scala, velocità, rilievo, iridescenza), p2 = (vuoti neri, torsione)
float chromeH(float2 p, float t, float tw, texture2d<float> ntex) {
    float2 w = float2(fbm(p + float2(0.0, t * 0.3), 4, ntex), fbm(p + float2(5.2, -t * 0.25), 4, ntex));
    return fbm(p + w * (1.0 + tw * 3.0) + float2(t * 0.1, 0.0), 4, ntex);
}

fragment half4 gen_chrome(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                          texture2d<float> ntex [[texture(1)]]) {
    float2 p = centered(in.uv, u.resTime) * (0.6 + u.p0.x * 2.5);
    float t = u.phase.x;
    float tw = u.p2.y;
    // Una sola valutazione di chromeH + derivate hardware dfdx/dfdy (3x più veloce delle differenze finite).
    float h = chromeH(p, t, tw, ntex);
    float dpx = dfdx(p.x);
    float dpy = dfdy(p.y);
    float relief = (0.3 + u.p0.z * 2.0) * (1.0 + u.audio.x * u.p1.y * 0.8);
    float2 g = float2(dfdx(h) / (dpx >= 0.0 ? max(dpx, 1e-5) : min(dpx, -1e-5)),
                      dfdy(h) / (dpy >= 0.0 ? max(dpy, 1e-5) : min(dpy, -1e-5))) * relief * 0.1;
    float3 n = normalize(float3(-g, 1.0));
    float fres = pow(saturate(1.0 - n.z), 0.6);
    float env = 0.5 + 0.5 * sin(n.x * 7.0 + n.y * 4.0 + h * 6.0);
    env = env * env * env;
    float film = h * 2.0 + fres * (0.3 + u.p0.w * 3.0);
    half3 col = palG(film, u.extra.x, u.p1.z, u.p1.w) * half(0.1 + env * 1.4 + fres * 0.9);
    float holes = u.p2.x;
    col *= half(smoothstep(holes * 0.6, holes * 0.6 + 0.18, h + fres * 0.35));
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.5));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

// Fibre: filamenti che seguono un campo di direzioni, come pelo o fili di vetro, con dispersione dei colori.
// p0 = (finezza, velocità, lunghezza, dispersione), p2 = (simmetria, curvatura, piega battuta, deriva)
float2 fiberDir(float2 p, float t, float curv, texture2d<float> ntex) {
    float2 base = normalize(float2(p.x, p.y + 1.1) + 0.0001);
    float a = (fbm(p * 1.1 + float2(t * 0.3, 1.3 - t * 0.17), 2, ntex) - 0.5) * 6.28318 * curv;
    return rot(a) * base;
}

fragment half4 gen_fibers(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                          texture2d<float> ntex [[texture(1)]]) {
    float2 p = centered(in.uv, u.resTime);
    int sym = int(u.p2.x * 2.0 + 0.5);
    if (sym >= 1) p.x = abs(p.x);
    if (sym == 2) p.y = abs(p.y);
    float t = u.phase.x;
    float drift = u.p2.w;
    if (drift > 0.001) {
        p = rot(drift * 0.5 * sin(t * 0.13)) * p + drift * 0.45 * float2(sin(t * 0.37), cos(t * 0.29));
    }
    float curv = u.p2.y + u.p2.z * u.resTime.w * 1.4;
    float fine = 120.0 + u.p0.x * 380.0;
    float stepLen = (0.002 + u.p0.z * 0.01);
    // Direzione iniziale calcolata una sola volta e riusata per entrambi i lati e per il colore.
    float2 dir0 = fiberDir(p, t, curv, ntex);
    float acc = 0.0;
    float wsum = 0.0;
    for (int side = 0; side < 2; side++) {
        float sgn = side == 0 ? 1.0 : -1.0;
        float2 q = p;
        float2 d = dir0;
        for (int i = 0; i < 10; i++) {
            if (i == 3 || i == 6 || i == 9) d = fiberDir(q, t, curv, ntex);
            float wgt = 1.0 - float(i) / 10.0;
            acc += vnoise(q * fine + float2(0.0, t * 3.0), ntex) * wgt;
            wsum += wgt;
            q += sgn * d * stepLen * 1.8;
        }
    }
    float v = acc / wsum;
    v = saturate((v - 0.5) * 4.0 + 0.5);
    v = v * v;
    float body = 0.35 + 0.65 * smoothstep(1.6, 0.2, length(p));
    float k = atan2(dir0.y, dir0.x) / 6.28318 * (0.5 + u.p0.w * 2.5)
            + fbm(p * 0.7 + float2(t * 0.04, -t * 0.03), 2, ntex) * (0.3 + u.p0.w * 0.9)
            + u.audio.y * u.p1.y * 0.2;
    half3 col = palG(k, u.extra.x, u.p1.z, u.p1.w) * half(v * body * 1.6);
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.5));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

float contourH(float2 p, float t, texture2d<float> ntex) {
    float2 w = float2(fbm(p + float2(t * 0.2, 0.0), 2, ntex), fbm(p + float2(3.3, -t * 0.15), 2, ntex));
    return fbm(p + w * 0.8, 3, ntex);
}

// Isolinee: curve di livello di un rilievo che scorre, come una mappa topografica, su una griglia di pixel.
// p0 = (scala, velocità, numero di linee, grandezza del pixel), p2 = (spessore, detriti)
fragment half4 gen_contours(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                            texture2d<float> ntex [[texture(1)]]) {
    float cell = 1.0 + floor(u.p0.w * 15.0 + 0.5);
    float2 px = in.uv * u.resTime.xy;
    float2 cid = floor(px / cell);
    float2 cuv = (cid + 0.5) * cell / u.resTime.xy;
    float sc = 0.6 + u.p0.x * 3.0;
    float2 p = centered(cuv, u.resTime) * sc;
    float t = u.phase.x;
    float lines = 4.0 + floor(u.p0.z * 36.0 + 0.5);
    float bump = u.audio.x * u.p1.y * 0.08;
    float h = contourH(p, t, ntex) + bump;
    float slope;
    if (cell <= 1.5) {
        slope = max(abs(dfdx(h)), abs(dfdy(h))) * lines;
    } else {
        float2 stepUV = cell / u.resTime.xy;
        float hx = contourH(centered(cuv + float2(stepUV.x, 0.0), u.resTime) * sc, t, ntex) + bump;
        float hy = contourH(centered(cuv + float2(0.0, stepUV.y), u.resTime) * sc, t, ntex) + bump;
        slope = max(abs(hx - h), abs(hy - h)) * lines;
    }
    float f = h * lines + t * 0.3;
    float d = 0.5 - abs(fract(f) - 0.5);
    float lw = 0.02 + u.p2.x * 0.2 + slope * 0.55;
    float line = 1.0 - smoothstep(lw * 0.6, lw, d);
    float debris = step(1.0 - u.p2.y * 0.015, hash21(cid + floor(t * 4.0))) * smoothstep(0.3, 0.6, h);
    float v = max(line, debris);
    float2 l = fract(px / cell);
    float sq = cell > 2.5 ? step(0.12, l.x) * step(l.x, 0.88) * step(0.12, l.y) * step(l.y, 0.88) : 1.0;
    half3 col = palG(h * 1.5 + floor(f) * 0.04, u.extra.x, u.p1.z, u.p1.w) * half(v * sq * 1.2);
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.6));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

// Paesaggio di punti: strisce di geometria instanziata nel vertex shader (1 istanza per riga, 512 segmenti).
// Calcola l'altezza una sola volta per segmento invece che per tutti i 2 milioni di pixel (~60x più veloce).
struct TerrainOut {
    float4 pos [[position]];
    float edge;
    float hgt;
    float fi;
    float fade;
};

vertex TerrainOut vterrain(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant U& u [[buffer(0)]], texture2d<float> ntex [[texture(1)]]) {
    const float segs = 512.0;
    uint seg = vid >> 1;
    float side = (vid & 1) == 0 ? -1.0 : 1.0;
    float aspect = u.resTime.x / u.resTime.y;
    float R = length(float2(aspect, 1.0));
    float px = (float(seg) / segs * 2.0 - 1.0) * R;

    float t = u.phase.x;
    float rows = float(20 + int(u.p0.x * 80.0));
    float hor = (u.p2.y - 0.5) * 0.8 + 0.2;
    float hz = u.p0.z;
    float amp = (0.1 + hz * 0.9 + hz * hz * hz * hz * 2.0) * (1.0 + u.audio.x * u.p1.y * 0.8);
    float rip = 0.3 + u.p2.x * 2.0;
    float dz = 6.0 / rows;
    float sv = floor(t);
    float fr = t - sv;
    float fi = float(iid);
    float z = (fi + 1.0 - fr) * dz + 0.15;
    float wz = (fi + sv) * dz;
    float panX = (u.p2.z - 0.5) * 8.0;
    float xw = px * z + panX;
    float hgt = (fbm(float2(xw * 0.5 * rip, wz * 0.5 * rip), 3, ntex) - 0.5) * 2.0
              + 0.35 * sin(xw * 1.3 + wz * 0.9 - t * 0.1);
    float sy = hor - (0.9 - hgt * amp) / z * 0.5;
    float pxs = 2.0 / u.resTime.y;
    float th = pxs * (0.6 + 0.8 / z);
    float py = sy + side * th;

    float2 q = float2(px, py + (u.p2.w - 0.5) * 2.0);
    float2 p0 = rot(-(u.p3.x - 0.5) * 6.28318) * q;

    TerrainOut o;
    o.pos = float4(p0.x / aspect, p0.y, 0.0, 1.0);
    o.edge = side;
    o.hgt = hgt;
    o.fi = fi;
    o.fade = smoothstep(0.0, 1.0, fi + 1.0 - fr) * exp(-z * 0.35);
    return o;
}

fragment half4 gen_terrain(TerrainOut in [[stage_in]], constant U& u [[buffer(0)]]) {
    float lineV = 1.0 - smoothstep(0.5, 1.0, abs(in.edge));
    if (lineV <= 0.001) discard_fragment();
    float2 pix = floor(in.pos.xy);
    float dotDens = mix(1.0, 0.12, u.p0.w);
    float g = step(hash21(pix + in.fi * 7.1 + floor(u.phase.x * 8.0) * 3.3), dotDens);
    if (g <= 0.0) discard_fragment();
    half3 col = palG(in.hgt * 0.5 + 0.5, u.extra.x, u.p1.z, u.p1.w) * half(lineV * in.fade * 3.0);
    col *= half(brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.6) * u.extra.y);
    return half4(col, 0.0h);
}

// Bruma: nuvole e filamenti di vapore luminoso nel buio che si sciolgono in micro-polvere scintillante.
// p0 = (scala, velocità, polvere, fili), p1 = (luminosità, reattività, saturazione, gradiente),
// p2 = (contrasto, grandezza grani)
fragment half4 gen_mist(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<float> ntex [[texture(1)]]) {
    float2 p = centered(in.uv, u.resTime);
    float t = u.phase.x;
    float sc = 0.7 + u.p0.x * 2.6;
    float2 q = p * sc;

    float2 w1 = float2(fbm(q + float2(t * 0.25, -t * 0.18), 3, ntex),
                       fbm(q + float2(4.7 - t * 0.21, 2.3 + t * 0.16), 3, ntex)) - 0.5;
    float2 w2 = float2(fbm(q * 1.4 + w1 * 2.2 + float2(-t * 0.3, 1.9), 3, ntex),
                       fbm(q * 1.4 + w1 * 2.2 + float2(6.1, t * 0.27), 3, ntex)) - 0.5;

    float baseN = fbm(q + w2 * 2.6, 4, ntex);
    float ridge = 1.0 - abs(fbm(q * 1.8 + w2 * 3.1 + float2(0.0, t * 0.2), 3, ntex) * 2.0 - 1.0);
    ridge = pow(saturate(ridge), 3.2);

    float envMask = smoothstep(1.55, 0.18, length(p + w1 * 0.55));
    float density = mix(baseN, max(baseN * 0.85, ridge * 1.15), u.p0.w) * (0.25 + 0.85 * envMask);
    float contr = 1.2 + u.p2.x * 3.2;
    float vapor = pow(saturate(density * 1.25 - 0.12 - u.p2.x * 0.18), contr);

    float dustAmt = u.p0.z;
    float grainPx = 1.0 + floor(u.p2.y * 5.0 + 0.5);
    float2 pix = floor(in.uv * u.resTime.xy / grainPx);
    float h = hash21(pix + floor(t * 14.0) * 0.37);
    float hStatic = hash21(pix * 1.13 + floor(w1 * 4.0));
    float dustZone = smoothstep(0.04, 0.42, vapor) * (1.0 - smoothstep(0.55, 1.0, vapor) * 0.45);
    float sparkle = step(1.0 - dustZone * dustAmt * 0.78, mix(hStatic, h, 0.45)) * (0.45 + 0.55 * h);

    float v = vapor * 1.25 + sparkle * dustAmt * 1.15 + ridge * vapor * u.p0.w * 1.4;
    half3 col = palG(baseN * 0.7 + ridge * 0.35, u.extra.x, u.p1.z, u.p1.w) * half(v);
    col *= half(brightnessOf(u.p1.x) * (1.0 + (u.audio.x * 0.5 + u.resTime.w * 0.5) * u.p1.y));
    half op = half(u.extra.y);
    return half4(col * op, op);
}

struct PointOut {
    float4 pos [[position]];
    float ptSize [[point_size]];
    half3 col;
};

struct StrandOut {
    float4 pos [[position]];
    half3 col;
};

// Marea — Corrente: fino a 220.000 particelle 3D reali guidate da rumore organico attorno alla sfera nera (riferimento 3).
vertex PointOut vtide_points(uint vid [[vertex_id]], constant U& u [[buffer(0)]],
                             texture2d<float> ntex [[texture(1)]]) {
    PointOut o;
    o.pos = float4(2.0, 2.0, 0.0, 1.0);
    o.ptSize = 1.0;
    o.col = half3(0.0h);

    uint rng = pcg(vid + 1u);
    float h0 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h1 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h2 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h3 = float(rng) * (1.0 / 4294967296.0);

    float t = u.phase.x;
    float aspect = u.resTime.x / u.resTime.y;
    float resScale = max(u.resTime.y / 1080.0, 0.75);
    float turb = 0.25 + u.p2.x * 1.15;
    float wakeAmt = u.p2.y;
    float tilt = u.p2.z;
    float sphR = u.p0.w * 1.05;
    float audioPush = (u.audio.x * 0.65 + u.resTime.w * 0.45) * u.p1.y;

    // Distribuzione densa a pieno schermo fino oltre il bordo superiore.
    float zNorm = fract(h1 - t * 0.11);
    float z = 0.6 + pow(zNorm, 1.50) * 28.0;
    float x = (h0 * 2.0 - 1.0) * (3.2 + z * 1.45);

    // Coordinate di flusso ruotate leggermente in diagonale (stile riferimento 3)
    float flowAng = 0.26;
    float faC = cos(flowAng), faS = sin(flowAng);
    float2 fxz = float2(x * faC - (z - 5.0) * faS, x * faS + (z - 5.0) * faC);
    float fx = fxz.x;
    float fz = fxz.y;

    // Turbolenza organica da texture rumore (niente righe sinusoidali regolari!)
    float n1 = vnoise(float2(fx * 0.42, fz * 0.18 - t * 0.45), ntex);
    float n2 = vnoise(float2(fx * 1.35 + n1 * 1.4, fz * 0.55 - t * 0.85), ntex);
    float n3 = vnoise(float2(fx * 3.8 + n2 * 1.2, fz * 1.4 - t * 1.3), ntex);
    fx += ((n1 - 0.5) * 0.85 + (n2 - 0.5) * 0.35) * turb;

    // Sfera nera nel flusso + flusso potenziale fluido e scia scura a valle
    float rimBoost = 0.0;
    float wakeFade = 1.0;

    if (sphR > 0.02) {
        float2 d = float2(fx, fz);
        float dist2 = dot(d, d);
        float R2 = sphR * sphR * 1.52;
        float defl = R2 / max(dist2, R2 * 0.45);
        float sgnX = d.x >= 0.0 ? 1.0 : -1.0;
        fx += sgnX * sphR * 0.95 * defl * exp(-abs(d.y) * 0.16);

        d = float2(fx, fz);
        float downstream = smoothstep(-sphR * 0.18, sphR * 0.72, d.y);
        float wakeW = sphR * (0.98 + max(d.y, 0.0) * 0.14);
        float absX = abs(d.x);
        float inWake = exp(-(absX * absX) / max(wakeW * wakeW * 0.44, 0.01)) * downstream * exp(-max(d.y, 0.0) * 0.08);
        // Spinge fuori le particelle dal cono d'ombra della scia
        fx += sgnX * wakeW * 0.72 * inWake * (0.55 + wakeAmt * 0.85);
        wakeFade = 1.0 - saturate(inWake * (0.55 + wakeAmt * 0.43));

        float rimD = length(float2(fx, fz));
        float crest = exp(-pow((abs(fx) - wakeW * 1.08) / max(sphR * 0.55, 0.08), 2.0)) * downstream * exp(-max(d.y, 0.0) * 0.07);
        rimBoost = crest * 1.05 + exp(-pow((rimD - sphR * 1.03) / max(sphR * 0.22, 0.04), 2.0)) * 1.25;
    }

    float wx = fx * faC + fz * faS;
    float wz = -fx * faS + fz * faC + 5.0;
    float yWave = ((n1 - 0.5) * 0.25 + (n2 - 0.5) * 0.09) * turb * (1.0 + audioPush * 0.75) + rimBoost * 0.06;
    float3 P = float3(wx, yWave, wz);
    float3 sphC = float3(0.0, sphR * 0.52, 5.0);

    // Camera alta inclinata verso il basso: il mare di particelle copre il 100% dello schermo fino al bordo superiore.
    float camY = 4.4 + tilt * 1.8;
    float3 camPos = float3(0.0, camY, -0.4);
    if (occludedBySphere(camPos, P, sphC, sphR)) { return o; }

    float3 rel = P - camPos;
    float pitch = 0.58 + tilt * 0.16;
    float cp = cos(pitch), sp = sin(pitch);
    float3 viewP = float3(rel.x, cp * rel.y + sp * rel.z, -sp * rel.y + cp * rel.z);
    if (viewP.z < 0.3) { return o; }

    float fov = 1.65;
    float2 ndc = float2(viewP.x * fov / (viewP.z * aspect), viewP.y * fov / viewP.z + 0.34);
    if (abs(ndc.x) > 1.04 || abs(ndc.y) > 1.04) { return o; }

    // Chiaroscuro ad alto contrasto stile riferimento 3: creste argentee brillanti, primo piano granulare e scia netta.
    float foam = smoothstep(0.20, 0.78, n1 * 0.45 + n2 * 0.38 + n3 * 0.28);
    float depthLight = smoothstep(0.7, 6.8, wz) * 0.92 + 0.22;
    float sparkle = 0.35 + 0.65 * pow(h3, 1.15);
    float lum = (0.24 + foam * 1.45 + rimBoost * 1.55) * sparkle * wakeFade * depthLight;
    lum *= brightnessOf(u.p1.x) * (1.0 + audioPush * 0.5) * u.extra.y;
    if (lum < 0.005) { return o; }

    half3 c = palG(foam * 0.65 + h2 * 0.35, u.extra.x, u.p1.z, u.p1.w) * half(lum);
    o.pos = float4(ndc, 0.0, 1.0);
    o.ptSize = clamp((2.1 + (4.4 / max(viewP.z, 1.0)) * (0.65 + 0.75 * h2)) * resScale, 1.7, 6.2 * resScale);
    o.col = c;
    return o;
}

fragment half4 gen_tide_points(PointOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 q = pc * 2.0 - 1.0;
    float d2 = dot(q, q);
    if (d2 > 1.0) discard_fragment();
    float a = 1.0 - smoothstep(0.22, 1.0, d2);
    return half4(in.col * half(a), 0.0h);
}

// Marea — Ciuffi: fino a 110.000 filamenti/setole 3D reali (MTLPrimitiveType.line) a pieno campo attorno alla sfera nera (riferimento 2).
vertex StrandOut vtide_strands(uint vid [[vertex_id]], constant U& u [[buffer(0)]],
                               texture2d<float> ntex [[texture(1)]]) {
    StrandOut o;
    o.pos = float4(2.0, 2.0, 0.0, 1.0);
    o.col = half3(0.0h);

    uint sid = vid >> 1u;
    float isTip = float(vid & 1u);

    uint rng = pcg(sid + 9187u);
    float h0 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h1 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h2 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h3 = float(rng) * (1.0 / 4294967296.0);

    float t = u.phase.x;
    float aspect = u.resTime.x / u.resTime.y;
    float turb = 0.25 + u.p2.x * 1.2;
    float wakeAmt = u.p2.y;
    float tilt = u.p2.z;
    float sphR = u.p0.w * 0.92;
    float audioPush = (u.audio.x * 0.65 + u.resTime.w * 0.45) * u.p1.y;

    // Grande cupola curva che riempie ~85% del fotogramma e lascia lo spazio nero curvo in alto a destra (riferimento 2).
    float rad = sqrt(h0) * 5.6;
    float ang = h1 * 6.2831853;
    float2 domeCenter = float2(-1.45, -0.65);
    float2 xz = float2(cos(ang), sin(ang)) * rad + domeCenter;

    float3 sphC = float3(0.0, 0.14, 0.35);
    float2 relSph = xz - sphC.xz;
    float distSph = length(relSph);
    float2 outDir = relSph / max(distSph, 1e-4);

    if (sphR > 0.02) {
        float minR = sphR * 0.97;
        if (distSph < minR) {
            xz = sphC.xz + outDir * (minR + (minR - distSph) * 0.45);
            relSph = xz - sphC.xz;
            distSph = length(relSph);
        }
    }

    float2 domeRel = xz - domeCenter;
    float domeR2 = dot(domeRel, domeRel);
    float yDome = -domeR2 * (0.042 + tilt * 0.032);

    // Creste organiche fitte ad anemoni/coralli guidate da rumore multi-scala (riferimento 2)
    float n1 = vnoise(xz * 0.85 + float2(t * 0.22, -t * 0.16), ntex);
    float n2 = vnoise(xz * 2.25 + float2(-t * 0.3, t * 0.24) + n1 * 1.4, ntex);
    float ridge = smoothstep(0.18 + wakeAmt * 0.22, 0.82, n1 * 0.55 + n2 * 0.50);
    float3 rootP = float3(xz.x, yDome + (n1 - 0.5) * 0.45 * turb, xz.y);

    float3 normal = normalize(float3(-domeRel.x * 0.14, 1.0, -domeRel.y * 0.14));
    float swayAng = (n1 * 2.0 + n2) * 6.28318 + t * 0.35;
    float3 wind = float3(cos(swayAng), 0.15, sin(swayAng)) * (0.38 * turb);
    float nearSph = sphR > 0.02 ? exp(-max(distSph - sphR, 0.0) * 2.2) : 0.0;
    float3 sphPart = float3(outDir.x, -0.05, outDir.y) * (nearSph * 0.72);
    float3 dir = normalize(normal + wind + sphPart);

    float strandLen = (0.16 + 0.32 * ridge) * (0.55 + 0.85 * h2) * (1.0 + audioPush * 0.5);
    float3 tipP = rootP + dir * strandLen;

    // Camera ravvicinata quasi zenitale centrata sulla sfera nera: ciuffi pieni a schermo intero con orizzonte curvo in alto a destra!
    float3 camPos = float3(0.45, 3.15 - tilt * 0.45, -1.65);
    float pitch = 0.86 - tilt * 0.14;
    float cp = cos(pitch), sp = sin(pitch);
    float fov = 1.85;

    if (occludedBySphere(camPos, rootP, sphC, sphR * 0.96) || occludedBySphere(camPos, tipP, sphC, sphR * 0.96)) {
        return o;
    }
    float3 relR = rootP - camPos;
    float3 relT = tipP - camPos;
    float3 viewR = float3(relR.x, cp * relR.y + sp * relR.z, -sp * relR.y + cp * relR.z);
    float3 viewT = float3(relT.x, cp * relT.y + sp * relT.z, -sp * relT.y + cp * relT.z);
    if (viewR.z < 0.35 || viewT.z < 0.35) { return o; }

    float2 ndcR = float2(viewR.x * fov / (viewR.z * aspect), viewR.y * fov / viewR.z + 0.32);
    float2 ndcT = float2(viewT.x * fov / (viewT.z * aspect), viewT.y * fov / viewT.z + 0.32);
    if (max(abs(ndcR.x), abs(ndcT.x)) > 1.12 || max(abs(ndcR.y), abs(ndcT.y)) > 1.12) { return o; }

    float edgeFade = smoothstep(5.6, 4.3, rad);
    float tipShade = mix(0.06, 1.55 + 0.85 * ridge, isTip);
    float lum = tipShade * (0.30 + 0.70 * ridge) * (0.55 + 0.45 * h3) * edgeFade;
    lum *= brightnessOf(u.p1.x) * (1.0 + audioPush * 0.45) * u.extra.y;

    o.pos = float4(mix(ndcR, ndcT, isTip), 0.0, 1.0);
    o.col = palG(ridge * 0.6 + isTip * 0.3, u.extra.x, u.p1.z, u.p1.w) * half(lum);
    return o;
}

fragment half4 gen_tide_strands(StrandOut in [[stage_in]]) {
    return half4(in.col, 0.0h);
}

// ---------- Sfera di punti (nuvola 3D hardware di fino a 120.000 point-sprites stile TouchDesigner, riferimento 5) ----------
// p0 = (punti, velocità, dimensione, raggio), p1 = (luminosità, reattività, saturazione, gradiente),
// p2 = (fascia vuota, dispersione, inclinazione, sposta X), p3 = (sposta Y, stile colore)

vertex PointOut vsphere(uint vid [[vertex_id]], constant U& u [[buffer(0)]]) {
    PointOut o;
    o.pos = float4(2.0, 2.0, 0.0, 1.0);
    o.ptSize = 1.0;
    o.col = half3(0.0h);

    uint rng = pcg(vid + 4219u);
    float h0 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h1 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h2 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h3 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h4 = float(rng) * (1.0 / 4294967296.0);

    float aspect = u.resTime.x / u.resTime.y;
    float resScale = max(u.resTime.y / 1080.0, 0.75);
    float t = u.phase.x;

    // Distribuzione sferica Monte-Carlo pura: nuvola scintillante di punti discreti senza pieghe artificiali.
    float yRaw = h0 * 2.0 - 1.0;
    float phi = h1 * 6.2831853;
    float gap = u.p2.x;
    float sgnY = yRaw >= 0.0 ? 1.0 : -1.0;
    float ay = max(abs(yRaw), 1e-4);
    float y = sgnY * mix(ay, pow(ay, 1.0 - gap * 0.74), gap);
    float ringR = sqrt(max(1.0 - y * y, 0.0));
    float3 sp = float3(cos(phi) * ringR, y, sin(phi) * ringR);

    float scatter = u.p2.y;
    float audioPulse = (u.audio.x * 0.16 + u.resTime.w * 0.12) * u.p1.y;
    float3 jitter3 = (float3(h2, h3, h4) - 0.5) * (0.045 + scatter * 0.28);
    float3 drift = curl3(sp * 1.2, t * 0.55) * (0.008 + scatter * 0.028);
    sp = normalize(sp + drift) * (1.0 + (h2 - 0.5) * (0.04 + scatter * 0.14) + audioPulse) + jitter3 * 0.35;

    float ry = t * 0.45;
    float cy = cos(ry), sy = sin(ry);
    sp = float3(cy * sp.x + sy * sp.z, sp.y, -sy * sp.x + cy * sp.z);

    float rx = (u.p2.z - 0.5) * 3.14159;
    float cx = cos(rx), sx = sin(rx);
    sp = float3(sp.x, cx * sp.y - sx * sp.z, sx * sp.y + cx * sp.z);

    float camZ = 2.85;
    float persp = 2.05 / max(camZ - sp.z, 0.5);
    float radius = 0.24 + u.p0.w * 0.68;
    float2 center = float2((u.p2.w - 0.5) * 2.0 * aspect, (u.p3.x - 0.5) * 2.0);
    float2 screenP = sp.xy * radius * persp + center;
    float2 ndc = float2(screenP.x / aspect, screenP.y);
    if (abs(ndc.x) > 1.05 || abs(ndc.y) > 1.05) { return o; }

    float absY = saturate(abs(y));
    float poleProb = mix(1.0, pow(absY, 1.85), gap);
    if (h4 > poleProb * 0.92 + 0.05) { return o; }

    float zFade = smoothstep(-1.15, 1.05, sp.z) * 0.62 + 0.38;
    float twinkle = 0.42 + 0.78 * pow(h3, 1.4);
    float crownBoost = 0.7 + 0.85 * pow(absY, 2.2);
    float lum = zFade * twinkle * crownBoost * 0.92 * brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.45) * u.extra.y;
    if (lum < 0.005) { return o; }

    float yNorm = y * 0.5 + 0.5;
    int colMode = int(floor(u.p3.y + 0.5));
    half3 c;
    if (colMode == 0) {
        float upper = smoothstep(0.46, 0.58, yNorm);
        half3 topBase = palG(0.48 + (h2 - 0.5) * 0.22, u.extra.x, u.p1.z, u.p1.w);
        half3 topHot = mix(topBase, half3(1.0h, 0.93h, 0.84h), half(smoothstep(0.82, 1.0, yNorm) * 0.62));
        half3 botCol = mix(half3(0.88h, 0.92h, 0.98h), half3(1.0h), half(smoothstep(0.22, 0.0, yNorm) * 0.72));
        c = mix(botCol, topHot, half(upper));
    } else {
        c = palG(yNorm * 0.85 + h2 * 0.15, u.extra.x, u.p1.z, u.p1.w);
    }

    o.pos = float4(ndc, 0.0, 1.0);
    o.ptSize = clamp((1.5 + u.p0.z * 4.2) * (0.65 + 0.75 * h2) * (0.78 + 0.22 * persp) * resScale, 1.2, 7.5 * resScale);
    o.col = c * half(lum);
    return o;
}

fragment half4 gen_orbsphere(PointOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 q = pc * 2.0 - 1.0;
    float d2 = dot(q, q);
    if (d2 > 1.0) discard_fragment();
    float a = 1.0 - smoothstep(0.18, 1.0, d2);
    return half4(in.col * half(a), 0.0h);
}

// ---------- Reazione-Diffusione (simulazione Gray-Scott PDE su GPU stile TouchDesigner) ----------
// p0 = (regime, velocità, feed, kill), p1 = (luminosità, reattività audio, saturazione, gradiente),
// p2 = (scala, rilievo, contrasto, 0)

constexpr sampler sRD(filter::linear, address::repeat);

fragment float2 rd_seed(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<float> ntex [[texture(1)]]) {
    float shift = u.extra.z;
    // Semina organica piena su tutta la tela (nessuna forma geometrica artificiale).
    float n1 = fbm(in.uv * float2(11.0, 6.5) + float2(shift * 3.17, shift * 1.93), 4, ntex);
    float n2 = vnoise(in.uv * float2(32.0, 18.0) + float2(shift * 7.31, -shift * 4.19), ntex);
    float n3 = vnoise(in.uv * float2(64.0, 36.0) + float2(-shift * 5.1, shift * 9.7), ntex);
    float field = n1 * 0.55 + n2 * 0.30 + n3 * 0.15;
    float seed = smoothstep(0.49, 0.61, field);
    return float2(1.0 - seed * 0.5, seed * 0.30);
}

fragment float2 rd_step(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<float> state [[texture(0)]],
                        texture2d<float> ntex [[texture(1)]]) {
    float2 uv = in.uv;
    float2 texel = float2(1.0 / float(max(state.get_width(), 1u)),
                          1.0 / float(max(state.get_height(), 1u)));
    float2 c  = state.sample(sRD, uv).rg;
    float2 l  = state.sample(sRD, uv + float2(-texel.x,  0.0)).rg;
    float2 r  = state.sample(sRD, uv + float2( texel.x,  0.0)).rg;
    float2 t  = state.sample(sRD, uv + float2( 0.0,  texel.y)).rg;
    float2 b  = state.sample(sRD, uv + float2( 0.0, -texel.y)).rg;
    float2 tl = state.sample(sRD, uv + float2(-texel.x,  texel.y)).rg;
    float2 tr = state.sample(sRD, uv + float2( texel.x,  texel.y)).rg;
    float2 bl = state.sample(sRD, uv + float2(-texel.x, -texel.y)).rg;
    float2 br = state.sample(sRD, uv + float2( texel.x, -texel.y)).rg;

    float2 lap = (l + r + t + b) * 0.20 + (tl + tr + bl + br) * 0.05 - c;

    int regime = int(floor(u.p0.x * 3.0 + 0.5));
    float f = 0.0545;
    float k = 0.0620;
    if (regime == 1)      { f = 0.0290; k = 0.0570; }
    else if (regime == 2) { f = 0.0367; k = 0.0649; }
    else if (regime == 3) { f = 0.0140; k = 0.0450; }

    f = clamp(f + (u.p0.z - 0.5) * 0.020 + u.audio.x * u.p1.y * 0.0035, 0.008, 0.085);
    k = clamp(k + (u.p0.w - 0.5) * 0.011 - u.resTime.w * u.p1.y * 0.0025, 0.038, 0.072);

    float A = c.x;
    float B = c.y;
    float abb = A * B * B;
    float nA = clamp(A + (1.0 * lap.x - abb + f * (1.0 - A)), 0.0, 1.0);
    float nB = clamp(B + (0.5 * lap.y + abb - (k + f) * B), 0.0, 1.0);

    // Semina audio: sui transienti/beat inietta gocce chimiche di reagente B per mantenere viva la crescita.
    float inject = u.extra.w;
    if (inject > 0.01) {
        float aspect = u.resTime.x / max(u.resTime.y, 1.0);
        float tick = floor(u.resTime.z * 8.0 + u.phase.x * 2.0);
        float2 p1 = float2(hash21(float2(tick, 1.7)), hash21(float2(tick, 5.3)));
        float2 p2 = float2(hash21(float2(tick + 19.0, 3.1)), hash21(float2(tick + 19.0, 8.9)));
        float2 d1 = (uv - p1) * float2(aspect, 1.0);
        float2 d2 = (uv - p2) * float2(aspect, 1.0);
        float rad = 0.016 + inject * 0.022;
        float drop = max(smoothstep(rad, rad * 0.25, length(d1)),
                         smoothstep(rad, rad * 0.25, length(d2)));
        if (drop > 0.001) {
            float n = 0.65 + 0.35 * vnoise(uv * 28.0 + tick, ntex);
            nB = max(nB, 0.30 * drop * inject * n);
            nA = min(nA, mix(1.0, 0.52, drop * inject));
        }
    }
    return float2(nA, nB);
}

fragment half4 gen_reactionDiffusion(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                                     texture2d<float> state [[texture(0)]]) {
    float scale = 1.0 + u.p2.x * 1.8;
    float2 uv = (in.uv - 0.5) * scale + 0.5;
    float2 texel = float2(1.2 / float(max(state.get_width(), 1u)),
                          1.2 / float(max(state.get_height(), 1u)));

    float v  = state.sample(sRD, uv).g;
    float vl = state.sample(sRD, uv - float2(texel.x, 0.0)).g;
    float vr = state.sample(sRD, uv + float2(texel.x, 0.0)).g;
    float vt = state.sample(sRD, uv - float2(0.0, texel.y)).g;
    float vb = state.sample(sRD, uv + float2(0.0, texel.y)).g;

    float contrast = 2.6 + u.p2.z * 3.2;
    float vn = smoothstep(0.035, 0.035 + 1.0 / contrast, v);

    // Normale 3D scultorea dal gradiente del reagente B: rilievo organico stile TouchDesigner Normal + Phong.
    float relief = 3.5 + u.p2.y * 15.0;
    float2 grad = float2(vl - vr, vb - vt);
    float3 N = normalize(float3(grad * relief, 1.0));
    float3 L1 = normalize(float3(0.42, 0.56, 0.71));
    float3 L2 = normalize(float3(-0.62, -0.35, 0.55));
    float diff = max(dot(N, L1), 0.0) * 0.76 + max(dot(N, L2), 0.0) * 0.32;
    float spec = pow(max(dot(N, normalize(L1 + float3(0.0, 0.0, 1.0))), 0.0), 22.0);
    float ridge = saturate(length(grad) * 11.0);

    // Corpo pieno delle vene organiche (non solo contorni vuoti) + luce speculare morbida.
    float body = smoothstep(0.06, 0.82, vn);
    float shade = mix(0.28 + 0.72 * body, (0.28 + 0.76 * diff) * (0.45 + 0.55 * body) + ridge * 0.22, u.p2.y);
    half3 baseCol = palG(body * 0.72 + ridge * 0.28, u.extra.x, u.p1.z, u.p1.w);
    half3 col = baseCol * half(shade * vn) + mix(baseCol, half3(1.0h), 0.65h) * half(spec * u.p2.y * 0.58 * smoothstep(0.08, 0.32, vn));
    float audioLift = 1.0 + (u.audio.x * 0.25 + u.resTime.w * 0.35) * u.p1.y;
    col *= half(brightnessOf(u.p1.x) * audioLift);
    half op = half(u.extra.y);
    return half4(col * op, op);
}

// ---------- Plexus 3D (costellazione 3D hardware di nodi e connessioni stile TouchDesigner SOP/POP) ----------
// p0 = (nodi, velocità, distanza, dimensione punti), p1 = (luminosità, reattività, saturazione, gradiente),
// p2 = (forma, volume, turbolenza, rotazione), p3 = (opacità linee, 0, 0, 0)

float3 plexusNodePos(uint idx, constant U& u, thread float& seedOut) {
    uint rng = pcg(idx * 7919u + 1337u);
    float h0 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h1 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    float h2 = float(rng) * (1.0 / 4294967296.0); rng = pcg(rng);
    seedOut = float(rng) * (1.0 / 4294967296.0);

    int shape = int(floor(u.p2.x * 2.0 + 0.5));
    float3 p;
    if (shape == 0) {
        // Nuvola 3D volumetrica leggermente panoramica
        float y = h0 * 2.0 - 1.0;
        float phi = h1 * 6.2831853;
        float r = pow(h2, 0.38) * 1.12;
        float rr = sqrt(max(1.0 - y * y, 0.0));
        p = float3(cos(phi) * rr * 1.38, y * 0.92, sin(phi) * rr) * r;
    } else if (shape == 1) {
        // Sfera geodetica cava
        float y = h0 * 2.0 - 1.0;
        float phi = h1 * 6.2831853;
        float r = 0.94 + (h2 - 0.5) * 0.16;
        float rr = sqrt(max(1.0 - y * y, 0.0));
        p = float3(cos(phi) * rr, y, sin(phi) * rr) * r;
    } else {
        // Anello / toro orbitale 3D
        float maj = h0 * 6.2831853;
        float minA = h1 * 6.2831853;
        float tube = 0.22 + 0.24 * h2;
        float R = 0.98;
        p = float3((R + cos(minA) * tube) * cos(maj),
                   sin(minA) * tube,
                   (R + cos(minA) * tube) * sin(maj));
    }

    float t = u.phase.x;
    p += curl3(p * 0.95, t * 0.45) * (0.06 + u.p2.z * 0.42);
    float vol = (0.56 + u.p2.y * 1.04) * (1.0 + (u.audio.x * 0.22 + u.resTime.w * 0.15) * u.p1.y);
    p *= vol;

    float ry = u.phase.y + t * 0.10;
    float cy = cos(ry), sy = sin(ry);
    p = float3(cy * p.x + sy * p.z, p.y, -sy * p.x + cy * p.z);

    float rx = 0.28 + sin(t * 0.21) * 0.16;
    float cx = cos(rx), sx = sin(rx);
    p = float3(p.x, cx * p.y - sx * p.z, sx * p.y + cx * p.z);
    return p;
}

vertex StrandOut vplexus_lines(uint vid [[vertex_id]], constant U& u [[buffer(0)]]) {
    StrandOut o;
    o.pos = float4(2.0, 2.0, 0.0, 1.0);
    o.col = half3(0.0h);

    float lineStrength = u.p3.x;
    if (lineStrength < 0.005) { return o; }

    uint N = uint(clamp(40.0 + floor(u.p0.x * 200.0 + 0.5), 40.0, 240.0));
    uint pairId = vid >> 1u;
    uint endIdx = vid & 1u;

    uint i = uint(floor(0.5 * (1.0 + sqrt(1.0 + 8.0 * float(pairId)))));
    if (i > 0u && (i * (i - 1u)) / 2u > pairId) { i -= 1u; }
    if (((i + 1u) * i) / 2u <= pairId) { i += 1u; }
    if (i >= N) { return o; }
    uint j = pairId - (i * (i - 1u)) / 2u;

    float sI = 0.0, sJ = 0.0;
    float3 Pi = plexusNodePos(i, u, sI);
    float3 Pj = plexusNodePos(j, u, sJ);

    float vol = 0.56 + u.p2.y * 1.04;
    float maxDist = (0.22 + u.p0.z * 0.78) * vol * (1.0 + u.audio.x * u.p1.y * 0.28);
    float d = length(Pi - Pj);
    if (d > maxDist || d < 1e-4) { return o; }

    float camZ = 3.25;
    if (camZ - Pi.z < 0.45 || camZ - Pj.z < 0.45) { return o; }
    float aspect = u.resTime.x / max(u.resTime.y, 1.0);
    float perspI = 2.15 / (camZ - Pi.z);
    float perspJ = 2.15 / (camZ - Pj.z);
    float2 ndcI = float2(Pi.x * perspI / aspect, Pi.y * perspI);
    float2 ndcJ = float2(Pj.x * perspJ / aspect, Pj.y * perspJ);
    if (max(abs(ndcI.x), abs(ndcJ.x)) > 1.35 || max(abs(ndcI.y), abs(ndcJ.y)) > 1.35) { return o; }

    float3 P = (endIdx == 0u) ? Pi : Pj;
    float2 ndc = (endIdx == 0u) ? ndcI : ndcJ;
    float seed = (endIdx == 0u) ? sI : sJ;

    float edgeW = pow(saturate(1.0 - d / maxDist), 1.18);
    float zFade = smoothstep(-1.7, 1.5, P.z) * 0.62 + 0.38;
    float lum = edgeW * zFade * (0.38 + lineStrength * 1.85) * brightnessOf(u.p1.x) * (1.0 + u.resTime.w * u.p1.y * 0.45) * u.extra.y;
    half3 c = palG(0.45 + P.y * 0.32 + seed * 0.22, u.extra.x, u.p1.z, u.p1.w);
    c = mix(c, half3(1.0h), half(edgeW * 0.32));
    o.pos = float4(ndc, 0.0, 1.0);
    o.col = c * half(lum);
    return o;
}

fragment half4 gen_plexus_lines(StrandOut in [[stage_in]]) {
    return half4(in.col, 0.0h);
}

vertex PointOut vplexus_nodes(uint vid [[vertex_id]], constant U& u [[buffer(0)]]) {
    PointOut o;
    o.pos = float4(2.0, 2.0, 0.0, 1.0);
    o.ptSize = 1.0;
    o.col = half3(0.0h);

    float seed = 0.0;
    float3 P = plexusNodePos(vid, u, seed);
    float camZ = 3.25;
    if (camZ - P.z < 0.45) { return o; }
    float aspect = u.resTime.x / max(u.resTime.y, 1.0);
    float resScale = max(u.resTime.y / 1080.0, 0.75);
    float persp = 2.15 / (camZ - P.z);
    float2 ndc = float2(P.x * persp / aspect, P.y * persp);
    if (abs(ndc.x) > 1.1 || abs(ndc.y) > 1.1) { return o; }

    float zFade = smoothstep(-1.7, 1.5, P.z) * 0.60 + 0.40;
    float lum = zFade * (0.95 + 0.65 * seed) * brightnessOf(u.p1.x) * (1.0 + (u.audio.x * 0.25 + u.resTime.w * 0.55) * u.p1.y) * u.extra.y;
    half3 c = palG(0.45 + P.y * 0.32 + seed * 0.22, u.extra.x, u.p1.z, u.p1.w);
    c = mix(c, half3(1.0h), 0.42h);

    o.pos = float4(ndc, 0.0, 1.0);
    o.ptSize = clamp((3.8 + u.p0.w * 12.5) * (0.65 + 0.6 * seed) * (0.65 + 0.35 * persp) * resScale, 2.4, 24.0 * resScale);
    o.col = c * half(lum);
    return o;
}

fragment half4 gen_plexus_nodes(PointOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 q = pc * 2.0 - 1.0;
    float d2 = dot(q, q);
    if (d2 > 1.0) discard_fragment();
    float core = exp(-d2 * 5.2) * 1.15;
    float halo = (1.0 - smoothstep(0.05, 1.0, d2)) * 0.42;
    return half4(in.col * half(core + halo), 0.0h);
}

// Flash: lo stato (inviluppo, numero del flash, forza del colpo) arriva dalla CPU in u.phase.
// p0 = sorgente, soglia, durata, forma; p1 = luminosità, forza dal colpo, saturazione, gradiente;
// p2 = modo colore, morbidezza.
fragment half4 gen_flash(VOut in [[stage_in]], constant U& u [[buffer(0)]]) {
    float env = u.phase.x;
    if (env < 0.002) { return half4(0.0h); }
    float count = u.phase.y;
    float strength = u.phase.z;
    float soft = 0.02 + u.p2.y * 0.6;
    int shape = int(floor(u.p0.w * 3.0 + 0.5));
    float2 p = centered(in.uv, u.resTime);
    float aspect = u.resTime.x / u.resTime.y;
    float mask = 1.0;
    if (shape == 1) {
        float r = 0.25 + (1.0 - env) * 0.9;
        mask = 1.0 - smoothstep(r - soft, r + soft * 0.5, length(p));
    } else if (shape == 2) {
        float2 e = float2(aspect, 1.0) - abs(p);
        float d = min(e.x, e.y);
        mask = 1.0 - smoothstep(0.0, 0.08 + soft * 1.4, d);
    } else if (shape == 3) {
        float n = 3.0 + floor(hash21(float2(count, 3.1)) * 6.0);
        float band = floor(in.uv.y * n);
        float on = step(0.45, hash21(float2(band, count)));
        float edge = abs(fract(in.uv.y * n) - 0.5) * 2.0;
        mask = on * (1.0 - smoothstep(1.0 - soft * 1.5, 1.0, edge));
    }
    int mode = int(floor(u.p2.x * 2.0 + 0.5));
    float t = 0.5;
    if (mode == 1) { t = fract(count * 0.618034); }
    if (mode == 2) { t = strength; }
    half3 c = palG(t, u.extra.x, 1.0, mode == 0 ? 0.0 : max(u.p1.w, 0.15));
    c /= max(max(c.r, c.g), max(c.b, 0.001h));
    half3 col = mix(half3(1.0h), c, half(mode == 0 ? u.p1.z : max(u.p1.z, 0.6)));
    half k = half(env * mix(1.0, strength, u.p1.y) * brightnessOf(u.p1.x) * mask * u.extra.y);
    return half4(col * k, saturate(k));
}

// Immagine importata. p0 = zoom, rotazione, posizione x, y; p1 = luminosità, reattività, saturazione, tinta;
// p2 = adatta (riempi/intera), rotazione continua (in u.phase.y), ripeti, contrasto. u.extra.w = proporzioni (0 = nessuna).
constexpr sampler sImg(filter::linear, mip_filter::linear, address::clamp_to_zero);
constexpr sampler sImgRep(filter::linear, mip_filter::linear, address::mirrored_repeat);

fragment half4 gen_image(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> img [[texture(0)]]) {
    float ia = u.extra.w;
    if (ia <= 0.0) { return half4(0.0h); }
    float aspect = u.resTime.x / u.resTime.y;
    float2 p = centered(in.uv, u.resTime);
    p -= float2((u.p0.z - 0.5) * 2.0 * aspect, (u.p0.w - 0.5) * 2.0);
    float ang = (u.p0.y - 0.5) * 6.28318 + u.phase.y;
    float cs = cos(ang), sn = sin(ang);
    p = float2(cs * p.x + sn * p.y, -sn * p.x + cs * p.y);
    float zv = u.p0.x;
    float zoom = (zv <= 0.5 ? zv * 2.0 : pow(8.0, (zv - 0.5) * 2.0)) * (1.0 + u.p1.y * (u.audio.x * 0.25 + u.resTime.w * 0.12));
    if (zoom < 0.001) { return half4(0.0h); }
    p /= zoom;
    float k = u.p2.x > 0.5 ? min(1.0, aspect / ia) : max(1.0, aspect / ia);
    float2 st = float2(p.x / (ia * k) * 0.5 + 0.5, 0.5 - p.y / k * 0.5);
    half4 c = u.p2.z > 0.5 ? img.sample(sImgRep, st) : img.sample(sImg, st);
    half3 col = c.a > 0.001h ? c.rgb / c.a : half3(0.0h);
    half l = dot(col, half3(0.299h, 0.587h, 0.114h));
    col = mix(half3(l), col, half(u.p1.z * 2.0));
    half3 tint = pal(0.5, u.extra.x, 1.0);
    col = mix(col, l * tint * 1.6h, half(u.p1.w));
    col = (col - 0.5h) * half(0.5 + u.p2.w * 1.5) + 0.5h;
    col = max(col, 0.0h) * half((0.3 + u.p1.x * 1.4) * (1.0 + u.resTime.w * u.p1.y * 0.4));
    half a = c.a * half(u.extra.y);
    return half4(col * a, a);
}

// ---------- fusione dei livelli e degli Oneshot ----------

half3 applyBlend(half3 b, half3 l, half la, half op, int mode) {
    half3 r;
    if (mode == 1)      r = b + l;
    else if (mode == 2) r = b + l * (1.0h - saturate(b)); // Screen (HDR-safe)
    else if (mode == 3) r = b * l;
    else if (mode == 4) r = abs(b - l);
    else                r = l + b * (1.0h - la);
    return mix(b, r, op * (mode == 3 ? la : 1.0h));
}

fragment half4 blend_layer(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                           texture2d<half> base [[texture(0)]], texture2d<half> layer [[texture(1)]]) {
    half3 b = base.sample(sLin, in.uv).rgb;
    half4 lt = layer.sample(sLin, in.uv);
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, lt.rgb, saturate(lt.a), half(u.extra.y), mode), 1.0h);
}

// ---------- effetti (texture 0 = immagine, texture 1 = fotogramma precedente o bagliore) ----------

fragment half4 fx_feedback(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                           texture2d<half> src [[texture(0)]], texture2d<half> prev [[texture(1)]]) {
    half3 c = src.sample(sLin, in.uv).rgb;
    float k = u.extra.w * 60.0;
    float aspect = u.resTime.x / u.resTime.y;
    float2 p = in.uv - 0.5;
    p.x *= aspect;
    float zoom = pow(1.0 - (u.p0.y - 0.5) * 0.08, k);
    p = rot(-(u.p0.z - 0.5) * 0.1 * k) * p * zoom;
    p.x /= aspect;
    half3 pc = clamp(prev.sample(sLin, p + 0.5).rgb, 0.0h, 4.0h);
    if (u.p0.w > 0.001) {
        half3 h = rgb2hsv(pc);
        h.x = fract(h.x + half(u.p0.w * 0.05 * k));
        pc = hsv2rgb(h);
    }
    half keep = half(pow(clamp(u.p0.x, 0.0, 1.0) * 0.97, k));
    return half4(max(c, pc * keep), 1.0h);
}

// Motion blur leggerissimo: Temporale (2 letture, media esponenziale a otturatore) / Radiale / Lineare (6 campioni FP16).
fragment half4 fx_motionBlur(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                             texture2d<half> src [[texture(0)]], texture2d<half> prev [[texture(1)]]) {
    float amt = saturate(u.p0.x * (1.0 + u.audio.x * u.p0.w * 0.8));
    if (amt < 0.002) {
        return half4(src.sample(sLin, in.uv).rgb, 1.0h);
    }
    int mode = int(floor(u.p0.y * 2.0 + 0.5));
    if (mode == 0) {
        half3 c = src.sample(sLin, in.uv).rgb;
        if (u.extra.x < 0.5) { return half4(c, 1.0h); }
        half3 pc = prev.sample(sLin, in.uv).rgb;
        float k = u.extra.w * 60.0;
        float baseKeep = amt * (0.65 + 0.29 * amt);
        half keep = half(pow(clamp(baseKeep, 0.0, 0.95), k));
        return half4(mix(c, pc, keep), 1.0h);
    } else if (mode == 1) {
        float2 dir = (in.uv - 0.5) * amt * 0.14;
        half3 acc = src.sample(sLin, in.uv).rgb * 0.28h;
        acc += src.sample(sLin, in.uv - dir * 0.2).rgb * 0.23h;
        acc += src.sample(sLin, in.uv - dir * 0.4).rgb * 0.18h;
        acc += src.sample(sLin, in.uv - dir * 0.6).rgb * 0.14h;
        acc += src.sample(sLin, in.uv - dir * 0.8).rgb * 0.10h;
        acc += src.sample(sLin, in.uv - dir).rgb * 0.07h;
        return half4(acc, 1.0h);
    } else {
        float ang = u.p0.z * 6.28318;
        float aspect = u.resTime.x / u.resTime.y;
        float2 dir = float2(cos(ang) / aspect, sin(ang)) * amt * 0.065;
        half3 acc = (src.sample(sLin, in.uv + dir * 0.2).rgb + src.sample(sLin, in.uv - dir * 0.2).rgb) * 0.25h;
        acc += (src.sample(sLin, in.uv + dir * 0.6).rgb + src.sample(sLin, in.uv - dir * 0.6).rgb) * 0.16h;
        acc += (src.sample(sLin, in.uv + dir).rgb + src.sample(sLin, in.uv - dir).rgb) * 0.09h;
        return half4(acc, 1.0h);
    }
}

// Slit-Scan temporale: campiona un ring buffer GPU 3D (texture2d_array) con mappa di ritardo fluida.
// p0 = (profondità, mappa, scala, velocità), p1 = (reattività audio, mix, 0, 0)
// extra = (writeIdx, capacity, validCount, frameDt)

fragment half4 fx_slitscan_copy(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                                texture2d<half> src [[texture(0)]]) {
    float2 px = 0.5 / max(u.resTime.xy, float2(1.0));
    half3 s = (src.sample(sLin, in.uv + float2(-px.x, -px.y)).rgb +
               src.sample(sLin, in.uv + float2( px.x, -px.y)).rgb +
               src.sample(sLin, in.uv + float2(-px.x,  px.y)).rgb +
               src.sample(sLin, in.uv + float2( px.x,  px.y)).rgb) * 0.25h;
    return half4(s, 1.0h);
}

fragment half4 fx_slitscan(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                           texture2d_array<half> hist [[texture(0)]],
                           texture2d<float> ntex [[texture(1)]],
                           texture2d<half> src [[texture(2)]]) {
    half3 orig = src.sample(sLin, in.uv).rgb;
    float mixAmt = u.p1.y;
    float maxDelay = max(u.extra.z - 1.0, 0.0);
    if (mixAmt < 0.002 || maxDelay < 0.5) { return half4(orig, 1.0h); }

    int mode = int(floor(u.p0.y * 3.0 + 0.5));
    float sFreq = 0.5 + u.p0.z * 5.0;
    float ph = u.phase.x;
    float m = 0.0;
    if (mode == 0) {
        m = 0.5 - 0.5 * cos((in.uv.x * sFreq - ph * 0.22) * 6.2831853);
    } else if (mode == 1) {
        m = 0.5 - 0.5 * cos((in.uv.y * sFreq - ph * 0.22) * 6.2831853);
    } else if (mode == 2) {
        float r = length(centered(in.uv, u.resTime));
        m = 0.5 - 0.5 * cos((r * (0.55 + u.p0.z * 3.8) - ph * 0.28) * 6.2831853);
    } else {
        float2 q = in.uv * (1.8 + u.p0.z * 5.5);
        float n = fbm(q + float2(ph * 0.16, -ph * 0.12), 3, ntex);
        m = smoothstep(0.18, 0.82, n);
    }

    float depth = saturate(u.p0.x * (1.0 + (u.audio.x * 0.45 + u.resTime.w * 0.35) * u.p1.x));
    float delayF = clamp(m * depth * maxDelay, 0.0, maxDelay);

    uint cap = max(uint(u.extra.y + 0.5), 1u);
    uint wIdx = uint(u.extra.x + 0.5);
    uint d0 = uint(floor(delayF));
    uint d1 = min(d0 + 1u, uint(maxDelay));
    float frac = fract(delayF);

    uint s0 = (wIdx + cap - (d0 % cap)) % cap;
    uint s1 = (wIdx + cap - (d1 % cap)) % cap;

    half3 c0 = (d0 == 0u) ? orig : hist.sample(sLin, in.uv, s0).rgb;
    half3 c1 = (d1 == 0u) ? orig : hist.sample(sLin, in.uv, s1).rgb;
    half3 outCol = mix(c0, c1, half(frac));
    return half4(mix(orig, outCol, half(mixAmt)), 1.0h);
}

// Mosaico a tessere di vetro rifrattivo: ogni cella sposta, ingrandisce e disperde leggermente l'immagine.
// p0 = (tessere, spostamento, lente, dispersione), p1 = (movimento, reattività audio, mix)
fragment half4 fx_mosaic(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> src [[texture(0)]]) {
    half3 orig = src.sample(sLin, in.uv).rgb;
    float mixAmt = u.p1.z;
    if (mixAmt < 0.002) { return half4(orig, 1.0h); }
    float aspect = u.resTime.x / u.resTime.y;
    float rows = 6.0 + u.p0.x * 54.0;
    float2 grid = float2(max(2.0, floor(rows * aspect + 0.5)), floor(rows + 0.5));
    float2 cellUV = in.uv * grid;
    float2 id = floor(cellUV);
    float2 local = fract(cellUV) - 0.5;

    float t = u.phase.x;
    float h1 = hash21(id + 1.37);
    float h2 = hash21(id + 7.91);
    float h3 = hash21(id + 13.43);
    float2 drift = float2(sin(t + h1 * 6.28318), cos(t * 0.87 + h2 * 6.28318));
    float2 jitter = mix(float2(h1, h2) * 2.0 - 1.0, drift, 0.55);

    float audioBoost = 1.0 + (u.audio.x * 0.7 + u.resTime.w * 0.6) * u.p1.y * 1.8;
    float shift = u.p0.y * 2.4 * audioBoost;
    float lens = mix(1.35, 0.30, u.p0.z);
    float tileScale = lens * (0.88 + h3 * 0.24);

    float2 tileCenter = (id + 0.5) / grid;
    float2 sampleUV = tileCenter + (local * tileScale) / grid + jitter * (shift / grid);

    float disp = u.p0.w * 0.45 * audioBoost;
    half3 m;
    if (disp > 0.002) {
        float edge = max(abs(local.x), abs(local.y));
        float2 ca = (local * 1.2 + jitter * 0.35) * (disp * (0.45 + edge * 1.35) / grid);
        m = half3(src.sample(sLin, sampleUV + ca).r,
                  src.sample(sLin, sampleUV).g,
                  src.sample(sLin, sampleUV - ca).b);
    } else {
        m = src.sample(sLin, sampleUV).rgb;
    }

    float seam = smoothstep(0.42, 0.5, max(abs(local.x), abs(local.y)));
    m *= half(1.0 - seam * 0.08 * saturate(u.p0.y + u.p0.z));
    return half4(mix(orig, m, half(mixAmt)), 1.0h);
}

fragment half4 fx_kaleido(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                          texture2d<half> src [[texture(0)]]) {
    float aspect = u.resTime.x / u.resTime.y;
    float2 p = in.uv - 0.5;
    p.x *= aspect;
    float n = 2.0 + floor(u.p0.x * 14.0);
    float seg = 6.28318 / n;
    float a = atan2(p.y, p.x) - u.phase.y;
    float r = length(p) * (0.5 + u.p0.z * 1.5);
    a = fmod(a + 100.0 * seg, seg);
    a = abs(a - seg * 0.5);
    float2 q = float2(cos(a), sin(a)) * r;
    q.x /= aspect;
    half3 k = src.sample(sRep, q + 0.5).rgb;
    half3 c = src.sample(sLin, in.uv).rgb;
    return half4(mix(c, k, half(u.p0.w)), 1.0h);
}

fragment half4 fx_mirror(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> src [[texture(0)]]) {
    float2 uv = in.uv;
    if (u.p0.x < 0.34)      uv.x = 0.5 - abs(uv.x - 0.5);
    else if (u.p0.x < 0.67) uv.y = 0.5 - abs(uv.y - 0.5);
    else                    uv = 0.5 - abs(uv - 0.5);
    half3 m = src.sample(sLin, uv).rgb;
    half3 c = src.sample(sLin, in.uv).rgb;
    return half4(mix(c, m, half(u.p0.y)), 1.0h);
}

fragment half4 fx_chroma(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> src [[texture(0)]]) {
    float ang = u.p0.y * 6.28318;
    float2 dir = float2(cos(ang), sin(ang));
    float amt = u.p0.x * 0.02 * (1.0 + u.audio.x * u.p0.z * 3.0);
    float2 off = dir * amt + (in.uv - 0.5) * amt * 0.5;
    half r = src.sample(sLin, in.uv + off).r;
    half g = src.sample(sLin, in.uv).g;
    half b = src.sample(sLin, in.uv - off).b;
    return half4(r, g, b, 1.0h);
}

fragment half4 fx_glitch(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> src [[texture(0)]]) {
    float react = u.p0.w;
    float env = u.phase.y;
    float amt = u.p0.x * ((1.0 - react) + env * react * 2.0);
    if (amt < 0.002) {
        return half4(src.sample(sLin, in.uv).rgb, 1.0h);
    }
    float t = floor(u.phase.x);
    float rows = 4.0 + floor(u.p0.y * 40.0);
    float row = floor(in.uv.y * rows);
    float2 uv = in.uv;
    if (hash21(float2(row, t)) < amt * 0.6) {
        uv.x += (hash21(float2(row, t + 1.7)) - 0.5) * 0.2 * amt;
    }
    float splitGate = step(0.7 - env * react * 0.5, hash21(float2(t, 3.3)));
    float split = amt * 0.015 * splitGate;
    half3 c = half3(src.sample(sLin, uv + float2(split, 0.0)).r,
                    src.sample(sLin, uv).g,
                    src.sample(sLin, uv - float2(split, 0.0)).b);
    float2 blk = floor(in.uv * float2(rows * 0.5, rows * 0.3));
    if (hash21(blk + t) < amt * 0.05) c = 1.0h - saturate(c);
    return half4(c, 1.0h);
}

// Dither ordinato (Bayer 4x4 / 8x8 analitico) e ASCII art in tempo reale con atlante glifi GPU.
// p0 = (modalità, scala, livelli, contrasto), p1 = (colore, tonalità, mix, 0)

float bayer2(uint2 p) {
    return float(((p.x ^ p.y) & 1u) * 2u + (p.y & 1u));
}

float bayer4(uint2 p) {
    float v = 4.0 * bayer2(p & 1u) + bayer2((p >> 1u) & 1u);
    return (v + 0.5) * (1.0 / 16.0);
}

float bayer8(uint2 p) {
    float v = 16.0 * bayer2(p & 1u) + 4.0 * bayer2((p >> 1u) & 1u) + bayer2((p >> 2u) & 1u);
    return (v + 0.5) * (1.0 / 64.0);
}

fragment half4 fx_dither(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> src [[texture(0)]],
                         texture2d<float> asciiAtlas [[texture(1)]]) {
    half3 orig = src.sample(sLin, in.uv).rgb;
    float mixAmt = u.p1.z;
    if (mixAmt < 0.002) { return half4(orig, 1.0h); }

    int mode = int(floor(u.p0.x * 2.0 + 0.5));
    int colMode = int(floor(u.p1.x * 2.0 + 0.5));
    half3 tint = pal(0.5, u.p1.y, 0.92);
    tint /= max(max(tint.r, tint.g), max(tint.b, 0.001h));

    float resScale = max(u.resTime.y / 1080.0, 0.5);
    half3 outCol;

    if (mode < 2) {
        float pxSize = max(1.0, floor((1.0 + u.p0.y * 11.0) * resScale + 0.5));
        float2 cellIdx = floor(in.uv * u.resTime.xy / pxSize);
        float2 cellCenter = (cellIdx + 0.5) * pxSize / u.resTime.xy;
        half3 samp;
        if (pxSize > 2.5) {
            float2 off = (pxSize * 0.25) / u.resTime.xy;
            samp = (src.sample(sLin, cellCenter + float2(-off.x, -off.y)).rgb +
                    src.sample(sLin, cellCenter + float2( off.x, -off.y)).rgb +
                    src.sample(sLin, cellCenter + float2(-off.x,  off.y)).rgb +
                    src.sample(sLin, cellCenter + float2( off.x,  off.y)).rgb) * 0.25h;
        } else {
            samp = src.sample(sLin, cellCenter).rgb;
        }
        float con = 0.65 + u.p0.w * 1.9;
        half3 c = saturate((samp - 0.5h) * half(con) + 0.5h);
        float th = (mode == 0) ? bayer4(uint2(cellIdx)) : bayer8(uint2(cellIdx));
        float steps = max(1.0, floor(1.0 + u.p0.z * 10.0 + 0.5));
        if (colMode == 0) {
            outCol = floor(c * half(steps) + half(th)) / half(steps);
        } else {
            half l = dot(c, half3(0.299h, 0.587h, 0.114h));
            half ql = floor(l * half(steps) + half(th)) / half(steps);
            outCol = (colMode == 1) ? half3(ql) : tint * ql;
        }
    } else {
        float cellH = max(8.0, floor((10.0 + u.p0.y * 26.0) * resScale + 0.5));
        float cellW = max(5.0, floor(cellH * 0.62 + 0.5));
        float2 cellSz = float2(cellW, cellH);
        float2 px = in.uv * u.resTime.xy;
        float2 cellIdx = floor(px / cellSz);
        float2 local = fract(px / cellSz);
        float2 cellCenter = (cellIdx + 0.5) * cellSz / u.resTime.xy;
        float2 off = (cellSz * 0.30) / u.resTime.xy;

        // Griglia 3x3 nella cella + leggero peak boost: anche particelle sottili accendono i glifi senza buchi.
        half3 acc = half3(0.0h);
        half3 peak = half3(0.0h);
        for (int gy = -1; gy <= 1; gy++) {
            for (int gx = -1; gx <= 1; gx++) {
                half3 s = src.sample(sLin, cellCenter + float2(float(gx) * off.x, float(gy) * off.y)).rgb;
                acc += s;
                peak = max(peak, s);
            }
        }
        half3 samp = mix(acc * (1.0h / 9.0h), peak, 0.35h);

        float con = 0.70 + u.p0.w * 2.0;
        half3 c = saturate((samp - 0.5h) * half(con) + 0.5h);
        float l = pow(saturate(float(dot(c, half3(0.299h, 0.587h, 0.114h)))), 0.80);
        float nGlyphs = clamp(2.0 + floor(u.p0.z * 10.0 + 0.5), 2.0, 12.0);
        float stepVal = floor(l * (nGlyphs - 1.0) + 0.5) / max(nGlyphs - 1.0, 1.0);
        float glyphIdx = floor(stepVal * 11.0 + 0.5);
        float gMask = asciiAtlas.sample(sLin, float2((glyphIdx + clamp(local.x, 0.02, 0.98)) / 12.0, local.y)).r;

        if (colMode == 0) {
            half mx = max(max(c.r, c.g), max(c.b, 0.16h));
            half3 vivid = c / mx * half(0.42 + 0.88 * l);
            outCol = vivid * half(gMask);
        } else if (colMode == 1) {
            outCol = half3(gMask * (0.48 + 0.72 * l));
        } else {
            outCol = tint * half(gMask * (0.50 + 0.78 * l));
        }
    }

    return half4(mix(orig, outCol, half(mixAmt)), 1.0h);
}

// Bagliore multi-scala (1/4 + 1/16 risoluzione): alone netto vicino + diffusione ampissima senza bande.
fragment half4 fx_glow_extract(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                               texture2d<half> src [[texture(0)]]) {
    float2 px = 1.0 / u.resTime.xy;
    // Media di 4 campioni bilineari per coprire l'intero blocco 4x4 senza aliasing.
    half3 s = (src.sample(sLin, in.uv + float2(-px.x, -px.y)).rgb +
               src.sample(sLin, in.uv + float2( px.x, -px.y)).rgb +
               src.sample(sLin, in.uv + float2(-px.x,  px.y)).rgb +
               src.sample(sLin, in.uv + float2( px.x,  px.y)).rgb) * 0.25h;
    float t0 = u.p0.z * 0.9;
    float l = float(dot(s, half3(0.299h, 0.587h, 0.114h)));
    float knee = 0.2 * smoothstep(0.0, 0.08, u.p0.z);
    float m = knee < 0.001 ? 1.0 : smoothstep(t0, t0 + knee, l);
    return half4(s * half(m), 1.0h);
}

fragment half4 fx_glow_blur_h(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                              texture2d<half> src [[texture(0)]]) {
    float rad = (0.6 + u.p0.y * 5.0) * (u.resTime.y / 1080.0);
    float2 step = float2(rad / max(u.resTime.x * 0.25, 1.0), 0.0);
    half3 acc = src.sample(sLin, in.uv).rgb * 0.227027h;
    acc += (src.sample(sLin, in.uv + step * 1.384615).rgb + src.sample(sLin, in.uv - step * 1.384615).rgb) * 0.316216h;
    acc += (src.sample(sLin, in.uv + step * 3.230769).rgb + src.sample(sLin, in.uv - step * 3.230769).rgb) * 0.070270h;
    return half4(acc, 1.0h);
}

fragment half4 fx_glow_blur_v(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                              texture2d<half> src [[texture(0)]]) {
    float rad = (0.6 + u.p0.y * 5.0) * (u.resTime.y / 1080.0);
    float2 step = float2(0.0, rad / max(u.resTime.y * 0.25, 1.0));
    half3 acc = src.sample(sLin, in.uv).rgb * 0.227027h;
    acc += (src.sample(sLin, in.uv + step * 1.384615).rgb + src.sample(sLin, in.uv - step * 1.384615).rgb) * 0.316216h;
    acc += (src.sample(sLin, in.uv + step * 3.230769).rgb + src.sample(sLin, in.uv - step * 3.230769).rgb) * 0.070270h;
    return half4(acc, 1.0h);
}

fragment half4 fx_glow_down(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                            texture2d<half> src [[texture(0)]]) {
    float2 px = 1.0 / max(u.resTime.xy * 0.25, float2(1.0));
    half3 s = (src.sample(sLin, in.uv + float2(-px.x, -px.y)).rgb +
               src.sample(sLin, in.uv + float2( px.x, -px.y)).rgb +
               src.sample(sLin, in.uv + float2(-px.x,  px.y)).rgb +
               src.sample(sLin, in.uv + float2( px.x,  px.y)).rgb) * 0.25h;
    return half4(s, 1.0h);
}

fragment half4 fx_glow_wide_h(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                              texture2d<half> src [[texture(0)]]) {
    float rad = (0.7 + u.p0.y * 4.5) * (u.resTime.y / 1080.0);
    float2 step = float2(rad / max(u.resTime.x * 0.0625, 1.0), 0.0);
    half3 acc = src.sample(sLin, in.uv).rgb * 0.1538h;
    acc += (src.sample(sLin, in.uv + step * 1.42).rgb + src.sample(sLin, in.uv - step * 1.42).rgb) * 0.2218h;
    acc += (src.sample(sLin, in.uv + step * 3.32).rgb + src.sample(sLin, in.uv - step * 3.32).rgb) * 0.1310h;
    acc += (src.sample(sLin, in.uv + step * 5.24).rgb + src.sample(sLin, in.uv - step * 5.24).rgb) * 0.0532h;
    acc += (src.sample(sLin, in.uv + step * 7.18).rgb + src.sample(sLin, in.uv - step * 7.18).rgb) * 0.0171h;
    return half4(acc, 1.0h);
}

fragment half4 fx_glow_wide_v(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                              texture2d<half> src [[texture(0)]]) {
    float rad = (0.7 + u.p0.y * 4.5) * (u.resTime.y / 1080.0);
    float2 step = float2(0.0, rad / max(u.resTime.y * 0.0625, 1.0));
    half3 acc = src.sample(sLin, in.uv).rgb * 0.1538h;
    acc += (src.sample(sLin, in.uv + step * 1.42).rgb + src.sample(sLin, in.uv - step * 1.42).rgb) * 0.2218h;
    acc += (src.sample(sLin, in.uv + step * 3.32).rgb + src.sample(sLin, in.uv - step * 3.32).rgb) * 0.1310h;
    acc += (src.sample(sLin, in.uv + step * 5.24).rgb + src.sample(sLin, in.uv - step * 5.24).rgb) * 0.0532h;
    acc += (src.sample(sLin, in.uv + step * 7.18).rgb + src.sample(sLin, in.uv - step * 7.18).rgb) * 0.0171h;
    return half4(acc, 1.0h);
}

fragment half4 fx_glow_combine(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                               texture2d<half> src [[texture(0)]],
                               texture2d<half> glowNear [[texture(1)]],
                               texture2d<half> glowFar [[texture(2)]]) {
    half3 c = src.sample(sLin, in.uv).rgb;
    half3 gNear = glowNear.sample(sLin, in.uv).rgb;
    half3 gFar  = glowFar.sample(sLin, in.uv).rgb;
    float x = u.p0.x;
    float gain = x * 1.8 + x * x * x * 10.2;
    float spread = u.p0.y;
    half3 g = gNear * half(0.9 - spread * 0.25) + gFar * half(0.2 + spread * 1.65);
    return half4(c + g * half(gain), 1.0h);
}

fragment half4 fx_color(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<half> src [[texture(0)]]) {
    half3 c = src.sample(sLin, in.uv).rgb;
    c *= half(pow(2.0, (u.p1.x - 0.5) * 4.0));
    half3 h = rgb2hsv(max(c, 0.0h));
    h.x = fract(h.x + half(u.p0.x));
    h.y = saturate(h.y * half(u.p0.y * 2.0));
    c = hsv2rgb(h);
    c = (c - 0.5h) * half(0.5 + u.p0.z * 1.5) + 0.5h;
    c *= half(1.0 - u.p0.w * smoothstep(0.2, 0.8, length(in.uv - 0.5) * 1.2));
    return half4(max(c, 0.0h), 1.0h);
}

// ---------- master Oneshot (comandati da tastiera, sempre sopra a tutto) ----------
// u.extra = (tonalità, opacità, metodo di fusione, 0)
// u.phase = (inviluppo, progresso 0...1, conteggio attivazioni, tempo trascorso)

fragment half4 os_flash(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<half> src [[texture(0)]]) {
    half3 b = src.sample(sLin, in.uv).rgb;
    float env = u.phase.x;
    if (env < 0.001) { return half4(b, 1.0h); }
    int shape = int(floor(u.p0.y * 3.0 + 0.5));
    float soft = 0.03 + u.p1.x * 0.65;
    float2 p = centered(in.uv, u.resTime);
    float aspect = u.resTime.x / u.resTime.y;
    float mask = 1.0;
    if (shape == 1) {
        float r = 0.2 + (1.0 - env) * length(float2(aspect, 1.0));
        mask = 1.0 - smoothstep(r - soft, r + soft * 0.5, length(p));
    } else if (shape == 2) {
        float2 e = float2(aspect, 1.0) - abs(p);
        float d = min(e.x, e.y);
        mask = 1.0 - smoothstep(0.0, 0.08 + soft * 1.4, d);
    } else if (shape == 3) {
        float band = abs(p.y);
        float h = (0.04 + soft * 0.35) * (0.4 + env * 0.8);
        float core = exp(-band * band / max(h * h, 0.0004));
        float horiz = 1.0 - smoothstep(aspect * 0.3, aspect * 1.15, abs(p.x)) * 0.4;
        mask = core * horiz;
    }
    half3 tint = pal(0.5, u.extra.x, 1.0);
    tint /= max(max(tint.r, tint.g), max(tint.b, 0.001h));
    half3 col = mix(half3(1.0h), tint, half(u.p0.w));
    float k = env * (0.5 + u.p0.z * 2.5) * mask;
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, col * half(k), half(saturate(k)), half(u.extra.y), mode), 1.0h);
}

fragment half4 os_riser(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                        texture2d<half> src [[texture(0)]],
                        texture2d<float> ntex [[texture(1)]]) {
    float env = u.phase.x;
    if (env < 0.001) { return half4(src.sample(sLin, in.uv).rgb, 1.0h); }
    float prog = u.phase.y;
    float el = u.phase.w;
    float op = u.extra.y;
    float intensity = env * (0.25 + 0.75 * env);

    // Spinta: leggero zoom-in e separazione cromatica radiale sulla scena sottostante mentre sale la tensione.
    float push = u.p1.x * intensity * 0.16 * op;
    float2 duv = in.uv - 0.5;
    float2 uvBase = 0.5 + duv * (1.0 - push);
    half3 b;
    if (push > 0.002) {
        float2 ca = duv * push * 0.16;
        b = half3(src.sample(sLin, uvBase + ca).r,
                  src.sample(sLin, uvBase).g,
                  src.sample(sLin, uvBase - ca).b);
    } else {
        b = src.sample(sLin, uvBase).rgb;
    }

    float2 p = centered(in.uv, u.resTime);
    float r = length(p);
    float ang = atan2(p.y, p.x);
    int style = int(floor(u.p0.z * 2.0 + 0.5));
    float val = 0.0;
    float colorShift = prog * 0.35;

    if (style == 0) {
        // Raggi: fasci di luce radiali che accelerano + nucleo luminoso crescente.
        float spin = el * (0.4 + prog * 1.8);
        float aNorm = (ang + spin) / 6.28318;
        float rays1 = vnoise(float2(aNorm * 24.0, log(r + 0.08) * 1.4 - el * (1.5 + prog * 5.0)), ntex);
        float rays2 = vnoise(float2(aNorm * 48.0 + 3.7, log(r + 0.08) * 2.2 - el * (2.5 + prog * 7.5)), ntex);
        float shafts = pow(saturate(rays1 * 0.65 + rays2 * 0.55), 2.2);
        float core = exp(-r * r / (0.04 + prog * prog * 0.65));
        float reach = smoothstep(0.02, 0.35 + prog * 1.2, r);
        val = (shafts * (0.4 + 0.9 * prog) * (0.35 + 0.65 * reach) + core * (0.35 + 1.15 * prog * prog));
        colorShift += rays1 * 0.3;
    } else if (style == 1) {
        // Tunnel: anelli e scie in accelerazione verso il centro/spettatore.
        float logR = log(r + 0.035);
        float speed = el * (1.4 + prog * 6.0);
        float rings = pow(0.5 + 0.5 * cos(logR * 14.0 - speed * 4.5), 4.0);
        float streaks = pow(vnoise(float2(ang * 12.0 / 6.28318, logR * 1.2 - speed * 0.8), ntex), 2.5);
        float tunnel = (rings * 0.75 + streaks * 0.85) * smoothstep(0.02, 0.3, r);
        float flare = exp(-r * r / (0.03 + prog * prog * 0.55)) * prog * 1.3;
        val = tunnel * (0.35 + 0.95 * prog) + flare;
        colorShift += rings * 0.25;
    } else {
        // Onda su: fronte d'energia che sale dal basso verso l'alto lasciando scia luminosa.
        float waveY = 1.05 - prog * 1.12;
        float warp = (vnoise(float2(in.uv.x * 5.0, el * 1.8), ntex) - 0.5) * 0.08;
        float dy = in.uv.y - (waveY + warp);
        float crest = exp(-dy * dy / (0.002 + prog * 0.008));
        float trail = smoothstep(-0.02, 0.02, dy) * exp(-max(dy, 0.0) * (3.2 - prog * 1.4));
        float shimmer = 0.65 + 0.35 * vnoise(float2(in.uv.x * 16.0, in.uv.y * 8.0 + el * 4.0), ntex);
        float apex = prog * prog * prog * 0.85;
        val = (crest * 1.35 + trail * 0.65) * shimmer + apex;
        colorShift += max(dy, 0.0) * 0.5;
    }

    half3 tint = pal(0.5 + colorShift, u.extra.x, 1.0);
    tint /= max(max(tint.r, tint.g), max(tint.b, 0.001h));
    half3 col = mix(half3(1.0h), tint, half(u.p1.y));
    float bright = 0.4 + u.p0.w * 2.6;
    float k = val * bright * intensity;
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, col * half(k), half(saturate(k)), half(op), mode), 1.0h);
}

fragment half4 os_shockwave(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                            texture2d<half> src [[texture(0)]]) {
    float env = u.phase.x;
    if (env < 0.001) { return half4(src.sample(sLin, in.uv).rgb, 1.0h); }
    float prog = u.phase.y;
    float op = u.extra.y;
    float2 p = centered(in.uv, u.resTime);
    float aspect = u.resTime.x / u.resTime.y;
    float maxR = length(float2(aspect, 1.0)) * 1.15;
    float r = length(p);
    float waveR = prog * maxR;
    float w = 0.035 + u.p0.z * 0.26;
    float d = r - waveR;
    float ring = exp(-(d * d) / (w * w));
    float2 dir = p / max(r, 0.0005);
    float2 uvDir = float2(dir.x / aspect, -dir.y);
    float distAmt = ring * u.p0.y * 0.14 * env * op;
    float2 uvMain = in.uv - uvDir * distAmt;
    float2 uvCA = uvDir * distAmt * 0.25;
    half3 b = half3(src.sample(sLin, uvMain + uvCA).r,
                    src.sample(sLin, uvMain).g,
                    src.sample(sLin, uvMain - uvCA).b);
    half3 tint = pal(0.5 + d * 1.4, u.extra.x, 1.0);
    tint /= max(max(tint.r, tint.g), max(tint.b, 0.001h));
    half3 col = mix(half3(1.0h), tint, half(u.p1.x));
    float k = ring * u.p0.w * 2.4 * env;
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, col * half(k), half(saturate(k)), half(op), mode), 1.0h);
}

fragment half4 os_strobe(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                         texture2d<half> src [[texture(0)]]) {
    half3 b = src.sample(sLin, in.uv).rgb;
    float env = u.phase.x;
    if (env < 0.001) { return half4(b, 1.0h); }
    float freq = 4.0 + u.p0.x * 26.0;
    float cyc = fract(u.phase.w * freq);
    float pulse = cyc < 0.35 ? (1.0 - cyc / 0.35 * 0.35) : 0.0;
    if (pulse < 0.001) { return half4(b, 1.0h); }
    int shape = int(floor(u.p0.z * 2.0 + 0.5));
    float mask = 1.0;
    if (shape == 1) {
        float2 p = centered(in.uv, u.resTime);
        float aspect = u.resTime.x / u.resTime.y;
        float2 e = float2(aspect, 1.0) - abs(p);
        mask = 1.0 - smoothstep(0.0, 0.22, min(e.x, e.y));
    } else if (shape == 2) {
        float pulseId = floor(u.phase.w * freq) + u.phase.z * 13.0;
        float n = 4.0 + floor(hash21(float2(pulseId, 2.7)) * 5.0);
        float band = floor(in.uv.x * n);
        mask = step(0.48, hash21(float2(band, pulseId)));
    }
    half3 tint = pal(0.5, u.extra.x, 1.0);
    tint /= max(max(tint.r, tint.g), max(tint.b, 0.001h));
    half3 col = mix(half3(1.0h), tint, half(u.p1.x));
    float k = env * pulse * (0.5 + u.p0.w * 2.5) * mask;
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, col * half(k), half(saturate(k)), half(u.extra.y), mode), 1.0h);
}

fragment half4 os_glitchHit(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                            texture2d<half> src [[texture(0)]]) {
    half3 b = src.sample(sLin, in.uv).rgb;
    float env = u.phase.x;
    if (env < 0.001) { return half4(b, 1.0h); }
    float amt = env * (0.2 + u.p0.y * 1.4);
    float t = floor(u.phase.w * 28.0 + u.phase.z * 17.0);
    float rows = 6.0 + floor(u.p0.z * 42.0);
    float row = floor(in.uv.y * rows);
    float2 uv = in.uv;
    if (hash21(float2(row, t)) < saturate(amt * 0.7)) {
        uv.x += (hash21(float2(row, t + 1.9)) - 0.5) * 0.26 * amt;
    }
    float split = amt * 0.022 * step(0.25, hash21(float2(t, 4.1)));
    half3 g = half3(src.sample(sLin, uv + float2(split, 0.0)).r,
                    src.sample(sLin, uv).g,
                    src.sample(sLin, uv - float2(split, 0.0)).b);
    float2 blk = floor(in.uv * float2(rows * 0.45, rows * 0.35));
    if (hash21(blk + t * 1.3) < u.p0.w * env * 0.45) {
        g = 1.0h - saturate(g);
    }
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, g * half(env), half(env), half(u.extra.y), mode), 1.0h);
}

fragment half4 os_blackout(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                           texture2d<half> src [[texture(0)]]) {
    half3 b = src.sample(sLin, in.uv).rgb;
    float env = u.phase.x;
    if (env < 0.001) { return half4(b, 1.0h); }
    int shape = int(floor(u.p0.z * 2.0 + 0.5));
    float mask = env;
    if (shape == 1) {
        float2 p = centered(in.uv, u.resTime);
        float maxR = length(float2(u.resTime.x / u.resTime.y, 1.0));
        float edge = maxR * (1.05 - env * 1.18);
        mask = smoothstep(edge, edge + 0.22, length(p));
    } else if (shape == 2) {
        float edge = 0.52 - env * 0.55;
        mask = smoothstep(edge, edge + 0.04, abs(in.uv.y - 0.5));
    }
    half3 col = mix(half3(0.0h), pal(0.5, u.extra.x, 1.0), half(u.p0.w));
    int mode = int(u.extra.z + 0.5);
    return half4(applyBlend(b, col * half(mask), half(mask), half(u.extra.y), mode), 1.0h);
}

// ---------- uscita a schermo (adatta le proporzioni con bande nere) ----------

fragment half4 present(VOut in [[stage_in]], constant float4& fit [[buffer(0)]],
                       texture2d<half> src [[texture(0)]]) {
    float va = fit.x / fit.y;
    float ta = fit.z / fit.w;
    float2 uv = in.uv;
    if (va > ta) { uv.x = (uv.x - 0.5) * (va / ta) + 0.5; }
    else         { uv.y = (uv.y - 0.5) * (ta / va) + 0.5; }
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return half4(0.0h, 0.0h, 0.0h, 1.0h);
    return half4(saturate(src.sample(sLin, uv).rgb), 1.0h);
}
"""
