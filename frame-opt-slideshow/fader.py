#!/usr/bin/env python3
"""fader.py HOLD TRANSITION IMAGE...

Fullscreen Friday slideshow. Shows each image for HOLD seconds, then over
TRANSITION seconds:
  1. pop out: the picture shrinks a little (still fully visible),
  2. slide:   it moves off to the left while the next picture slides in
              from the right into the same spot,
  3. pop in:  the new picture grows back to full screen.
Loops forever. TRANSITION 0 = instant switch.

The shrunk sizes are prepared once at start-up, so each animation frame is
only a copy to the screen (the board is too slow to resize full-HD live).
Started by /opt/slideshow/display.sh on Fridays.
"""
import os
import sys
import time

os.environ.setdefault("SDL_VIDEO_WINDOW_POS", "0,0")
os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")
import pygame  # noqa: E402

hold = float(sys.argv[1])
trans = float(sys.argv[2])
paths = sys.argv[3:]
if not paths:
    sys.exit("usage: fader.py HOLD TRANSITION IMAGE...")

SMALL = 0.82            # size while "popped out"
STEPS = 5               # prepared sizes between full and SMALL
BACKDROP = (18, 24, 38) # dark navy behind the popped-out picture
GAP = 60                # pixels between the two pictures while sliding
POP, SLIDE = 0.25, 0.50 # share of TRANSITION: pop out, slide (pop in = POP)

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


def sizes(full):
    """[full, ..., SMALL] prepared once."""
    out = [full]
    for k in range(1, STEPS + 1):
        s = 1 - (1 - SMALL) * k / STEPS
        out.append(pygame.transform.smoothscale(full, (round(W * s), round(H * s))))
    return out


# Prepare everything BEFORE opening the window, so the old picture stays on
# screen while this runs (no black gap).
imgs = [load(p) for p in paths]
steps = [sizes(im) for im in imgs] if len(imgs) > 1 and trans > 0 else None

screen = pygame.display.set_mode((W, H), pygame.NOFRAME)
pygame.display.set_caption("slideshow-fader")
pygame.mouse.set_visible(False)
imgs = [im.convert() for im in imgs]
if steps:
    steps = [[s.convert() for s in st] for st in steps]
    for st, im in zip(steps, imgs):
        st[0] = im

EXPOSE = {getattr(pygame, n) for n in ("VIDEOEXPOSE", "WINDOWEXPOSED") if hasattr(pygame, n)}
current = imgs[0]
clock = pygame.time.Clock()


def ease(p):
    return p * p * (3 - 2 * p)           # ease in / ease out


def blit_center(surf, cx):
    screen.blit(surf, (round(cx - surf.get_width() / 2), (H - surf.get_height()) // 2))


def pump():
    for e in pygame.event.get():
        if e.type == pygame.QUIT:
            sys.exit(0)
        if e.type in EXPOSE:
            screen.blit(current, (0, 0))
            pygame.display.flip()


def wait(seconds):
    end = time.monotonic() + seconds
    while True:
        pump()
        left = end - time.monotonic()
        if left <= 0:
            return
        time.sleep(min(0.05, left))


def frame(t, a, b):
    """Draw the transition from image a to image b at t in [0, 1]."""
    sa, sb = steps[a], steps[b]
    cx = W / 2
    if t < POP:                                   # 1. pop out
        k = round(ease(t / POP) * STEPS)
        if k:
            screen.fill(BACKDROP)
        blit_center(sa[k], cx)
    elif t < POP + SLIDE:                         # 2. slide
        e = ease((t - POP) / SLIDE)
        d = (W + sa[-1].get_width()) / 2 + GAP
        screen.fill(BACKDROP)
        blit_center(sa[-1], cx - d * e)
        blit_center(sb[-1], cx + d * (1 - e))
    else:                                         # 3. pop in
        k = STEPS - round(ease((t - POP - SLIDE) / (1 - POP - SLIDE)) * STEPS)
        if k:
            screen.fill(BACKDROP)
        blit_center(sb[k], cx)
    pygame.display.flip()


screen.blit(current, (0, 0))
pygame.display.flip()
ready = os.environ.get("FADER_READY_FILE")
if ready:                                # tell display.sh we're on screen
    open(ready, "w").close()
i = 0
while True:
    wait(hold)
    if len(imgs) == 1:
        continue
    j = (i + 1) % len(imgs)
    t0 = time.monotonic()
    while steps is not None:
        t = (time.monotonic() - t0) / trans
        if t >= 1:
            break
        frame(t, i, j)
        pump()
        clock.tick(60)                   # up to 60 fps, no busy spinning
    i = j
    current = imgs[i]
    screen.blit(current, (0, 0))
    pygame.display.flip()
