#!/usr/bin/env python3
"""fader.py HOLD TRANSITION IMAGE...

Fullscreen Friday slideshow. Shows each image for HOLD seconds, then over
TRANSITION seconds:
  1. pop out: the picture shrinks a little (still fully visible),
  2. slide:   it moves off to the left while the next picture slides in
              from the right into the same spot,
  3. pop in:  the new picture grows back to full screen.
Loops forever. TRANSITION 0 = instant switch.

Drawing uses the graphics chip (SDL2 GPU renderer) when available, so
moving and resizing the pictures costs almost no CPU. Without a GPU
renderer it falls back to CPU drawing with pre-shrunk copies.
After each transition it logs the frame rate to stderr
(/var/log/slideshow/display-error.log).
Started by /opt/slideshow/display.sh on Fridays.
"""
import os
import sys
import time

os.environ.setdefault("SDL_VIDEO_WINDOW_POS", "0,0")
os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")
os.environ.setdefault("SDL_RENDER_SCALE_QUALITY", "1")   # smooth (linear) GPU scaling
import pygame  # noqa: E402

hold = float(sys.argv[1])
trans = float(sys.argv[2])
paths = sys.argv[3:]
if not paths:
    sys.exit("usage: fader.py HOLD TRANSITION IMAGE...")

SMALL = 0.82            # size while "popped out"
STEPS = 5               # CPU fallback only: prepared sizes between full and SMALL
BACKDROP = (18, 24, 38) # dark navy behind the popped-out picture
GAP = 60                # pixels between the two pictures while sliding
POP, SLIDE = 0.25, 0.50 # share of TRANSITION: pop out, slide (pop in = POP)


def log(msg):
    print(f"[fader] {msg}", file=sys.stderr, flush=True)


pygame.display.init()
info = pygame.display.Info()
W, H = info.current_w, info.current_h


def load(path):
    im = pygame.image.load(path)
    if im.get_size() != (W, H):
        # same as feh --zoom fill: scale to cover the screen, crop the rest
        iw, ih = im.get_size()
        k = max(W / iw, H / ih)
        im = pygame.transform.smoothscale(im, (round(iw * k), round(ih * k)))
        x, y = (im.get_width() - W) // 2, (im.get_height() - H) // 2
        im = im.subsurface((x, y, W, H)).copy()
    return im


def ease(p):
    return p * p * (3 - 2 * p)           # ease in / ease out


def layout(t):
    """For t in [0, 1] -> list of (image 'a' or 'b', scale, centre-x offset)."""
    if t < POP:                                   # 1. pop out
        return [("a", 1 - (1 - SMALL) * ease(t / POP), 0.0)]
    if t < POP + SLIDE:                           # 2. slide
        e = ease((t - POP) / SLIDE)
        d = (W + W * SMALL) / 2 + GAP
        return [("a", SMALL, -d * e), ("b", SMALL, d * (1 - e))]
    p = (t - POP - SLIDE) / (1 - POP - SLIDE)     # 3. pop in
    return [("b", SMALL + (1 - SMALL) * ease(p), 0.0)]


raw = [load(p) for p in paths]
animate = len(raw) > 1 and trans > 0


# ---------------------------------------------------------------- GPU path
class GPU:
    def __init__(self):
        from pygame._sdl2.video import Window, Renderer, Texture
        self.win = Window("slideshow-fader", size=(W, H), position=(0, 0), borderless=True)
        try:
            self.ren = Renderer(self.win, accelerated=1, vsync=True)
        except Exception:
            self.ren = Renderer(self.win, accelerated=1)
        self.tex = [Texture.from_surface(self.ren, s) for s in raw]

    def full(self, i):
        self.ren.draw_color = (0, 0, 0, 255)
        self.ren.clear()
        self.tex[i].draw(dstrect=(0, 0, W, H))
        self.ren.present()

    def frame(self, t, a, b):
        self.ren.draw_color = BACKDROP + (255,)
        self.ren.clear()
        for which, s, dx in layout(t):
            w, h = W * s, H * s
            self.tex[a if which == "a" else b].draw(
                dstrect=(round(W / 2 + dx - w / 2), round((H - h) / 2), round(w), round(h)))
        self.ren.present()


# ---------------------------------------------------------------- CPU path
class CPU:
    def __init__(self):
        sizes = None
        if animate:   # prepare shrunk copies before opening the window
            sizes = []
            for im in raw:
                st = [im]
                for k in range(1, STEPS + 1):
                    s = 1 - (1 - SMALL) * k / STEPS
                    st.append(pygame.transform.smoothscale(im, (round(W * s), round(H * s))))
                sizes.append(st)
        self.screen = pygame.display.set_mode((W, H), pygame.NOFRAME)
        pygame.display.set_caption("slideshow-fader")
        self.imgs = [im.convert() for im in raw]
        self.sizes = [[s.convert() for s in st] for st in sizes] if sizes else None

    def full(self, i):
        self.screen.blit(self.imgs[i], (0, 0))
        pygame.display.flip()

    def frame(self, t, a, b):
        self.screen.fill(BACKDROP)
        for which, s, dx in layout(t):
            st = self.sizes[a if which == "a" else b]
            surf = st[min(STEPS, round((1 - s) / (1 - SMALL) * STEPS))]
            self.screen.blit(surf, (round(W / 2 + dx - surf.get_width() / 2),
                                    (H - surf.get_height()) // 2))
        pygame.display.flip()


view = None
if animate and os.environ.get("FADER_NO_GPU") != "1":
    try:
        view = GPU()
        log("drawing with the graphics chip")
    except Exception as e:
        log(f"no GPU renderer ({e}); using CPU drawing")
        view = None
if view is None:
    view = CPU()
try:
    pygame.mouse.set_visible(False)
except pygame.error:
    pass

EXPOSE = {getattr(pygame, n) for n in ("VIDEOEXPOSE", "WINDOWEXPOSED") if hasattr(pygame, n)}
clock = pygame.time.Clock()
current = 0


def pump():
    for e in pygame.event.get():
        if e.type == pygame.QUIT:
            sys.exit(0)
        if e.type in EXPOSE:
            view.full(current)


def wait(seconds):
    end = time.monotonic() + seconds
    while True:
        pump()
        left = end - time.monotonic()
        if left <= 0:
            return
        time.sleep(min(0.05, left))


view.full(current)
ready = os.environ.get("FADER_READY_FILE")
if ready:                                # tell display.sh we're on screen
    open(ready, "w").close()

while True:
    wait(hold)
    if len(raw) == 1:
        continue
    nxt = (current + 1) % len(raw)
    if animate:
        t0 = time.monotonic()
        n = 0
        while True:
            t = (time.monotonic() - t0) / trans
            if t >= 1:
                break
            view.frame(t, current, nxt)
            n += 1
            pump()
            clock.tick(60)               # up to 60 fps, no busy spinning
        dt = time.monotonic() - t0
        log(f"transition: {n} frames in {dt:.2f}s = {n / dt:.0f} fps")
    current = nxt
    view.full(current)
