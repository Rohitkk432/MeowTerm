#!/usr/bin/env python3
"""MeowTerm icon round 3: procedural fur-stroke cats. Pure stdlib. Usage: gen3.py <1..4> out.svg"""
import math, random, sys

def clamp(v, a=0, b=255): return max(a, min(b, v))

# ---------- value noise ----------
class Noise:
    def __init__(s, seed):
        r = random.Random(seed); s.t = [[r.random() for _ in range(64)] for _ in range(64)]
    def at(s, x, y, sc):
        x /= sc; y /= sc; xi, yi = math.floor(x), math.floor(y); fx, fy = x-xi, y-yi
        fx = fx*fx*(3-2*fx); fy = fy*fy*(3-2*fy)
        g = lambda i, j: s.t[j & 63][i & 63]
        a = g(xi, yi)*(1-fx)+g(xi+1, yi)*fx; b = g(xi, yi+1)*(1-fx)+g(xi+1, yi+1)*fx
        return a*(1-fy)+b*fy

# ---------- shapes ----------
class Ell:
    def __init__(s, cx, cy, rx, ry, rot=0): s.cx, s.cy, s.rx, s.ry, s.rot = cx, cy, rx, ry, rot
    def area(s): return math.pi*s.rx*s.ry
    def sample(s, R, edge):
        u = math.sqrt(R.uniform(0.78, 1.0)**2 if edge else R.random()); th = R.uniform(0, 6.2832)
        a, b = s.rx*u*math.cos(th), s.ry*u*math.sin(th); c, sn = math.cos(math.radians(s.rot)), math.sin(math.radians(s.rot))
        return s.cx+a*c-b*sn, s.cy+a*sn+b*c, None
    def svg(s, col, k=0.93):
        return f'<ellipse cx="{s.cx:.1f}" cy="{s.cy:.1f}" rx="{s.rx*k:.1f}" ry="{s.ry*k:.1f}" transform="rotate({s.rot} {s.cx:.1f} {s.cy:.1f})" fill="{col}"/>'

class Tri:
    def __init__(s, *p): s.p = p
    def area(s):
        (a, b), (c, d), (e, f) = s.p; return abs((c-a)*(f-b)-(e-a)*(d-b))/2
    def sample(s, R, edge):
        u, v = R.random(), R.random()
        if u+v > 1: u, v = 1-u, 1-v
        (a, b), (c, d), (e, f) = s.p
        return a+u*(c-a)+v*(e-a), b+u*(d-b)+v*(f-b), None
    def svg(s, col, k=0.9):
        cx = sum(q[0] for q in s.p)/3; cy = sum(q[1] for q in s.p)/3
        pts = " ".join(f"{cx+(x-cx)*k:.1f},{cy+(y-cy)*k:.1f}" for x, y in s.p)
        return f'<polygon points="{pts}" fill="{col}"/>'

class Tail:
    def __init__(s, bez, r0, r1, rmax, n=70):
        (x0, y0), (x1, y1), (x2, y2), (x3, y3) = bez; s.pts = []
        for i in range(n):
            t = i/(n-1); m = 1-t
            x = m**3*x0+3*m*m*t*x1+3*m*t*t*x2+t**3*x3; y = m**3*y0+3*m*m*t*y1+3*m*t*t*y2+t**3*y3
            dx = 3*m*m*(x1-x0)+6*m*t*(x2-x1)+3*t*t*(x3-x2); dy = 3*m*m*(y1-y0)+6*m*t*(y2-y1)+3*t*t*(y3-y2)
            r = r0+(r1-r0)*t+(rmax-(r0+r1)/2)*math.sin(math.pi*t)**0.8
            if t > .9: r *= 0.55+0.45*math.sqrt((1-t)/0.1)
            s.pts.append((x, y, r, math.atan2(dy, dx)))
        s.n = n
    def area(s): return sum(2*p[2]*(math.hypot(s.pts[min(i+1, s.n-1)][0]-p[0], s.pts[min(i+1, s.n-1)][1]-p[1])) for i, p in enumerate(s.pts))
    def sample(s, R, edge):
        i = R.randrange(s.n); x, y, r, a = s.pts[i]
        o = R.uniform(0.75, 1.0)*R.choice((-1, 1)) if edge else R.uniform(-1, 1)
        nx, ny = -math.sin(a), math.cos(a)
        return x+nx*r*o, y+ny*r*o, a+o*0.6
    def svg(s, col, k=0.9):
        return "".join(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r*k:.1f}" fill="{col}"/>' for x, y, r, a in s.pts[8::2])

