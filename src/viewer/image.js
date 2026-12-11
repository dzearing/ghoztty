/* Ghoztty viewer — image panes (T1183).
 *
 * The Windows translation of Mac's `ViewerImageView.swift`. Mac draws the
 * picture on a native `NSScrollView` because AppKit hands it centroid-anchored
 * pinch, elastic edges and momentum for free; win32 has no such scroller to
 * inherit, while a Chromium scroll container brings precision-touchpad panning,
 * inertia and overlay scrollbars with it. So on this side the picture lives in
 * the same bundled template every other file mode renders in — which is also
 * what keeps the nav bar, history, the address, Home, `+list`'s url, session
 * restore and the standard error card working with no new machinery.
 *
 * What this file is NOT allowed to decide is the zoom. Every rule anyone can
 * argue about — what 100% means, that best-fit never upscales, where a
 * double-click lands, the step and the clamp — lives in
 * `src/apprt/win32/viewer_image.zig`, asserted without a browser. This side
 * measures, forwards gestures, and applies the scale that comes back. The one
 * thing it owns is the anchor arithmetic: keeping the point under the pointer
 * under the pointer is a scroll adjustment, not a policy.
 *
 * Everything here is offline: one <img> against a `https://ghoztty-viewer/`
 * URL the pane serves off disk. No network, no fetch, no external stylesheet.
 *
 * Mac never calls any of this — it has its own native surface — so nothing in
 * the shared page may depend on it having run. */
"use strict";

