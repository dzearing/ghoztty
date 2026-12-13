# FrameLabScene (T2394) - the T2373 frame lab's LIVE scorer: what each frame of
# a resize should have shown, worked out from where the window and its
# dividers actually are in that frame, and scored against it.
#
# THE GAP THIS EXISTS FOR. FrameScore (T2381) scores a frame against a FIXED
# scene, and FrameLabCard's New-FrameLabCardRegion builds one card's region
# from a rect the caller already knows. During a live drag every card moves
# every frame, so the scene has to be inferred per frame - and it must NOT be
# inferred from the cards themselves. A stale-size frame (B2) is exactly one
# whose content disagrees with where its pane is; a scene read off the content
# would agree with it and call the frame clean.
#
# THE MODEL. Two halves, measured once and applied per frame:
#
#   Edges (GfsEdge)   the lines that move: window-right / window-bottom (found
#                     by scanning in from a solid BACKDROP behind the window
#                     until the backdrop stops), a divider or the sidebar's
#                     edge (scanning for its own colour). Each is located on
#                     several scan lines and the median taken, so one planted
#                     defect on one line cannot move it. Never the card's
#                     colours: nothing about a card can move an edge.
#   Cards (GfsCard)   each pane's test card: its colours, cell size and theme
#                     padding, and for each side (L T R B) the edge it rides
#                     on plus a fixed offset - or a fixed coordinate.
#
# Calibrate() measures the cards on a STILL frame at launch, where the card is
# settled and so may be read: the ring's bounding box, the padding around it,
# the cell size from the ring's thickness, and every side's offset from its
# edge. After that each frame's card rect is edge + offset, its grid is what
# the app computes for that rect (floor((W - pads) / cell)), and the FsScene
# for the frame is built the way New-FrameLabCardRegion builds it.
#
# PER FRAME the scorer records: failing or not, the tracked edges' positions
# (for Measure-FrameMotion), how long the scoring took, and - for a failing
# frame only - its FsFindings. A frame on which an anchoring edge cannot be
# located is FAILING with an 'LOC' finding: a frame whose geometry cannot be
# read is not a frame that can be passed.
#
# It is a GfcScorer (AsScorer()) so it runs on FrameCapture's worker thread.
# Compiled with csc against FrameScore's and FrameCapture's dlls, cached in
# %TEMP% by source + reference hash (the same shape as both of those).
#
# Acceptance: test\win32\frame-lab-scene.ps1 (no app, no window).
# ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).

. (Join-Path $PSScriptRoot 'FrameScore.ps1')
. (Join-Path $PSScriptRoot 'FrameCapture.ps1')
. (Join-Path $PSScriptRoot 'FrameLabCard.ps1')

$script:FrameLabSceneSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;

// One edge that moves during an interaction.
public sealed class GfsEdge {
    public string Name = "";
    public string Kind = "";            // window-left | window-top | window-right | window-bottom | divider | sidebar-edge | pane-top
    public bool Vertical = true;        // a vertical edge (an x), scanned along rows
    public int[] Lines = new int[0];    // the rows (Vertical) or columns scanned
    public int From, To;                // scan range along each line, From toward To, inclusive
    public int Color;
    public bool Until;                  // true: stop at the first pixel NOT near Color (a backdrop)
                                        // false: stop at the first pixel near it (a divider)
    public int Tol = 8;
    // T2398. Open: a backdrop edge whose scan starts on the work area's own
    // boundary. A line whose first pixel is already the window (no backdrop at
    // all) puts the edge AT that boundary instead of not finding it - a
    // maximized or snapped window fills the work area and has no backdrop
    // beyond it. Without Open such a line finds nothing (T2397's rule).
    public bool Open;
    // CarryX / CarryY: EARLIER edges whose displacement from where Calibrate
    // found them moves this edge's scan - x coordinates by CarryX's, y by
    // CarryY's (a vertical edge's From/To are x, its Lines y). So a divider
    // carried by window-left/window-top is still scanned from inside its pane
    // after the whole window has moved. CarryX2 / CarryY2 name the FAR edge on
    // the same axis (window-right / window-bottom): with both located the map
    // is affine - x' = X' + (x - X) * (X2' - X') / (X2 - X) - so a scan that
    // started inside a pane of a ratio split is still inside it after the
    // window has been resized as well as moved (a maximize, a snap).
    public string CarryX, CarryY, CarryX2, CarryY2;
    // T4287: Shade > 0 (a backdrop edge): a pixel that is the backdrop DARKENED -
    // every channel the same fraction k of Color's, Shade <= k <= 1, within
    // Tol - is still backdrop. A restored Windows 11 window casts a DWM shadow
    // over what is behind it (to about 0.4x at its darkest), and a scan that
    // stopped at the shadow put the window's edge 22-75 px past its frame.
    // The window's own border is not a darkening of the backdrop, so the scan
    // still stops on it.
    public double Shade;
    // T4289. Ground >= 0 (a divider in a gap, scanned from inside its pane):
    // the edge is a MARK - the first run of pixels that are not Ground (the
    // gap's own colour) and near none of Skip (the cards' colours, which the
    // scan crosses first) - and its position is that run's CENTRE (rounded
    // down), not a boundary. The real app paints the divider it is dragging
    // differently from the one at rest: at rest a 3 px line in the middle of
    // the gutter, the rest of it gap-coloured; held, the whole 8 px gutter -
    // the accent, faded in over a few frames, and a soft fringe. A scan for
    // the rest colour found nothing once the drag started (T4289), and a
    // scan for any boundary would jump at the grab; both paintings share a
    // centre. Color is still the rest colour, for reporting.
    // Skip is the scanned pane's own card; Stop the other cards' colours - a
    // line that reaches one before any mark crossed a gap with no divider
    // painted in it (a frame the app left blank) and finds nothing there.
    public int Ground = -1;
    public int[] Skip = new int[0];
    public int[] Stop = new int[0];
    // T4290. SkipLead (a stop-at-Color edge): a line that STARTS on Color
    // crosses that run before it looks for Color. The sidebar edge is scanned
    // leftward from inside the first pane for the window background, and a
    // pane's content can be narrower than the pane mid-resize (its program
    // has not redrawn at the new width yet): the scan then started in the
    // background strip past the content and "found" the edge where it began,
    // 730 px from the real one. Crossing the strip finds the content's left
    // ring and stops at the background beyond it, as on a settled frame.
    public bool SkipLead;
    // T4299. Through (the sidebar edge in a theme that frames the sidebar):
    // Color is the window background between the sidebar and the first pane,
    // and the sidebar is NOT that colour - the elevated and glass themes draw
    // it as a card of its own, a gradient with a 1 px border that is a
    // different colour on every row. So the scan, from inside the first
    // pane, crosses a leading Color run (T4290's strip past narrower
    // content), then the pane (anything that is not Color), then the Color
    // run between the pane and the sidebar, and the edge is where that run
    // ends: the first pixel past it that is not Color, whatever it is.
    public bool Through;
    // Position is a pixel BOUNDARY: scanning upward it is the found pixel's
    // coordinate (where the thing starts); scanning downward it is one past it
    // (an exclusive right/bottom bound). So window-right scanned in from the
    // backdrop is the window's exclusive right, and a divider scanned from the
    // pane on its left is that pane's exclusive right.
}