# ---------- coats ----------
NZ = Noise(7)
def light(x, y):
    d = math.hypot(x-380, y-170)/800
    return clamp(1.12-0.45*d, 0.7, 1.15)

def mix(a, b, t): return tuple(a[i]+(b[i]-a[i])*t for i in range(3))

def make_coat(kind, pose, R):
    J = lambda v=6: R.gauss(0, v)
    if kind == 'tux':
        BLACK = (20, 20, 25); WHITE = (238, 236, 230)
        def white(x, y, part):
            x += J(); y += J()
            if part == 'head':
                fx = FACE['nose'][0]
                if y > FACE['nose'][1]-62 and abs(x-fx) < 7+max(0, (y-(FACE['nose'][1]-62)))*0.42 and y < FACE['nose'][1]+50: return True
                if ((x-FACE['muz'][0])/58)**2+((y-FACE['muz'][1])/44)**2 < 1: return True
                if ((x-FACE['muz'][0])/36)**2+((y-FACE['muz'][1]-38)/24)**2 < 1: return True
                return False
            if part in ('body', 'ruff'):
                bx = BIB[0]
                return ((x-bx)/BIB[2])**2+((y-BIB[1])/BIB[3])**2 < 1
            if part.startswith('leg'): return y > SOCK_Y
            return False
        def col(x, y, part):
            return WHITE if white(x, y, part) else BLACK
        return col, BLACK, (62, 62, 68)
    # aussie merle
    SIL = (158, 164, 172); DK = (34, 36, 42); WHITE = (236, 234, 228); TAN = (178, 100, 48)
    def col(x, y, part):
        xj, yj = x+J(4), y+J(4)
        if part == 'head':
            fx = FACE['nose'][0]
            if y > FACE['nose'][1]-70 and abs(xj-fx) < 6+max(0, y-(FACE['nose'][1]-70))*0.38 and y < FACE['nose'][1]+50: return WHITE
            if ((xj-FACE['muz'][0])/58)**2+((yj-FACE['muz'][1])/42)**2 < 1: return WHITE
            for ex, ey in FACE['eyes']:
                if ((xj-ex)/26)**2+((yj-(ey-36))/12)**2 < 1: return TAN
            for cx_, cy_ in FACE['cheeks']:
                if ((xj-cx_)/30)**2+((yj-cy_)/26)**2 < 1: return TAN
        if part in ('body', 'ruff') and ((xj-BIB[0])/BIB[2])**2+((yj-BIB[1])/BIB[3])**2 < 1: return WHITE
        if part.startswith('leg'):
            if yj > SOCK_Y: return WHITE
            if yj > SOCK_Y-70: return TAN
        if part == 'body' and yj > 700 and R.random() < 0.0: return TAN
        if part == 'body':
            for tx, ty, tr in TANSPOTS:
                if math.hypot(xj-tx, yj-ty) < tr: return TAN
        if part == 'tail' and NZ.at(x+300, y, 40) > 0.72: return TAN
        n1 = NZ.at(x, y, 62)+0.35*NZ.at(x, y, 23)
        if n1 > 0.86: return DK
        if n1 < 0.45: return mix(SIL, (205, 210, 216), 0.5)
        return mix(SIL, (120, 126, 136), NZ.at(x+90, y, 30))
    return col, (96, 100, 108), (110, 114, 122)