window.__viewerImage = (function () {
  /* Pixels of wheel travel that make one zoom step. A precision touchpad
   * pinch arrives as ctrl+wheel in small increments, and answering every one
   * of them with a 1.25x step would cross the whole zoom range in a flick. */
  const WHEEL_STEP_THRESHOLD = 40;

  function init(options) {
    const root = options.root;
    const post = options.post;

    /* The scroll container and the picture inside it. Built once and reused:
     * a live reload re-points the <img>, it does not rebuild the pane. */
    let stage = null;
    let img = null;

    /* The last scale the native side sent, and the anchor a gesture asked to
     * keep still. `pending` is the anchor for the NEXT transform, in the
     * image's own units, so a zoom that arrives a frame later still lands on
     * the pixel the user pointed at. */
    let scale = 1;
    let pending = null;
    let wheelTravel = 0;
    /* The scroll offset a reload asked to keep (`setImage`'s `keep`, T3416),
     * applied by the first transform that answers it unless that answer is a
     * re-fit: a re-export at another size, or a picture that was fitted. */
    let restore = null;

    function build() {
      root.className = "viewer-image-mode";
      root.textContent = "";
      stage = document.createElement("div");
      stage.className = "viewer-image-stage";
      img = document.createElement("img");
      img.className = "viewer-image";
      /* Dragging the <img> to a file manager instead of panning the pane is
       * the browser's default and is never what was meant here. */
      img.draggable = false;
      img.addEventListener("load", onLoad);
      img.addEventListener("error", onError);
      stage.appendChild(img);
      root.appendChild(stage);

      stage.addEventListener("pointermove", onPointer, { passive: true });
      stage.addEventListener("pointerdown", onPointer, { passive: true });
      stage.addEventListener("wheel", onWheel, { passive: false });
      stage.addEventListener("dblclick", onDoubleClick);
      window.addEventListener("resize", onResize);
    }

    /* ------------------------------------------------------------------
     * Measuring
     * ------------------------------------------------------------------ */

    /* The room a FITTED picture gets: the stage's whole box. Not
     * `clientWidth`, which is net of whatever scrollbars the current zoom put
     * up - a fit computed against that is too small once it lands and the
     * scrollbars go, and the next double-click reads the picture as not
     * fitted and only nudges it (T1233). */
    function viewport() {
      if (!stage) return { vw: 0, vh: 0 };
      const box = stage.getBoundingClientRect();
      return { vw: box.width, vh: box.height };
    }

    function dpr() {
      const v = window.devicePixelRatio;
      return v > 0 ? v : 1;
    }

    /* Report a gesture or a measurement. The page always sends everything it
     * currently knows, so a dropped message costs a frame rather than leaving
     * the two sides disagreeing about the picture. */
    function report(event) {
      const v = viewport();
      post({
        type: "image",
        event: event,
        w: naturalWidth(),
        h: naturalHeight(),
        vw: v.vw,
        vh: v.vh,
        dpr: dpr(),
        vector: isVector(),
      });
    }

    /* Vector art has no pixel grid, so 100% means the drawing's own size
     * rather than one image pixel per device pixel.
     *
     * Told to us rather than sniffed: the picture is served from a sentinel
     * url with no extension on it, so the file's name — the only thing that
     * says which kind of art this is — never reaches the browser at all. */
    let vector = false;

    function isVector() {
      return vector;
    }

    /* The picture's own size, measured ONCE when it decodes and remembered.
     * It cannot be re-read later: this file sizes the <img> box itself, so a
     * fallback measurement taken after the first zoom would measure the zoom. */
    let natW = 0;
    let natH = 0;

    function measureNatural() {
      if (!img) {
        natW = 0;
        natH = 0;
        return;
      }
      const box = img.getBoundingClientRect();
      natW = img.naturalWidth || box.width || 0;
      natH = img.naturalHeight || box.height || 0;
    }

    function naturalWidth() {
      return natW;
    }

    function naturalHeight() {
      return natH;
    }

    /* ------------------------------------------------------------------
     * Applying what the native side decided
     * ------------------------------------------------------------------ */

    /* `next` is the CSS scale for the <img>'s natural box; `fit` says the
     * picture is at best-fit, which is the cue to recenter rather than hold an
     * anchor — a fresh fit belongs in the middle of the pane, not wherever the
     * last gesture left the scroll. */
    function setTransform(next, fit) {
      if (!img || !stage) return;
      const previous = scale;
      scale = next > 0 ? next : 1;
      const anchor = pending;
      pending = null;

      /* Held back until the first transform arrives (see `setImage`): a
       * 4000px screenshot laid out at its intrinsic size for one frame before
       * the fit lands is a visible lurch. */
      img.style.visibility = "visible";
      img.style.width = naturalWidth() * scale + "px";
      img.style.height = naturalHeight() * scale + "px";
      /* Nothing scrolls at best-fit, by definition - and a scrollbar the
       * rounding of the last pixel conjures up shrinks the viewport the fit
       * was computed for, so the next gesture reads a fitted picture as not
       * fitted (T1233). */
      stage.style.overflow = fit ? "hidden" : "";
      /* Hard pixels from 2x up: the only reason to magnify a screenshot that
       * far is to look at individual pixels, and a bilinear smear of them
       * answers no question anyone had. Below that, smooth. */
      img.style.imageRendering = scale * dpr() >= 2 && !isVector() ? "pixelated" : "auto";

      /* A reload the native side kept the zoom across: the same picture at
       * the same size, so the same place in it stays on screen (the Mac's
       * `reloadFromDisk`). The browser clamps at the edges. */
      const held = restore;
      restore = null;
      if (held && !fit) {
        stage.scrollLeft = held.left;
        stage.scrollTop = held.top;
        return;
      }

      if (fit || !anchor || previous <= 0) {
        centerScroll();
        return;
      }
      /* Keep the pointed-at point under the pointer: find where that point
       * of the picture landed at the new size and scroll by the difference.
       * Measured off the picture rather than the stage, because a picture
       * smaller than the pane sits centered with a margin that a zoom past
       * the pane's edge takes away (T1233). The browser clamps at the edges. */
      const box = img.getBoundingClientRect();
      stage.scrollLeft += box.left + anchor.u * box.width - anchor.x;
      stage.scrollTop += box.top + anchor.v * box.height - anchor.y;
    }

    /* A picture smaller than the pane is centered by the stage's own flexbox;
     * one larger than it opens at its top-left, the way a document does. */
    function centerScroll() {
      if (!stage) return;
      stage.scrollLeft = 0;
      stage.scrollTop = 0;
    }

    /* The pointer's last position at full precision. Chromium hands a
     * `dblclick` or `wheel` (a MouseEvent) whole CSS pixels, while a
     * PointerEvent keeps the fraction - and on a fitted 4000px screenshot one
     * CSS pixel is about three pixels of the picture, so anchoring a zoom on
     * the whole-pixel point lands up to three image pixels off the one the
     * user pointed at (T3222). On a 150% display the same truncation drops
     * a real mouse's device pixel, too. Mac's `locationInWindow` is
     * fractional, which is the precision this restores. */
    let pointer = null;

    function onPointer(event) {
      pointer = { x: event.clientX, y: event.clientY };
    }

    /* The precise point for `event`: the last pointer position when it is
     * the same point the whole-pixel event names (within the pixel it was
     * rounded to), else the event's own coordinates. */
    function pointFrom(event) {
      if (
        pointer &&
        Math.abs(pointer.x - event.clientX) < 1 &&
        Math.abs(pointer.y - event.clientY) < 1
      ) {
        return pointer;
      }
      return { x: event.clientX, y: event.clientY };
    }

    /* Where a gesture landed: the client point, and which point of the
     * picture is under it, as a fraction of the picture's box. */
    function anchorFrom(event) {
      if (!img) return null;
      const box = img.getBoundingClientRect();
      if (!(box.width > 0) || !(box.height > 0)) return null;
      const p = pointFrom(event);
      return {
        x: p.x,
        y: p.y,
        u: (p.x - box.left) / box.width,
        v: (p.y - box.top) / box.height,
      };
    }

    /* ------------------------------------------------------------------
     * Gestures
     * ------------------------------------------------------------------ */

    function onWheel(event) {
      /* Plain wheel is panning, which the scroll container already does. Only
       * a zooming wheel is ours — and it must be taken from Chromium, whose
       * own ctrl+wheel is PAGE zoom and knows nothing about this picture. */
      if (!event.ctrlKey) return;
      event.preventDefault();
      wheelTravel += event.deltaY;
      if (Math.abs(wheelTravel) < WHEEL_STEP_THRESHOLD) return;
      const up = wheelTravel < 0;
      wheelTravel = 0;
      pending = anchorFrom(event);
      report(up ? "zoom_in" : "zoom_out");
    }

    function onDoubleClick(event) {
      event.preventDefault();
      pending = anchorFrom(event);
      report("toggle");
    }

    function onResize() {
      report("viewport");
    }

    function onLoad() {
      measureNatural();
      report("loaded");
    }

    function onError() {
      report("failed");
    }

    /* ------------------------------------------------------------------
     * Entry points the native side calls
     * ------------------------------------------------------------------ */

    /* Show `url`, whose bytes the pane serves off disk. `name` titles the
     * document and is the alt text a screen reader gets. */
    function setImage(url, name, isVectorArt, keep) {
      /* Read before anything below can move it. A page with no picture yet
       * has nothing to keep. */
      restore = keep && stage ? { left: stage.scrollLeft, top: stage.scrollTop } : null;
      if (!stage) build();
      root.className = "viewer-image-mode";
      vector = !!isVectorArt;
      scale = 1;
      pending = null;
      wheelTravel = 0;
      natW = 0;
      natH = 0;
      img.alt = name || "";
      img.title = name || "";
      /* Cleared first so a re-point at the SAME url (a live reload carries a
       * new revision, but a re-render may not) still fires `load`. */
      img.removeAttribute("src");
      img.style.width = "";
      img.style.height = "";
      /* Nothing is shown until the native side has answered with a scale: the
       * intrinsic size is not the size this pane means, and one frame of it is
       * a visible lurch on anything bigger than the pane. */
      img.style.visibility = "hidden";
      /* Hidden still takes room: a picture laid out at its intrinsic size
       * puts scrollbars up, and the viewport measured at `load` would be the
       * pane minus those scrollbars - a best-fit that stops fitting the moment
       * it lands (T1233). */
      stage.style.overflow = "hidden";
      img.src = url;
      /* A cached image can be complete before the listener above ever runs. */
      if (img.complete && img.naturalWidth > 0) onLoad();
    }

    /* A keyboard zoom chord the native side saw first (ctrl +/-/0). Routed
     * back through the same report so there is exactly one path from a gesture
     * to a scale. */
    function zoom(action) {
      pending = null;
      report(action);
    }

    /* Leaving image mode: drop the bitmap so a pane showing a document is not
     * still holding a decoded picture. */
    function clear() {
      if (img) img.removeAttribute("src");
      stage = null;
      img = null;
      window.removeEventListener("resize", onResize);
    }

    return {
      setImage: setImage,
      setImageTransform: setTransform,
      zoom: zoom,
      clear: clear,
    };
  }

  return { init: init };
})();