// x' = To + (x - From) * Scale: where a carried scan coordinate lands (T2398).
public struct GfsMap {
    public readonly double From, To, Scale;
    public GfsMap(double from, double to, double scale) { From = from; To = to; Scale = scale; }
    public static readonly GfsMap Identity = new GfsMap(0, 0, 1);
    public int Apply(int x) { return (int)Math.Round(To + (x - From) * Scale); }
}

// One pane's test card, and which edge each of its sides rides on.
public sealed class GfsCard {
    public string Name = "";
    public int Bg = -1, Ring = -1, Glyph = -1;
    public int[] Extra = new int[0];
    public int CellW, CellH;
    public int PadL, PadT, PadR = -1, PadB = -1;   // -1: same as the opposite side
    public int Scale = 2, Radius;
    public int RadiusCorners = 15;                // T4325: the corners Radius rounds (the pane card's own)
    public int WinRadius, WinCorners;             // T4287: FsRegion's, the window's rounded corners
    public string[] Anchor = new string[4];       // L T R B: an edge name, or null = fixed
    public int[] Offset = new int[4];             // side = edge + Offset (fixed: the coordinate)
    public FsBox Still;                           // the pane as Calibrate measured it
    public FsBox StillRing;
    // T2398: the same offsets measured on a MAXIMIZED still frame. A maximized
    // window has no border, and its caption need not be the restored one's
    // height, so a maximized frame's panes sit at other offsets from the edges.
    public int[] OffsetMax = new int[4];
    public FsBox StillMax;
    // T4289: the pane's rect as the geometry measured it (empty: none). The
    // padding Calibrate grows the card through is the gap's colour too, and a
    // box grown into the gap puts the gap's own paint - a held divider's
    // accent, the fringe where it meets the crossing gap - inside the card.
    public FsBox Limit;
    // T4296: the same for the MAXIMIZED still frame - the pane's rect while
    // maximized. Without it the maximized padding grew through the window's
    // own background (the sidebar gutter is the padding's colour) and read
    // 18 px where the restored still, held by Limit, read 3.
    public FsBox LimitMax;
    // T4293: the grid the card is HELD at under a divider drag (D105) - the
    // still frame's, then whatever grid it last showed flush with its pane
    // (a reflow at a rest). -1: none.
    public int HeldCols = -1, HeldRows = -1;
    public int ShownCols, ShownRows;    // the grid its ring measured on the frame being scored
}

public sealed class GfsRecord {
    public long Index, Qpc;
    public bool Failing;
    public bool Maximized;              // every Open edge sat on its boundary (T2398)
    // T2727: which pane set the frame was scored against - 0 the scorer's own
    // (the one the run starts on), k its States[k-1]. A failing frame carries
    // the state that came closest (fewest findings).
    public int State;
    public int Held;                    // T4293: cards that passed on their held grid
    public double[] Edges;              // per GfsSceneScorer.Edges, NaN = not located
    public FsFinding[] Findings;        // failing frames only
    public double Ms;                   // scoring time
    public string Classes() {
        if (Findings == null || Findings.Length == 0) return "none";
        var s = new List<string>();
        foreach (var f in Findings) if (!s.Contains(f.Cls)) s.Add(f.Cls);
        s.Sort();
        return string.Join(",", s.ToArray());
    }
}

public sealed class GfsSceneScorer {
    public readonly List<GfsEdge> Edges = new List<GfsEdge>();
    public readonly List<GfsCard> Cards = new List<GfsCard>();
    public readonly List<FsElement> Elements = new List<FsElement>();   // static elements
    public int[] Flash = new int[0];
    public int Tol = 8, PosTol = 1;
    public int GlyphRow = 2, GlyphCol = 3;      // FrameLabCard's layout constants
    public long Scored, FailingCount, UnlocatedCount, Errors;
    readonly object gate = new object();
    readonly List<GfsRecord> records = new List<GfsRecord>();

    public GfsRecord[] Records { get { lock (gate) return records.ToArray(); } }

    public int EdgeIndex(string name) {
        for (int i = 0; i < Edges.Count; i++) if (Edges[i].Name == name) return i;
        return -1;
    }

    // ---- locating edges ----------------------------------------------------

    public static double Locate(FsFrame f, GfsEdge e) { bool open; return Locate(f, e, GfsMap.Identity, GfsMap.Identity, out open); }

    // mx/my: where the carrying edges have taken x and y (CarryX[2] /
    // CarryY[2]). open: a majority of the lines met no backdrop and an Open
    // edge put the edge on its boundary.
    public static double Locate(FsFrame f, GfsEdge e, GfsMap mx, GfsMap my, out bool open) {
        open = false;
        if (e.Ground >= 0 && !e.Until) return LocateMark(f, e, mx, my);
        var found = new List<int>();
        GfsMap along = e.Vertical ? mx : my, across = e.Vertical ? my : mx;
        int from = along.Apply(e.From), to = along.Apply(e.To);
        int step = to >= from ? 1 : -1;
        int opened = 0;
        foreach (int line0 in e.Lines) {
            int line = across.Apply(line0);
            if (line < 0 || line >= (e.Vertical ? f.H : f.W)) continue;
            if (e.Through) {
                int phase = 0;   // 0: a leading Color run, 1: the pane, 2: the Color run past it
                for (int i = from; step > 0 ? i <= to : i >= to; i += step) {
                    if (i < 0 || i >= (e.Vertical ? f.W : f.H)) continue;
                    bool nearT = GhozttyFrameScore.Near(e.Vertical ? f.At(i, line) : f.At(line, i), e.Color, e.Tol);
                    if (phase == 0) { if (!nearT) phase = 1; continue; }
                    if (phase == 1) { if (nearT) phase = 2; continue; }
                    if (!nearT) { found.Add(step > 0 ? i : i + 1); break; }
                }
                continue;
            }
            // A backdrop scan must cross some backdrop first: a window that has
            // grown past the capture rect has no edge in it to find - unless
            // the edge is Open, when the window starting on the very first
            // pixel IS the edge, on the boundary.
            bool seen = false, first = true;
            for (int i = from; step > 0 ? i <= to : i >= to; i += step) {
                if (i < 0 || i >= (e.Vertical ? f.W : f.H)) continue;
                int px = e.Vertical ? f.At(i, line) : f.At(line, i);
                bool near = GhozttyFrameScore.Near(px, e.Color, e.Tol) || (e.Shade > 0 && Shaded(px, e.Color, e.Shade, e.Tol));
                if (e.Until && !seen) {
                    if (near) seen = true;
                    else {
                        if (e.Open && first) { found.Add(step > 0 ? i : i + 1); opened++; }
                        break;
                    }
                }
                if (e.SkipLead && !e.Until && !seen) {
                    if (near) { first = false; continue; }
                    seen = true;
                }
                first = false;
                if (near != e.Until) { found.Add(step > 0 ? i : i + 1); break; }
            }
        }
        // A majority of the lines must agree there is an edge at all.
        if (found.Count * 2 <= e.Lines.Length) return double.NaN;
        open = opened * 2 > e.Lines.Length;
        found.Sort();
        return found[found.Count / 2];
    }