# ---------- scene config ----------
POSE = int(sys.argv[1]); KIND = ['tux', 'tux', 'aus', 'aus'][POSE-1]
FRONT = POSE in (1, 3)
R = random.Random(100+POSE)
if FRONT:
    HEAD = Ell(512, 322, 140, 112); NOSEXY = (512, 372)
    FACE = dict(nose=NOSEXY, muz=(512, 392), eyes=[(452, 318), (572, 318)], cheeks=[(420, 372), (604, 372)])
    BIB = (512, 560, 78, 165); SOCK_Y = 812
    TANSPOTS = []
else:
    HEAD = Ell(425, 312, 132, 108, -8)
    FACE = dict(nose=(372, 362), muz=(386, 382), eyes=[(342, 312), (440, 306)], cheeks=[(450, 372)])
    BIB = (430, 560, 70, 165); SOCK_Y = 822
    TANSPOTS = []
coat, UNDER_BASE, BASEFILL = make_coat(KIND, POSE, R)

def head_flow(x, y):
    nx, ny = FACE['nose']; return math.atan2(y-ny+30, x-nx)
def body_flow(x, y):
    cx = 512 if FRONT else 480; return math.atan2(1.0, 0.9*(x-cx)/150)
def leg_flow(x, y): return math.radians(90+ (4 if x < 512 else -4))
def ear_flow(x, y): return math.radians(-90)+ (0.25 if x < 500 else -0.25)

parts = []  # (name, shapes, flow, density, lenrange, edgefrac)
if FRONT:
    tail = Tail([(700, 770), (850, 800), (800, 945), (560, 912)], 40, 36, 58)
    ears = [Tri((385, 268), (392, 132), (492, 214)), Tri((639, 268), (632, 132), (532, 214))]
    inner = [Tri((408, 248), (408, 168), (468, 218)), Tri((616, 248), (616, 168), (556, 218))]
    parts += [('body', [Ell(512, 560, 150, 190), Ell(385, 735, 125, 120), Ell(639, 735, 125, 120), Ell(512, 730, 175, 150)], body_flow, 1.0, (16, 34), 0.18)]
    parts += [('ruff', [Ell(512, 470, 105, 70)], lambda x, y: math.atan2(1, (x-512)/110), 1.2, (22, 42), 0.3)]
    parts += [('leg1', [Ell(452, 730, 40, 150), Ell(450, 860, 50, 30)], leg_flow, 1.1, (12, 26), 0.2)]
    parts += [('leg2', [Ell(572, 730, 40, 150), Ell(574, 860, 50, 30)], leg_flow, 1.1, (12, 26), 0.2)]
    parts += [('tail', [tail], None, 1.4, (22, 48), 0.4)]
    TAILFRONT = True
else:
    tail = Tail([(690, 830), (900, 860), (960, 600), (810, 450)], 42, 36, 60)
    ears = [Tri((336, 252), (330, 128), (424, 204)), Tri((455, 198), (540, 126), (548, 262))]
    inner = [Tri((356, 238), (350, 165), (410, 208)), Tri((478, 206), (524, 156), (526, 245))]
    parts += [('tail', [tail], None, 1.4, (22, 48), 0.4)]
    parts += [('body', [Ell(585, 665, 180, 195, 10), Ell(440, 545, 125, 175, 8), Ell(500, 745, 160, 120)], body_flow, 1.0, (16, 34), 0.18)]
    parts += [('ruff', [Ell(425, 470, 95, 70)], lambda x, y: math.atan2(1, (x-425)/110), 1.2, (22, 42), 0.3)]
    parts += [('leg1', [Ell(395, 735, 38, 140), Ell(390, 862, 48, 28)], leg_flow, 1.1, (12, 26), 0.2)]
    parts += [('leg2', [Ell(478, 745, 38, 130), Ell(480, 868, 48, 28)], leg_flow, 1.1, (12, 26), 0.2)]
    TAILFRONT = False
