# T4675: did a pane go BLANK during a workspace switch? The stripe probe
# (SwitchExposure.ps1) only sees the desktop; a pane emptied over the window's
# own backdrop shows no stripe and looked like a flash all the same.
#
# A pane is cut into 32 px cells. A cell with text that only the leaving (or
# only the arriving) workspace has says how much of that text a frame shows.
# In a cross-fade one side or the other always shows in most of its cells; in a
# blank pane neither does. Header bars swap with the window's frame at the
# commit while the panes still fade, by design (T4622), so some old cells go
# early. Such a cell is known by its background, which the two workspaces do not
# share (text sits on the same desk in both), and is left out.
# Replayed on the 2027-01-01 films: the unfixed build's blank frames read
# 0.00-0.20, the fixed build's lowest frame 0.47.
if (-not ('SwitchInk' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
public static class SwitchInk {
    public const int Cell = 32;
    public static int ShiftMax = 200; // of 1024: six rows of a header bar
    static double Luma(int p) { return 0.299*((p>>16)&255) + 0.587*((p>>8)&255) + 0.114*(p&255); }
    // Share of x's own text cells that px shows at 40% or more, or -1 when x
    // has fewer than four such cells. Text is light on dark in the fixture.
    public static double Share(int[] x, int[] y, int[] px, int w, int[] box) {
        int cells = 0, shown = 0;
        for (int cy = box[1]; cy + Cell <= box[1] + box[3]; cy += Cell)
            for (int cx = box[0]; cx + Cell <= box[0] + box[2]; cx += Cell) {
                int n = 0, shifted = 0; double full = 0, seen = 0;
                for (int r = cy; r < cy + Cell; r++) for (int c = cx; c < cx + Cell; c++) {
                    int i = r*w + c; double ly = Luma(y[i]), d = Luma(x[i]) - ly;
                    if (d > 60) { n++; full += d; seen += Luma(px[i]) - ly; }
                    else if (d > 8 || (d < -8 && d > -60)) shifted++; // not the other side's text
                }
                if (n < 12 || shifted > ShiftMax) continue;
                cells++;
                if (seen >= 0.4*full) shown++;
            }
        return cells < 4 ? -1 : (double)shown / cells;
    }
}
'@
}

# Every displayed frame's shares for the pane regions, the frames where a pane
# was blank, and whether the leaving picture was gone -SettleMs before the end
# (a film that stops mid-fade has not shown the whole switch). A still screen
# delivers no frames, so what was up then is the last frame before that moment.
function Measure-SwitchInk($Film, $Before, $After, [hashtable]$Regions, [int]$HeaderPx = 40, [double]$BlankBelow = 0.3, [int]$SettleMs = 50, [long]$StopQpc = 0) {
    $blank = [System.Collections.ArrayList]::new()
    $lowest = 1.0; $measured = 0; $settled = $true
    if ($StopQpc -le 0) { $StopQpc = [long]$Film.Timeline[$Film.Timeline.Count-1].Qpc }
    $endQpc = $StopQpc - [long]($SettleMs * [GfcClock]::Frequency / 1000)
    $endAt = 0
    for ($i = 0; $i -lt $Film.Timeline.Count; $i++) { if (-not $Film.Timeline[$i].Superseded -and [long]$Film.Timeline[$i].Qpc -le $endQpc) { $endAt = $i } }
    foreach ($name in @($Regions.Keys | Where-Object { $_ -like 'pane*' } | Sort-Object)) {
        $r = $Regions[$name]
        # Nor the last cell column: the scrollbar fades in there by itself, later.
        $box = [int[]]@($r[0], ($r[1]+$HeaderPx), ($r[2]-[SwitchInk]::Cell), ($r[3]-$HeaderPx))
        # Both sides must have text here, or "nothing shows" is the right picture.
        if ([SwitchInk]::Share($Before.Px,$After.Px,$Before.Px,$Before.W,$box) -lt 0) { continue }
        $both = [SwitchInk]::Share($After.Px,$Before.Px,$After.Px,$Before.W,$box) -ge 0
        $measured++
        for ($i = 0; $i -lt $Film.Kept.Count; $i++) {
            if ($Film.Timeline[$i].Superseded) { continue }
            $old = [SwitchInk]::Share($Before.Px,$After.Px,$Film.Kept[$i].Px,$Before.W,$box)
            if ($i -ge $endAt -and $old -ge $BlankBelow) { $settled = $false }
            if (-not $both) { continue }
            $top = [math]::Max($old, [SwitchInk]::Share($After.Px,$Before.Px,$Film.Kept[$i].Px,$Before.W,$box))
            $lowest = [math]::Min($lowest, $top)
            if ($top -lt $BlankBelow) { [void]$blank.Add([pscustomobject]@{ Index=$i; Region=$name; Share=[math]::Round($top,2) }) }
        }
    }
    return [pscustomobject]@{ Blank=@($blank); Lowest=[math]::Round($lowest,2); Measured=$measured; Settled=$settled }
}