    // T4289: a mark edge (GfsEdge.Ground) - the centre of the first run of
    // mark pixels along each line, the median over the lines that found one.
    static bool IsMark(int px, GfsEdge e) {
        if (GhozttyFrameScore.Near(px, e.Ground, e.Tol)) return false;
        foreach (int s in e.Skip) if (GhozttyFrameScore.Near(px, s, e.Tol)) return false;
        return !IsStop(px, e);
    }

    static bool IsStop(int px, GfsEdge e) {
        foreach (int s in e.Stop) if (GhozttyFrameScore.Near(px, s, e.Tol)) return true;
        return false;
    }

    static double LocateMark(FsFrame f, GfsEdge e, GfsMap mx, GfsMap my) {
        var found = new List<int>();
        GfsMap along = e.Vertical ? mx : my, across = e.Vertical ? my : mx;
        int from = along.Apply(e.From), to = along.Apply(e.To);
        int step = to >= from ? 1 : -1;
        int lim = e.Vertical ? f.W : f.H;
        foreach (int line0 in e.Lines) {
            int line = across.Apply(line0);
            if (line < 0 || line >= (e.Vertical ? f.H : f.W)) continue;
            int start = -1, end = -1;
            for (int i = from; step > 0 ? i <= to : i >= to; i += step) {
                if (i < 0 || i >= lim) continue;
                int px = e.Vertical ? f.At(i, line) : f.At(line, i);
                if (start < 0 && IsStop(px, e)) break;
                bool mark = IsMark(px, e);
                if (start < 0) { if (mark) start = end = i; }
                else if (mark) end = i;
                else break;
            }
            if (start >= 0) found.Add((start + end) / 2);
        }
        if (found.Count * 2 <= e.Lines.Length) return double.NaN;
        found.Sort();
        return found[found.Count / 2];
    }

    // Is px the colour c darkened: one k in [minK, 1] with every channel of px
    // within tol of k times c's?
    public static bool Shaded(int px, int c, double minK, int tol) {
        double lo = minK, hi = 1.0;
        for (int sh = 16; sh >= 0; sh -= 8) {
            int v = (px >> sh) & 255, b = (c >> sh) & 255;
            if (b == 0) { if (v > tol) return false; continue; }
            double k0 = (double)(v - tol) / b, k1 = (double)(v + tol) / b;
            if (k0 > lo) lo = k0;
            if (k1 < hi) hi = k1;
            if (lo > hi) return false;
        }
        return true;
    }

    public double[] LocateAll(FsFrame f) { bool[] open; return LocateAll(f, out open); }

    // Every edge in list order, each carried by the earlier edges it names
    // (their displacement from StillPos, the still frame's positions; before
    // Calibrate there is none). An edge whose carrier was not located is not
    // located either.
    public double[] LocateAll(FsFrame f, out bool[] open) {
        var p = new double[Edges.Count];
        open = new bool[Edges.Count];
        for (int i = 0; i < Edges.Count; i++) {
            GfsMap mx, my;
            if (!Carry(Edges[i].CarryX, Edges[i].CarryX2, i, p, out mx) || !Carry(Edges[i].CarryY, Edges[i].CarryY2, i, p, out my)) { p[i] = double.NaN; continue; }
            bool o;
            p[i] = Locate(f, Edges[i], mx, my, out o);
            open[i] = o;
        }
        return p;
    }

    public double[] StillPos;           // the still frame's edge positions, set by Calibrate

    // The map one axis's carriers give: identity before Calibrate or with no
    // carrier; a translation by the near edge's displacement; affine over the
    // near and far edges when both are named and located. False: a carrier
    // was not located (or is not an earlier edge), so neither is this edge.
    bool Carry(string near, string far, int i, double[] p, out GfsMap m) {
        m = GfsMap.Identity;
        if (string.IsNullOrEmpty(near) || StillPos == null) return true;
        int k = EdgeIndex(near);
        if (k < 0 || k >= i || double.IsNaN(p[k]) || double.IsNaN(StillPos[k])) return false;
        double scale = 1.0;
        if (!string.IsNullOrEmpty(far)) {
            int k2 = EdgeIndex(far);
            if (k2 < 0 || k2 >= i || double.IsNaN(p[k2]) || double.IsNaN(StillPos[k2])) return false;
            double span = StillPos[k2] - StillPos[k];
            if (span > 0) scale = (p[k2] - p[k]) / span;
        }
        m = new GfsMap(StillPos[k], p[k], scale);
        return true;
    }

    // A frame whose every Open edge sat on its boundary shows the window
    // maximized (it fills the work area on all four sides). A snapped window
    // keeps a side with backdrop beyond it, so it is not.
    public bool IsMaximized(bool[] open) {
        bool any = false;
        for (int i = 0; i < Edges.Count; i++) {
            if (!Edges[i].Open) continue;
            if (!open[i]) return false;
            any = true;
        }
        return any;
    }

    public bool MaxCalibrated;          // CalibrateMaximized succeeded

    // T2727: the OTHER pane sets a trigger shows mid-run (hero, a second tab,
    // a split), each its own calibrated scorer. A frame the scorer's own scene
    // does not pass is scored against each in turn; the first that passes it
    // is the frame's state, and a frame no state passes fails. Their records
    // are never kept - every record lands here.
    public readonly List<GfsSceneScorer> States = new List<GfsSceneScorer>();
    public string StateName = "";

    // ---- the card layout (FrameLabCard's rules, in C#) ---------------------

    public int GlyphScale(int cols, int rows, int scale) {
        for (int s = scale; s >= 1; s--)
            if (cols >= GlyphCol + 3 * 2 * s + 2 && rows >= GlyphRow + 5 * s + 2) return s;
        return 0;
    }

    static int PadR(GfsCard c) { return c.PadR >= 0 ? c.PadR : c.PadL; }
    static int PadB(GfsCard c) { return c.PadB >= 0 ? c.PadB : c.PadT; }

    // The grid the app derives for a pane rect.
    public static int ColsFor(GfsCard c, FsBox pane) { return c.CellW <= 0 ? 0 : Math.Max(0, (pane.W - c.PadL - PadR(c)) / c.CellW); }
    public static int RowsFor(GfsCard c, FsBox pane) { return c.CellH <= 0 ? 0 : Math.Max(0, (pane.H - c.PadT - PadB(c)) / c.CellH); }

    // ---- D105's held grid (T4293) -------------------------------------------
    // Under a divider drag both sides KEEP the grid they had (D105 option o1,
    // T2459) and reflow once at a HoldRestMs rest or the release. So a card
    // whose grid is not its pane's may be its held grid, drawn from the pane's
    // top-left: inset in a pane that grew, cut off by one that shrank. Only a
    // grid that is neither is a B2 - and a held grid still on screen
    // HoldRestMs + HoldGraceMs after every edge stopped is one too (the reflow
    // never came).
    public bool HoldGrid;
    public double HoldRestMs = 150, HoldGraceMs = 100;
    // How far a held card may sit from where the located divider puts its
    // pane, px (-1: a cell less 2 on each axis). Mid-drag the app paints the
    // held divider as a short accent mark at one end of the gutter rather
    // than filling it (2026-12-11: accent 864-865 in an 858-866 gutter going
    // left, at the other end coming back; T4294), so the mark's centre runs
    // 3-8 px from the gutter's and every card riding it is placed that far
    // off. So a held card is placed loosely and SIZED exactly: its ring must
    // measure the held grid to PosTol on every side the pane does not cut.
    public int HoldShiftTol = -1;
    public long QpcFrequency = Stopwatch.Frequency;
    public long HeldFrames;
    double[] lastPos;
    long lastMoveQpc;