earparts = [('ear', [e], ear_flow, 1.2, (10, 22), 0.2) for e in ears]
headparts = [('head', [HEAD, Ell(HEAD.cx-100, HEAD.cy+52, 48, 52), Ell(HEAD.cx+100, HEAD.cy+52, 48, 52)] if FRONT else [HEAD, Ell(HEAD.cx+95, HEAD.cy+55, 55, 55), Ell(HEAD.cx-85, HEAD.cy+40, 45, 45)], head_flow, 1.3, (10, 24), 0.25)]

# ---------- svg building ----------
out = []
W = out.append
def f1(v): return f"{v:.1f}".rstrip('0').rstrip('.')
BG = {1: ((132, 176, 172), (82, 122, 124)), 2: ((240, 205, 160), (206, 150, 100)),
      3: ((70, 98, 122), (30, 46, 64)), 4: ((150, 120, 150), (92, 66, 96))}[POSE]
hx = lambda c: "#%02x%02x%02x" % tuple(int(clamp(v)) for v in c)

def stroke_part(name, shapes, flow, dens, lenr, edgefrac):
    tot = sum(s.area() for s in shapes)
    for s in shapes: W(s.svg(hx(BASEFILL if (KIND == 'aus' or name != 'tail') else (28, 28, 34))))
    for layer, (frac, wr, mult, add, op, lm) in enumerate([
            (0.32, (4.5, 7), 0.55, 0, 0.95, 0.9), (0.42, (2.6, 4), 0.92, 6, 0.85, 1.0), (0.26, (1.3, 2.3), 1.05, 26, 0.7, 1.1)]):
        for s in shapes:
            n = int(s.area()/26*dens*frac*(0.9 if name != 'tail' else 1.0)/ (1.0))
            if name in ('ear',): n = int(n*0.8)
            for _ in range(n):
                edge = R.random() < edgefrac
                x, y, sa = s.sample(R, edge)
                a = sa if sa is not None else (flow(x, y) if flow else 0)
                a += R.gauss(0, 0.22)
                L = R.uniform(*lenr)*lm*(1.25 if edge else 1.0)
                bend = R.gauss(0, 0.25)*L*0.35
                x2, y2 = x+L*math.cos(a), y+L*math.sin(a)
                cx_, cy_ = (x+x2)/2-math.sin(a)*bend, (y+y2)/2+math.cos(a)*bend
                base = coat(x, y, name if name != 'ear' else 'ear')
                lt = light(x, y)*R.uniform(0.92, 1.08)
                c = tuple(base[i]*mult*lt+add*lt*R.uniform(0, 1.2) for i in range(3))
                if name == 'ear' and layer == 2: c = tuple(v*1.0 for v in c)
                w = R.uniform(*wr)*(0.8 if edge else 1)
                W(f'<path d="M{f1(x)} {f1(y)}Q{f1(cx_)} {f1(cy_)} {f1(x2)} {f1(y2)}" stroke="{hx(c)}" stroke-width="{f1(w)}" opacity="{op*R.uniform(.8, 1):.2f}"/>')

def inner_ear(tri):
    W(tri.svg('#6b3a40' if KIND == 'tux' else '#7a4a48', 1.0))
    for _ in range(int(tri.area()/9)):
        x, y, _a = tri.sample(R, False)
        a = math.radians(-90)+R.gauss(0, .3); L = R.uniform(8, 16)
        c = (222, 150, 150) if R.random() < .6 else (240, 190, 180)
        c = tuple(v*R.uniform(.7, 1) for v in c)
        W(f'<path d="M{f1(x)} {f1(y)}l{f1(L*math.cos(a))} {f1(L*math.sin(a))}" stroke="{hx(c)}" stroke-width="{f1(R.uniform(1,2.2))}" opacity=".8"/>')

