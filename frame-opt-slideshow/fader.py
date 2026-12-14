#!/usr/bin/env python3
"""fader.py HOLD FADE IMAGE...

Fullscreen slideshow with a smooth crossfade. Shows each image for HOLD
seconds, then blends into the next over FADE seconds (eased in and out),
looping forever. All images stay in memory, so each fade step is only a
blend + screen update, not a file load.
Started by /opt/slideshow/display.sh on Fridays.
"""
import os
import sys
import time

os.environ.setdefault("SDL_VIDEO_WINDOW_POS", "0,0")
os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")
import pygame  # noqa: E402

hold = float(sys.argv[1])
fade = float(sys.argv[2])
paths = sys.argv[3:]
if not paths:
    sys.exit("usage: fader.py HOLD FADE IMAGE...")

pygame.display.init()
info = pygame.display.Info()
W, H = info.current_w, info.current_h
screen = pygame.display.set_mode((W, H), pygame.NOFRAME)
pygame.display.set_caption("slideshow-fader")
pygame.mouse.set_visible(False)


def load(path):
    im = pygame.image.load(path).convert()
    if im.get_size() != (W, H):
        # same as feh --zoom fill: scale to cover the screen, crop the rest
        iw, ih = im.get_size()
        k = max(W / iw, H / ih)
        im = pygame.transform.smoothscale(im, (round(iw * k), round(ih * k)))
        x, y = (im.get_width() - W) // 2, (im.get_height() - H) // 2
        im = im.subsurface((x, y, W, H)).copy()
    return im


imgs = [load(p) for p in paths]
EXPOSE = {getattr(pygame, n) for n in ("VIDEOEXPOSE", "WINDOWEXPOSED") if hasattr(pygame, n)}
current = imgs[0]


def draw(img, alpha_img=None, alpha=0):
    screen.blit(img, (0, 0))
    if alpha_img is not None:
        alpha_img.set_alpha(alpha)
        screen.blit(alpha_img, (0, 0))
    pygame.display.flip()


def pump():
    for e in pygame.event.get():
        if e.type == pygame.QUIT:
            sys.exit(0)
        if e.type in EXPOSE:
            draw(current)


def wait(seconds):
    end = time.monotonic() + seconds
    while True:
        pump()
        left = end - time.monotonic()
        if left <= 0:
            return
        time.sleep(min(0.05, left))


clock = pygame.time.Clock()
draw(current)
i = 0
while True:
    wait(hold)
    if len(imgs) == 1:
        continue
    a, b = imgs[i], imgs[(i + 1) % len(imgs)]
    t0 = time.monotonic()
    while fade > 0:                      # FADE 0 = instant switch
        p = (time.monotonic() - t0) / fade
        if p >= 1:
            break
        e = p * p * (3 - 2 * p)          # ease in / ease out
        draw(a, b, int(255 * e))
        pump()
        clock.tick(60)                   # up to 60 fps, no busy spinning
    b.set_alpha(None)
    i = (i + 1) % len(imgs)
    current = b
    draw(current)