    // The FsRegion a card HELD at cols x rows must match in pane `pane`.
    public FsRegion HeldRegionFor(GfsCard c, FsBox pane, int cols, int rows) {
        var r = RegionFor(c, pane);
        if (c.Ring < 0 || c.CellW <= 0 || c.CellH <= 0) return r;
        int gw = c.PadL + cols * c.CellW, gh = c.PadT + rows * c.CellH;   // the ring's outer right/bottom
        int sx = ShiftX(c), sy = ShiftY(c);
        int clipped = 0, rr, rb;
        // A side the pane may cut (within the shift) is not required.
        if (pane.X0 + gw + sx > pane.X1) { clipped |= 4; rr = pane.X1; } else rr = Math.Min(pane.X1, pane.X0 + gw + PadR(c) + sx);
        if (pane.Y0 + gh + sy > pane.Y1) { clipped |= 8; rb = pane.Y1; } else rb = Math.Min(pane.Y1, pane.Y0 + gh + PadB(c) + sy);
        r.Clipped = clipped;
        r.CutTol = Math.Max((clipped & 4) != 0 ? sx : 0, (clipped & 8) != 0 ? sy : 0);
        r.RingBox = new FsBox(pane.X0, pane.Y0, rr, rb);
        r.Slack = new int[] { c.PadL + sx, c.PadT + sy, Math.Max(0, rr - pane.X0 - gw) + sx, Math.Max(0, rb - pane.Y0 - gh) + sy };
        r.Glyph = c.Glyph; r.GlyphW = 0; r.GlyphH = 0;
        int s = GlyphScale(cols, rows, c.Scale);
        if (s > 0 && c.Glyph >= 0) {
            int gx1 = pane.X0 + c.PadL + (GlyphCol + 3 * 2 * s) * c.CellW, gy1 = pane.Y0 + c.PadT + (GlyphRow + 5 * s) * c.CellH;
            // A glyph the shrinking pane cuts is still the card's colour, but
            // its size cannot be read.
            if (gx1 <= pane.X1 && gy1 <= pane.Y1) { r.GlyphW = 3 * 2 * s * c.CellW; r.GlyphH = 5 * s * c.CellH; }
        } else r.Glyph = -1;
        return r;
    }

    int ShiftX(GfsCard c) { return HoldShiftTol >= 0 ? HoldShiftTol : Math.Max(0, c.CellW - 2); }
    int ShiftY(GfsCard c) { return HoldShiftTol >= 0 ? HoldShiftTol : Math.Max(0, c.CellH - 2); }

    // The held card's ring, measured: it must span the held grid exactly
    // (PosTol) - or, on a side the pane cut, the held grid must really run
    // past the pane there. The size, not the place, is what a held grid is.
    string HeldSizeMiss(GfsCard c, FsRegion hr, FsResult res, int cols, int rows) {
        FsBox ring;
        if (!res.Rings.TryGetValue(c.Name, out ring)) return "no ring";
        int cut; if (!res.Cut.TryGetValue(c.Name, out cut)) cut = 0;
        int w = cols * c.CellW, h = rows * c.CellH;
        // Cut: no wider than the held grid, and that grid reaches the cut.
        bool badW = (cut & 4) == 0 ? Math.Abs(ring.W - w) > PosTol
            : ring.W > w + PosTol || ring.X0 + w < hr.RingBox.X1 - hr.CutTol - PosTol;
        if (badW) return string.Format("ring {0}px wide{1}, the held {2} columns are {3}px", ring.W, (cut & 4) != 0 ? " to the cut" : "", cols, w);
        bool badH = (cut & 8) == 0 ? Math.Abs(ring.H - h) > PosTol
            : ring.H > h + PosTol || ring.Y0 + h < hr.RingBox.Y1 - hr.CutTol - PosTol;
        if (badH) return string.Format("ring {0}px tall{1}, the held {2} rows are {3}px", ring.H, (cut & 8) != 0 ? " to the cut" : "", rows, h);
        return null;
    }

    // How long every located edge has sat still, as of a frame at qpc with
    // these positions (0 when one moved since the last frame, or none came
    // before). Reads the scorer's motion state; ScoreFrame moves it.
    double RestMsAt(double[] pos, long qpc) {
        if (lastPos == null) return 0;
        for (int i = 0; i < pos.Length && i < lastPos.Length; i++) {
            if (double.IsNaN(pos[i]) || double.IsNaN(lastPos[i])) continue;
            if (Math.Abs(pos[i] - lastPos[i]) > PosTol) return 0;
        }
        return (qpc - lastMoveQpc) * 1000.0 / Math.Max(1, QpcFrequency);
    }

    void NoteMotion(double[] pos, long qpc) {
        if (RestMsAt(pos, qpc) == 0) lastMoveQpc = qpc;
        if (lastPos == null) lastPos = (double[])pos.Clone();
        for (int i = 0; i < pos.Length; i++) if (!double.IsNaN(pos[i])) lastPos[i] = pos[i];
    }

    // Start the held grids over from the still frame's.
    public void ResetHold() {
        lastPos = null; lastMoveQpc = 0;
        foreach (var c in Cards) {
            if (c.Still.IsEmpty || c.CellW <= 0) { c.HeldCols = -1; c.HeldRows = -1; continue; }
            c.HeldCols = ColsFor(c, c.Still); c.HeldRows = RowsFor(c, c.Still);
        }
    }

    // The FsRegion a card must match when its pane is `pane`: what
    // New-FrameLabCardRegion builds for the grid the app derives from the rect.
    public FsRegion RegionFor(GfsCard c, FsBox pane) {
        var r = new FsRegion();
        r.Name = c.Name; r.Card = pane; r.Bg = c.Bg; r.Ring = c.Ring; r.Glyph = c.Glyph;
        r.Extra = c.Extra; r.Radius = c.Radius; r.RadiusCorners = c.RadiusCorners; r.WinRadius = c.WinRadius; r.WinCorners = c.WinCorners;
        if (c.Ring < 0 || c.CellW <= 0 || c.CellH <= 0) { r.Glyph = -1; return r; }
        int cols = Math.Max(0, (pane.W - c.PadL - PadR(c)) / c.CellW);
        int rows = Math.Max(0, (pane.H - c.PadT - PadB(c)) / c.CellH);
        r.RingW = c.CellW; r.RingH = c.CellH;
        r.Slack = new int[] { c.PadL, c.PadT, Math.Max(0, pane.W - c.PadL - cols * c.CellW), Math.Max(0, pane.H - c.PadT - rows * c.CellH) };
        int s = GlyphScale(cols, rows, c.Scale);
        if (s > 0 && c.Glyph >= 0) { r.GlyphW = 3 * 2 * s * c.CellW; r.GlyphH = 5 * s * c.CellH; }
        else r.Glyph = -1;
        return r;
    }