def eye(cx, cy, w, h, irisc, tilt):
    g = f'<g transform="rotate({tilt} {cx} {cy})">'
    W(g)
    W(f'<ellipse cx="{cx}" cy="{cy}" rx="{w+3}" ry="{h+3}" fill="#07070a" opacity=".85"/>')
    W(f'<ellipse cx="{cx}" cy="{cy}" rx="{w}" ry="{h}" fill="{hx(mix(irisc, (0, 0, 0), 0.45))}"/>')
    W(f'<ellipse cx="{cx}" cy="{cy}" rx="{w*0.78}" ry="{h*0.78}" fill="{hx(irisc)}"/>')
    for i in range(90):
        th = i/90*6.2832+R.gauss(0, .03); r0 = R.uniform(.22, .35); r1 = R.uniform(.8, 1.0)
        c = mix(irisc, (255, 245, 200), R.uniform(.1, .6)) if i % 2 else mix(irisc, (20, 20, 10), R.uniform(.2, .6))
        W(f'<path d="M{f1(cx+w*r0*math.cos(th))} {f1(cy+h*r0*math.sin(th))}L{f1(cx+w*r1*math.cos(th))} {f1(cy+h*r1*math.sin(th))}" stroke="{hx(c)}" stroke-width="{R.uniform(.7,1.4):.1f}" opacity=".7"/>')
    W(f'<ellipse cx="{cx}" cy="{cy}" rx="{w*.97}" ry="{h*.97}" fill="none" stroke="#0a0a0c" stroke-width="3.2" opacity=".85"/>')
    W(f'<ellipse cx="{cx}" cy="{cy}" rx="{w*.2}" ry="{h*.86}" fill="#050506"/>')
    W(f'<path d="M{cx-w} {cy}Q{cx} {cy-h*1.35} {cx+w} {cy}" fill="none" stroke="#050506" stroke-width="5" stroke-linecap="round" opacity=".8"/>')
    W(f'<circle cx="{cx-w*.38}" cy="{cy-h*.4}" r="{h*.2:.1f}" fill="#fff" opacity=".95"/>')
    W(f'<circle cx="{cx+w*.35}" cy="{cy+h*.45}" r="{h*.09:.1f}" fill="#fff" opacity=".7"/>')
    W(f'<path d="M{cx-w*.6} {cy+h*.75}Q{cx} {cy+h*1.05} {cx+w*.6} {cy+h*.75}" fill="none" stroke="#fff" stroke-width="1.5" opacity=".28"/>')
    W('</g>')

def nose(nx, ny, s):
    col = (205, 128, 132) if KIND == 'tux' else (92, 62, 66)
    p = f'M{nx-17*s} {ny-8*s}Q{nx} {ny-14*s} {nx+17*s} {ny-8*s}Q{nx+14*s} {ny+8*s} {nx} {ny+15*s}Q{nx-14*s} {ny+8*s} {nx-17*s} {ny-8*s}Z'
    W(f'<path d="{p}" fill="{hx(col)}" stroke="#2a1618" stroke-width="1.6"/>')
    for _ in range(110):
        x = nx+R.uniform(-15, 15)*s; y = ny+R.uniform(-10, 13)*s
        if abs(x-nx) > 17*s-(y-ny+10*s)*0.55: continue
        c = mix(col, (255, 255, 255) if R.random() < .5 else (30, 10, 14), R.uniform(.15, .45))
        W(f'<circle cx="{f1(x)}" cy="{f1(y)}" r="{R.uniform(.5,1.3):.1f}" fill="{hx(c)}" opacity=".7"/>')
    W(f'<path d="M{nx-9*s} {ny-8*s}Q{nx-3*s} {ny-12*s} {nx+4*s} {ny-10*s}" stroke="#fff" stroke-width="2" fill="none" opacity=".35"/>')
    W(f'<path d="M{nx} {ny+15*s}L{nx} {ny+30*s}M{nx} {ny+30*s}Q{nx-14*s} {ny+44*s} {nx-30*s} {ny+34*s}M{nx} {ny+30*s}Q{nx+14*s} {ny+44*s} {nx+30*s} {ny+34*s}" stroke="#1a0e10" stroke-width="2.4" fill="none" stroke-linecap="round" opacity=".85"/>')