    // Where the card's pane is, given the frame's edge positions; false (and
    // the missing edge's name) when an anchoring edge was not located.
    public bool PaneFor(GfsCard c, double[] pos, out FsBox pane, out string missing) { return PaneFor(c, pos, false, out pane, out missing); }

    public bool PaneFor(GfsCard c, double[] pos, bool max, out FsBox pane, out string missing) {
        int[] v = new int[4];
        int[] off = max ? c.OffsetMax : c.Offset;
        missing = null;
        for (int sd = 0; sd < 4; sd++) {
            string a = c.Anchor[sd];
            if (string.IsNullOrEmpty(a)) { v[sd] = off[sd]; continue; }
            int k = EdgeIndex(a);
            if (k < 0) throw new ArgumentException("card " + c.Name + " rides on an unknown edge '" + a + "'");
            if (double.IsNaN(pos[k])) { missing = a; pane = new FsBox(); return false; }
            v[sd] = (int)Math.Round(pos[k]) + off[sd];
        }
        pane = new FsBox(v[0], v[1], v[2], v[3]);
        return true;
    }

    public FsScene SceneFor(double[] pos, List<string> missing) { return SceneFor(pos, missing, false); }

    public FsScene SceneFor(double[] pos, List<string> missing, bool max) {
        var s = new FsScene();
        s.Flash = Flash; s.Tol = Tol; s.PosTol = PosTol;
        foreach (var c in Cards) {
            FsBox pane; string miss;
            if (!PaneFor(c, pos, max, out pane, out miss)) { missing.Add(c.Name + " (" + miss + ")"); continue; }
            s.Regions.Add(RegionFor(c, pane));
        }
        s.Elements.AddRange(Elements);
        return s;
    }

    // ---- calibration on a still frame ----------------------------------------

    // Measures every card on a settled frame: the ring's bounding box, the
    // padding around it (grown outward through the card's Extra colours), the
    // cell size from the ring's left and top thickness, and each side's offset
    // from the edge it rides on. Returns the reasons it could not, if any.
    public List<string> Calibrate(FsFrame f) {
        var why = new List<string>();
        StillPos = null; MaxCalibrated = false;
        for (int i = 0; i < Edges.Count; i++)
            foreach (string cn in new string[] { Edges[i].CarryX, Edges[i].CarryY, Edges[i].CarryX2, Edges[i].CarryY2 }) {
                if (string.IsNullOrEmpty(cn)) continue;
                int k = EdgeIndex(cn);
                if (k < 0 || k >= i) why.Add("edge " + Edges[i].Name + " is carried by '" + cn + "', which is not an earlier edge");
            }
        double[] pos = LocateAll(f);
        for (int i = 0; i < Edges.Count; i++)
            if (double.IsNaN(pos[i])) why.Add("edge " + Edges[i].Name + " not located on the still frame");
        foreach (var c in Cards) {
            FsBox ring, box; int th, tv;
            if (!MeasureCard(f, c, "the still frame", why, out ring, out box, out th, out tv, true)) continue;
            c.CellW = th; c.CellH = tv;
            c.Still = box;
            c.StillRing = ring;
            c.PadL = ring.X0 - box.X0; c.PadT = ring.Y0 - box.Y0;
            SetOffsets(c, box, pos, c.Offset, why);
            // The still frame must itself score clean against what was measured,
            // or the scene is wrong before the drag starts.
            FsRegion reg = RegionFor(c, c.Still);
            if (reg.Slack[2] >= c.CellW + PadR(c) + PosTol || reg.Slack[3] >= c.CellH + PadB(c) + PosTol)
                why.Add(string.Format("card {0}: padding right/bottom {1}/{2} is more than a cell plus the pad - the pads given do not match the app", c.Name, reg.Slack[2], reg.Slack[3]));
        }
        StillPos = pos;
        if (why.Count == 0) {
            var miss = new List<string>();
            FsResult res = GhozttyFrameScore.Score(f, SceneFor(pos, miss));
            foreach (var fd in res.Findings) why.Add("the still frame does not score clean: " + fd);
        }
        ResetHold();
        return why;
    }

    // T2398: the same measurement on a still frame of the window MAXIMIZED,
    // after Calibrate. Every Open edge must sit on its boundary there (or the
    // frame is not of a maximized window), the cell size and padding must be
    // the restored ones, and the frame must score clean against the offsets
    // it yields. Until this succeeds a maximized frame cannot be scored.
    public List<string> CalibrateMaximized(FsFrame f) {
        var why = new List<string>();
        MaxCalibrated = false;
        if (StillPos == null) { why.Add("calibrate the restored still frame before the maximized one"); return why; }
        bool[] open;
        double[] pos = LocateAll(f, out open);
        for (int i = 0; i < Edges.Count; i++)
            if (double.IsNaN(pos[i])) why.Add("edge " + Edges[i].Name + " not located on the maximized still frame");
        if (why.Count == 0 && !IsMaximized(open)) {
            var shut = new List<string>();
            for (int i = 0; i < Edges.Count; i++) if (Edges[i].Open && !open[i]) shut.Add(Edges[i].Name);
            why.Add("the maximized still frame does not show a maximized window: backdrop beyond " + (shut.Count > 0 ? string.Join(", ", shut.ToArray()) : "(no Open edge in this scene)"));
            return why;
        }
        foreach (var c in Cards) {
            FsBox ring, box; int th, tv;
            if (!MeasureCard(f, c, "the maximized still frame", why, out ring, out box, out th, out tv, c.LimitMax)) continue;
            if (th != c.CellW || tv != c.CellH)
                why.Add(string.Format("card {0}: the maximized still frame's cell is {1}x{2}, the restored one's {3}x{4}", c.Name, th, tv, c.CellW, c.CellH));
            if (ring.X0 - box.X0 != c.PadL || ring.Y0 - box.Y0 != c.PadT)
                why.Add(string.Format("card {0}: the maximized still frame's padding is {1}/{2}, the restored one's {3}/{4}", c.Name, ring.X0 - box.X0, ring.Y0 - box.Y0, c.PadL, c.PadT));
            c.StillMax = box;
            SetOffsets(c, box, pos, c.OffsetMax, why);
        }
        if (why.Count == 0) {
            var miss = new List<string>();
            FsResult res = GhozttyFrameScore.Score(f, SceneFor(pos, miss, true));
            foreach (var fd in res.Findings) why.Add("the maximized still frame does not score clean: " + fd);
            foreach (var m in miss) why.Add("the maximized still frame: no pane for " + m);
        }
        MaxCalibrated = why.Count == 0;
        return why;
    }

    // A card on a settled frame: its ring's bounding box, the cell size from
    // the ring's left and top thickness, and the pane grown outward from the
    // ring through the card's Extra colours (its padding).
    bool MeasureCard(FsFrame f, GfsCard c, string what, List<string> why, out FsBox ring, out FsBox box, out int th, out int tv) {
        return MeasureCard(f, c, what, why, out ring, out box, out th, out tv, false);
    }

    // limit: never grow past the card's Limit (the restored still frame only -
    // a maximized window's panes are elsewhere, and bounded by LimitMax).
    bool MeasureCard(FsFrame f, GfsCard c, string what, List<string> why, out FsBox ring, out FsBox box, out int th, out int tv, bool limit) {
        return MeasureCard(f, c, what, why, out ring, out box, out th, out tv, limit ? c.Limit : new FsBox());
    }

    // lim: the pane rect the padding may not grow past (empty: unbounded).
    bool MeasureCard(FsFrame f, GfsCard c, string what, List<string> why, out FsBox ring, out FsBox box, out int th, out int tv, FsBox limBox) {
        ring = new FsBox(); box = new FsBox(); th = 0; tv = 0;
        if (c.Ring < 0) { why.Add("card " + c.Name + " has no ring to calibrate from"); return false; }
        bool any = false; int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
        for (int y = 0; y < f.H; y++)
            for (int x = 0; x < f.W; x++)
                if (GhozttyFrameScore.Near(f.At(x, y), c.Ring, Tol)) {
                    if (!any) { x0 = x; y0 = y; x1 = x + 1; y1 = y + 1; any = true; }
                    if (x < x0) x0 = x; if (y < y0) y0 = y;
                    if (x + 1 > x1) x1 = x + 1; if (y + 1 > y1) y1 = y + 1;
                }
        if (!any) { why.Add("card " + c.Name + ": ring colour not on " + what); return false; }
        ring = new FsBox(x0, y0, x1, y1);
        int my = (y0 + y1) / 2, mx = (x0 + x1) / 2;
        while (x0 + th < x1 && GhozttyFrameScore.Near(f.At(x0 + th, my), c.Ring, Tol)) th++;
        while (y0 + tv < y1 && GhozttyFrameScore.Near(f.At(mx, y0 + tv), c.Ring, Tol)) tv++;
        int l = x0, t = y0, r = x1, b = y1;
        bool lim = !limBox.IsEmpty;
        int lx0 = lim ? Math.Min(limBox.X0, x0) : 0, ly0 = lim ? Math.Min(limBox.Y0, y0) : 0;
        int lx1 = lim ? Math.Max(limBox.X1, x1) : f.W, ly1 = lim ? Math.Max(limBox.Y1, y1) : f.H;
        while (l > lx0 && IsExtra(c, f.At(l - 1, my))) l--;
        while (t > ly0 && IsExtra(c, f.At(mx, t - 1))) t--;
        while (r < lx1 && IsExtra(c, f.At(r, my))) r++;
        while (b < ly1 && IsExtra(c, f.At(mx, b))) b++;
        box = new FsBox(l, t, r, b);
        return true;
    }

    // Each side's offset from the edge it rides on (a fixed side: its coordinate).
    void SetOffsets(GfsCard c, FsBox box, double[] pos, int[] off, List<string> why) {
        int[] side = { box.X0, box.Y0, box.X1, box.Y1 };
        for (int sd = 0; sd < 4; sd++) {
            string a = c.Anchor[sd];
            if (string.IsNullOrEmpty(a)) { off[sd] = side[sd]; continue; }
            int k = EdgeIndex(a);
            if (k < 0) { why.Add("card " + c.Name + " rides on an unknown edge '" + a + "'"); continue; }
            if (double.IsNaN(pos[k])) continue;
            off[sd] = side[sd] - (int)Math.Round(pos[k]);
        }
    }

    static bool IsExtra(GfsCard c, int px) {
        foreach (int e in c.Extra) if (GhozttyFrameScore.Near(px, e, 8)) return true;
        return false;
    }

    // ---- scoring -----------------------------------------------------------

    public GfsRecord ScoreFrame(FsFrame f, long index, long qpc) {
        var sw = Stopwatch.StartNew();
        int missingCount;
        List<GfsCard> flush;
        var rec = Evaluate(f, qpc, out missingCount, out flush);
        if (HoldGrid) {
            // What this frame showed moves the hold: a card flush with its
            // pane shows the grid held from here (measured, not derived).
            NoteMotion(rec.Edges, qpc);
            foreach (var c in flush) { c.HeldCols = c.ShownCols; c.HeldRows = c.ShownRows; }
        }
        if (rec.Failing && States.Count > 0) {
            GfsRecord best = rec; int bestMiss = missingCount;
            for (int k = 0; k < States.Count; k++) {
                int m;
                GfsRecord r = States[k].Evaluate(f, out m);
                r.State = k + 1;
                if (!r.Failing) { best = r; bestMiss = m; break; }
                if (r.Findings.Length < best.Findings.Length) { best = r; bestMiss = m; }
            }
            // The edges recorded are always this scorer's, so a tracked edge
            // indexes the same way whatever state the frame matched.
            best.Edges = rec.Edges;
            rec = best; missingCount = bestMiss;
        }
        rec.Index = index; rec.Qpc = qpc;
        sw.Stop();
        rec.Ms = sw.Elapsed.TotalMilliseconds;
        lock (gate) {
            records.Add(rec);
            Scored++;
            if (rec.Failing) FailingCount++;
            if (missingCount > 0) UnlocatedCount++;
            if (rec.Held > 0) HeldFrames++;
        }
        return rec;
    }

    // One frame against this scorer's own scene, recording nothing.
    public GfsRecord Evaluate(FsFrame f, out int missingCount) {
        List<GfsCard> flush;
        return Evaluate(f, 0, out missingCount, out flush);
    }

    // flush: the cards that showed their pane's own grid (HoldGrid only).
    public GfsRecord Evaluate(FsFrame f, long qpc, out int missingCount, out List<GfsCard> flush) {
        var rec = new GfsRecord();
        flush = new List<GfsCard>();
        bool[] open;
        rec.Edges = LocateAll(f, out open);
        rec.Maximized = IsMaximized(open);
        var missing = new List<string>();
        FsScene scene = SceneFor(rec.Edges, missing, rec.Maximized && MaxCalibrated);
        FsResult res = GhozttyFrameScore.Score(f, scene);
        if (HoldGrid && !(rec.Maximized && MaxCalibrated)) rec.Held = ScoreHeld(f, scene, res, RestMsAt(rec.Edges, qpc), flush);
        foreach (string m in missing) {
            var fd = new FsFinding();
            fd.Cls = "LOC"; fd.Target = m; fd.Detail = "an edge this card rides on was not located; the frame cannot be scored";
            res.Findings.Add(fd);
        }
        if (rec.Maximized && !MaxCalibrated) {
            var fd = new FsFinding();
            fd.Cls = "LOC"; fd.Target = "window";
            fd.Detail = "the window is maximized on this frame and no maximized still frame was calibrated; the frame cannot be scored";
            res.Findings.Add(fd);
        }
        rec.Failing = res.Findings.Count > 0;
        if (rec.Failing) rec.Findings = res.Findings.ToArray();
        missingCount = missing.Count;
        return rec;
    }

    static bool IsSizeFinding(FsFinding fd, string card) {
        return fd.Target == card && (fd.Cls == "B2" || fd.Cls == "B3");
    }