def whiskers(ox, oy, side, spread, ln):
    for i in range(7):
        a = math.radians(side*(-14+i*spread)+(0 if side > 0 else 180)); L = ln*R.uniform(.82, 1.08)
        x2, y2 = ox+L*math.cos(a), oy+L*math.sin(a)+16+i*4
        cx_, cy_ = ox+L*.5*math.cos(a), oy+L*.5*math.sin(a)-12+i*2
        d = f'M{f1(ox)} {f1(oy+i*3)}Q{f1(cx_)} {f1(cy_)} {f1(x2)} {f1(y2)}'
        W(f'<path d="{d}" stroke="#000" stroke-width="1.4" fill="none" opacity=".22" transform="translate(1.5 2)"/>')
        W(f'<path d="{d}" stroke="#f6f4ee" stroke-width="{R.uniform(1.1,1.7):.1f}" fill="none" opacity=".88"/>')

# --- background / tile
W('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">')
W(f'<defs><linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{hx(BG[0])}"/><stop offset="1" stop-color="{hx(BG[1])}"/></linearGradient>'
  f'<radialGradient id="glow" cx=".42" cy=".38" r=".7"><stop offset="0" stop-color="#fff" stop-opacity=".28"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></radialGradient></defs>')
W('<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#bg)"/>')
W('<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#glow)"/>')
bgr = random.Random(5)
for _ in range(2600):  # grain, kept inside the inner tile
    x, y = bgr.uniform(150, 874), bgr.uniform(150, 874)
    W(f'<circle cx="{x:.0f}" cy="{y:.0f}" r="{bgr.uniform(.6,1.6):.1f}" fill="{"#fff" if bgr.random()<.5 else "#000"}" opacity="{bgr.uniform(.02,.07):.2f}"/>')
# ground shadow
for i in range(14):
    k = i/13
    W(f'<ellipse cx="{545 if FRONT else 560}" cy="{790+k*4}" rx="{290-k*140:.0f}" ry="{40-k*22:.0f}" fill="#000" opacity="0.045"/>')
W('<g transform="translate(512 512) scale(0.8) translate(-512 -548)" fill="none" stroke-linecap="round">')
if not FRONT: stroke_part(*parts[0])
for p in (parts if FRONT else parts[1:]):
    if p[0] == 'tail': continue
    stroke_part(*p)
    if p[0] == 'ruff': pass
# chin/neck shadow
for i in range(6):
    W(f'<ellipse cx="{HEAD.cx}" cy="{HEAD.cy+105}" rx="{135-i*8}" ry="{44-i*4}" fill="#000" opacity=".07" stroke="none"/>')
if FRONT:
    for p in parts:
        if p[0] == 'tail': stroke_part(*p)
for p in earparts: stroke_part(*p)
for t in inner: inner_ear(t)
stroke_part(*headparts[0])
# eyes
if FRONT:
    ic = [(205, 190, 60), (205, 190, 60)] if KIND == 'tux' else [(96, 170, 230), (214, 142, 40)]
    eye(452, 318, 27, 17, ic[0], 12); eye(572, 318, 27, 17, ic[1], -12)
else:
    ic = [(205, 190, 60), (205, 190, 60)] if KIND == 'tux' else [(96, 170, 230), (214, 142, 40)]
    eye(342, 312, 20, 16, ic[0], 14); eye(440, 306, 27, 17, ic[1], -8)
nx, ny = FACE['nose']
nose(nx, ny, 1.0)
for i in range(14):  # whisker-pad dots
    sd = -1 if i % 2 else 1; x = FACE['muz'][0]+sd*(14+(i//2)*5.5)+R.uniform(-2, 2); y = FACE['muz'][1]+(i//2)*3.2-6+R.uniform(-2, 2)
    W(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="1.7" fill="#20181a" opacity=".6"/>')
if FRONT:
    whiskers(nx+38, ny+22, 1, 7, 200); whiskers(nx-38, ny+22, -1, 7, 200)
else:
    whiskers(nx+42, ny+22, 1, 6, 190); whiskers(nx-38, ny+22, -1, 7, 120)
W('</g>')
W('</svg>')
open(sys.argv[2], 'w').write("\n".join(out))