    // T4293: each card that failed on size against its pane's grid is scored
    // again against its held grid; when that passes on size, the held
    // verdict replaces the card's (its B1/B6, if any, stand either way). A
    // card flush with its pane goes in `flush`. Returns how many cards passed
    // on their held grid.
    int ScoreHeld(FsFrame f, FsScene scene, FsResult res, double restMs, List<GfsCard> flush) {
        int held = 0;
        foreach (FsRegion reg in scene.Regions) {
            GfsCard c = null;
            foreach (var k in Cards) if (k.Name == reg.Name) { c = k; break; }
            if (c == null) continue;
            bool sized = false;
            foreach (var fd in res.Findings) if (IsSizeFinding(fd, c.Name)) { sized = true; break; }
            if (!sized) {
                // The grid it SHOWS, from its ring: a grid a column wider can
                // still sit inside the slack of a pane that just shrank past a
                // cell (2026-12-12 live run: 47 columns in a 46-column pane
                // for two frames), and holding the pane's 46 then failed
                // every held frame after.
                FsBox ring;
                if (res.Rings.TryGetValue(c.Name, out ring) && c.CellW > 0 && c.CellH > 0) {
                    c.ShownCols = (int)Math.Round((double)ring.W / c.CellW); c.ShownRows = (int)Math.Round((double)ring.H / c.CellH);
                } else { c.ShownCols = ColsFor(c, reg.Card); c.ShownRows = RowsFor(c, reg.Card); }
                flush.Add(c);
                continue;
            }
            if (c.HeldCols < 0 || c.HeldRows < 0) continue;
            // The held grid may be the pane's own: placed loosely it can still
            // pass where the mark put the pane a few px off (HoldShiftTol).
            FsBox pane = reg.Card;
            var one = new FsScene();
            one.Flash = scene.Flash; one.Tol = scene.Tol; one.PosTol = scene.PosTol; one.Blend = scene.Blend;
            FsRegion hreg = HeldRegionFor(c, pane, c.HeldCols, c.HeldRows);
            one.Regions.Add(hreg);
            FsResult hr = GhozttyFrameScore.Score(f, one);
            bool hsized = false;
            foreach (var fd in hr.Findings) if (IsSizeFinding(fd, c.Name)) { hsized = true; break; }
            if (hsized || HeldSizeMiss(c, hreg, hr, c.HeldCols, c.HeldRows) != null) continue;
            res.Findings.RemoveAll(fd => fd.Target == c.Name);
            res.Findings.AddRange(hr.Findings);
            held++;
            if (restMs > HoldRestMs + HoldGraceMs) {
                var fd = new FsFinding();
                fd.Cls = "B2"; fd.Target = c.Name; fd.At = pane;
                fd.Detail = string.Format("held grid {0}x{1} still shown {2:0} ms after every edge stopped (the reflow is due at a {3:0} ms rest; pane grid {4}x{5})",
                    c.HeldCols, c.HeldRows, restMs, HoldRestMs, ColsFor(c, pane), RowsFor(c, pane));
                res.Findings.Add(fd);
            }
        }
        return held;
    }

    // The GfcScorer FrameCapture's worker calls: the frame's pixels are
    // wrapped, not copied (both are 0x..RRGGBB ints; FsFrame masks alpha).
    public bool Score(GfcFrame g) {
        try {
            var f = new FsFrame(0, 0);
            f.W = g.W; f.H = g.H; f.Px = g.Px;
            return ScoreFrame(f, g.Index, g.Qpc).Failing;
        } catch {
            lock (gate) Errors++;
            throw;
        }
    }

    public GfcScorer AsScorer() { return new GfcScorer(Score); }

    // One tracked edge's position per scored frame, in record order.
    public double[] Series(string edge) {
        int k = EdgeIndex(edge);
        if (k < 0) throw new ArgumentException("no edge '" + edge + "'");
        var rs = Records;
        var o = new double[rs.Length];
        for (int i = 0; i < rs.Length; i++) o[i] = rs[i].Edges[k];
        return o;
    }
}
'@

function Import-FrameLabScene {
    if ('GfsSceneScorer' -as [type]) { return }
    Import-FrameScore
    Import-FrameCapture
    $gfc = [GfcFrame].Assembly.Location
    $fs = $script:FrameScoreDll
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $key = $script:FrameLabSceneSource + "|" + [IO.Path]::GetFileName($fs) + "|" + [IO.Path]::GetFileName($gfc)
    $hash = -join ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($key))[0..7] | ForEach-Object { $_.ToString('x2') })
    $dir = Join-Path $env:TEMP 'ghoztty-framescore'
    $dll = Join-Path $dir "gfs-$hash.dll"
    if (-not (Test-Path $dll)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $src = Join-Path $dir "gfs-$hash.cs"
        [System.IO.File]::WriteAllText($src, $script:FrameLabSceneSource, (New-Object System.Text.UTF8Encoding $false))
        $fw = [System.Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
        $tmp = "$dll.$PID.tmp"
        $out = & (Join-Path $fw 'csc.exe') /nologo /target:library /optimize+ "/out:$tmp" `
            "/r:$fs" "/r:$gfc" "/r:$(Join-Path $fw 'System.Drawing.dll')" $src 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $tmp)) {
            throw "FrameLabScene: csc failed ($LASTEXITCODE): $($out -join ' | ')"
        }
        try { Move-Item -Force $tmp $dll -ErrorAction Stop }
        catch { if (-not (Test-Path $dll)) { throw }; Remove-Item $tmp -ErrorAction SilentlyContinue }
    }
    [System.Reflection.Assembly]::LoadFrom($dll) | Out-Null
}

<#
An edge the scorer tracks. -Backdrop: scan from -From toward -To until the
pixel stops being -Color (a window edge, scanned in from the solid backdrop
behind it). Otherwise stop at the first pixel that IS -Color (a divider, the
sidebar's edge). -Vertical: the edge is an x and -Lines are rows; else a y
scanned along columns.
#>
function New-FrameLabSceneEdge {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('window-left', 'window-top', 'window-right', 'window-bottom', 'divider', 'sidebar-edge', 'pane-top')][string]$Kind,
        [Parameter(Mandatory = $true)][int[]]$Lines,
        [Parameter(Mandatory = $true)][int]$From,
        [Parameter(Mandatory = $true)][int]$To,
        [Parameter(Mandatory = $true)][int]$Color,
        [switch]$Backdrop,
        # T2727: scan until the pixel stops being -Color without it being a
        # backdrop (pane-top: up a pane's padding column to whatever is above).
        [switch]$Until,
        [switch]$Vertical,
        # T2398: -Open (a backdrop edge on the work area's boundary - see GfsEdge)
        # and the earlier edges whose displacement carries this one's scan.
        [switch]$Open,
        [string]$CarryX,
        [string]$CarryY,
        [string]$CarryX2,
        [string]$CarryY2,
        # T4287: a backdrop edge's scan reads the backdrop darkened to this
        # fraction of itself (a DWM shadow) as backdrop still; 0 = off.
        [double]$Shade = 0,
        # T4289: a mark edge (see GfsEdge.Ground) - the gap's colour and the
        # colours the scan crosses before it (the cards').
        [int]$Ground = -1,
        [int[]]$Skip = @(),
        [int[]]$Stop = @(),
        # T4290: cross a leading run of -Color before looking for it (see
        # GfsEdge.SkipLead); a stop-at-Color edge only.
        [switch]$SkipLead,
        # T4299: -Color is the background between a framed sidebar and the
        # pane; the edge is where that run ends (see GfsEdge.Through).
        [switch]$Through,
        [int]$Tol = 8
    )
    Import-FrameLabScene
    if ($Open -and -not $Backdrop) { throw "New-FrameLabSceneEdge: -Open is for a backdrop edge ($Name)" }
    if ($Ground -ge 0 -and ($Backdrop -or $Until)) { throw "New-FrameLabSceneEdge: -Ground is for a divider scanned for its mark, not an -Until/-Backdrop edge ($Name)" }
    $e = New-Object GfsEdge
    $e.Name = $Name; $e.Kind = $Kind; $e.Lines = $Lines; $e.From = $From; $e.To = $To
    $e.Color = $Color; $e.Until = [bool]$Backdrop -or [bool]$Until; $e.Vertical = [bool]$Vertical; $e.Tol = $Tol
    $e.Open = [bool]$Open
    if ($Shade -gt 0) {
        if (-not $Backdrop) { throw "New-FrameLabSceneEdge: -Shade is for a backdrop edge ($Name)" }
        if ($Shade -ge 1) { throw "New-FrameLabSceneEdge: -Shade is a fraction below 1 ($Name)" }
        $e.Shade = $Shade
    }
    if ($Ground -ge 0) { $e.Ground = $Ground; $e.Skip = [int[]]$Skip; $e.Stop = [int[]]$Stop }
    if ($SkipLead) {
        if ($Backdrop -or $Until -or $Ground -ge 0) { throw "New-FrameLabSceneEdge: -SkipLead is for an edge scanned until it meets -Color ($Name)" }
        $e.SkipLead = $true
    }
    if ($Through) {
        if ($Backdrop -or $Until -or $Ground -ge 0 -or $SkipLead) { throw "New-FrameLabSceneEdge: -Through is its own scan, not with -Backdrop, -Until, -Ground or -SkipLead ($Name)" }
        $e.Through = $true
    }
    if ($CarryX) { $e.CarryX = $CarryX }
    if ($CarryY) { $e.CarryY = $CarryY }
    if ($CarryX2) { if (-not $CarryX) { throw "New-FrameLabSceneEdge: -CarryX2 needs -CarryX ($Name)" }; $e.CarryX2 = $CarryX2 }
    if ($CarryY2) { if (-not $CarryY) { throw "New-FrameLabSceneEdge: -CarryY2 needs -CarryY ($Name)" }; $e.CarryY2 = $CarryY2 }
    return $e
}

<#
A pane's card for the scorer. -Index picks FrameLabCard's palette; -Anchor is
four edge names (L T R B), '' for a side that does not move. Cell size,
padding and offsets are measured by the scorer's Calibrate() on a still frame;
-PadRight/-PadBottom say how much of the right/bottom gap is the theme's
padding (default: the same as left/top, as Ghostty's window-padding is).
#>
function New-FrameLabSceneCard {
    param(
        [Parameter(Mandatory = $true)][ValidateRange(1, 9)][int]$Index,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string[]]$Anchor,
        [int[]]$Extra = @(),
        [int]$PadRight = -1,
        [int]$PadBottom = -1,
        [int]$Scale = 2,
        [string]$Name,
        # T4287: the window's corner radius (px) and which of this card's
        # corners sit in a window corner (1 TL, 2 TR, 4 BL, 8 BR).
        [int]$WinRadius = 0,
        [int]$WinCorners = 0,
        # T4325: the pane card's own rounded corners (px), and which of them
        # (1 TL, 2 TR, 4 BL, 8 BR) - the elevated and glass themes.
        [int]$Radius = 0,
        [int]$RadiusCorners = 15,
        # T4289: the pane's rect (X Y R B, frame px) as the geometry measured
        # it - Calibrate grows the card through its padding no further.
        $Limit,
        # T4296: the same pane's rect on the MAXIMIZED still frame.
        $LimitMax
    )
    Import-FrameLabScene
    if ($Anchor.Count -ne 4) { throw 'New-FrameLabSceneCard: -Anchor is four edge names (L T R B), empty for a fixed side' }
    $colors = Get-FrameLabCardColors -Index $Index
    $c = New-Object GfsCard
    $c.Name = $(if ($Name) { $Name } else { "card$Index" })
    $c.Bg = $colors.Bg; $c.Ring = $colors.Ring; $c.Glyph = $colors.Glyph
    $c.Extra = [int[]]$Extra
    $c.PadR = $PadRight; $c.PadB = $PadBottom; $c.Scale = $Scale
    $c.WinRadius = $WinRadius; $c.WinCorners = $WinCorners
    $c.Radius = $Radius; $c.RadiusCorners = $RadiusCorners
    $c.Anchor = [string[]]@($Anchor | ForEach-Object { if ($_) { $_ } else { $null } })
    if ($null -ne $Limit) { $c.Limit = New-Object FsBox ([int]$Limit.X), ([int]$Limit.Y), ([int]$Limit.R), ([int]$Limit.B) }
    if ($null -ne $LimitMax) { $c.LimitMax = New-Object FsBox ([int]$LimitMax.X), ([int]$LimitMax.Y), ([int]$LimitMax.R), ([int]$LimitMax.B) }
    return $c
}

# A scorer over these edges and cards, calibrated on -Still (an FsFrame).
# Throws with every reason when the still frame cannot be read or does not
# score clean against what was measured.
function New-FrameLabSceneScorer {
    param(
        [Parameter(Mandatory = $true)][object[]]$Edges,
        [Parameter(Mandatory = $true)][object[]]$Cards,
        [Parameter(Mandatory = $true)]$Still,
        [int[]]$Flash = @(),
        [object[]]$Elements = @(),
        [int]$Tol = 8,
        [int]$PosTol = 1
    )
    Import-FrameLabScene
    $s = New-Object GfsSceneScorer
    foreach ($e in $Edges) { $s.Edges.Add($e) }
    foreach ($c in $Cards) { $s.Cards.Add($c) }
    foreach ($el in $Elements) { $s.Elements.Add($el) }
    $s.Flash = [int[]]$Flash; $s.Tol = $Tol; $s.PosTol = $PosTol
    $s.GlyphRow = $script:FrameLabGlyphRow; $s.GlyphCol = $script:FrameLabGlyphCol
    $why = $s.Calibrate($Still)
    if ($why.Count -gt 0) { throw "FrameLabScene: calibration failed: $($why -join '; ')" }
    return $s
}

# What Measure-FrameMotion takes for one tracked edge: Time (ms on the capture
# clock, from -StartQpc) and Position per scored frame.
function Get-FrameLabSceneMotion {
    param(
        [Parameter(Mandatory = $true)]$Scorer,
        [Parameter(Mandatory = $true)][string]$Edge,
        [Parameter(Mandatory = $true)][long]$QpcFrequency,
        [long]$StartQpc = 0
    )
    $recs = $Scorer.Records
    $t = New-Object double[] $recs.Length
    for ($i = 0; $i -lt $recs.Length; $i++) { $t[$i] = ($recs[$i].Qpc - $StartQpc) * 1000.0 / $QpcFrequency }
    return [pscustomobject]@{ Time = $t; Position = $Scorer.Series($Edge) }
}
