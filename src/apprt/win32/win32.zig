//! Vendored from InsipidPoint/ghostty-windows (MIT, same license as upstream
//! Ghostty) and adapted for the Ghoztty fork (branding, fork apprt actions).
//! Win32 API type definitions and extern function declarations.
//! These supplement what is available in std.os.windows.

const std = @import("std");

// Re-export commonly used types from std
pub const HWND = std.os.windows.HWND;
pub const HINSTANCE = std.os.windows.HINSTANCE;
pub const HDC = *opaque {};
pub const HGLRC = *opaque {};
pub const HMENU = *opaque {};
pub const HICON = *opaque {};
pub const HCURSOR = *opaque {};
pub const HBRUSH = *opaque {};

pub const POINT = extern struct {
    x: i32,
    y: i32,
};

pub const RECT = extern struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
};

pub const MSG = extern struct {
    hwnd: ?HWND,
    message: u32,
    wParam: usize,
    lParam: isize,
    time: u32,
    pt: POINT,
};

pub const WNDCLASSEXW = extern struct {
    cbSize: u32,
    style: u32,
    lpfnWndProc: *const fn (HWND, u32, usize, isize) callconv(.winapi) isize,
    cbClsExtra: i32,
    cbWndExtra: i32,
    hInstance: ?HINSTANCE,
    hIcon: ?HICON,
    hCursor: ?HCURSOR,
    hbrBackground: ?HBRUSH,
    lpszMenuName: ?[*:0]const u16,
    lpszClassName: [*:0]const u16,
    hIconSm: ?HICON,
};

pub const PIXELFORMATDESCRIPTOR = extern struct {
    nSize: u16,
    nVersion: u16,
    dwFlags: u32,
    iPixelType: u8,
    cColorBits: u8,
    cRedBits: u8,
    cRedShift: u8,
    cGreenBits: u8,
    cGreenShift: u8,
    cBlueBits: u8,
    cBlueShift: u8,
    cAlphaBits: u8,
    cAlphaShift: u8,
    cAccumBits: u8,
    cAccumRedBits: u8,
    cAccumGreenBits: u8,
    cAccumBlueBits: u8,
    cAccumAlphaBits: u8,
    cDepthBits: u8,
    cStencilBits: u8,
    cAuxBuffers: u8,
    iLayerType: u8,
    bReserved: u8,
    dwLayerMask: u32,
    dwVisibleMask: u32,
    dwDamageMask: u32,
};

// Window class styles
pub const CS_HREDRAW: u32 = 0x0002;
pub const CS_VREDRAW: u32 = 0x0001;
pub const CS_OWNDC: u32 = 0x0020;
pub const CS_DBLCLKS: u32 = 0x0008;

// Window styles
pub const WS_OVERLAPPEDWINDOW: u32 = 0x00CF0000;
pub const WS_POPUP: u32 = 0x80000000;
pub const WS_CAPTION: u32 = 0x00C00000;
pub const WS_THICKFRAME: u32 = 0x00040000;
pub const WS_SYSMENU: u32 = 0x00080000;
pub const WS_MAXIMIZE: u32 = 0x01000000;

// Extended window styles
pub const WS_EX_LAYERED: u32 = 0x00080000;
pub const WS_EX_TOOLWINDOW: u32 = 0x00000080;
pub const WS_EX_DLGMODALFRAME: u32 = 0x00000001;

// Layered window flags
pub const LWA_ALPHA: u32 = 0x00000002;

// Window long indices
pub const GWL_STYLE: i32 = -16;
pub const GWL_EXSTYLE: i32 = -20;

// SetWindowPos flags
pub const SWP_NOSIZE: u32 = 0x0001;
pub const SWP_NOMOVE: u32 = 0x0002;
pub const SWP_NOZORDER: u32 = 0x0004;
pub const SWP_FRAMECHANGED: u32 = 0x0020;

// MonitorFromWindow flags
pub const MONITOR_DEFAULTTONEAREST: u32 = 0x00000002;
/// Return NULL when the point/rect is on no monitor — which makes
/// `MonitorFromRect` a "does this rectangle touch any screen?" query (T336).
pub const MONITOR_DEFAULTTONULL: u32 = 0x00000000;

pub const HMONITOR = *opaque {};

pub const MONITORINFO = extern struct {
    cbSize: u32,
    rcMonitor: RECT,
    rcWork: RECT,
    dwFlags: u32,
};

// Window messages
pub const WM_USER: u32 = 0x0400;
pub const WM_APP: u32 = 0x8000;
pub const WM_QUIT: u32 = 0x0012;
/// A message with no effect. Posted purely to make a thread's queue tick —
/// the second half of the MSDN "menu does not dismiss" workaround.
pub const WM_NULL: u32 = 0x0000;
pub const WM_CLOSE: u32 = 0x0010;
pub const WM_QUERYENDSESSION: u32 = 0x0011;
pub const WM_ENDSESSION: u32 = 0x0016;
pub const WM_DESTROY: u32 = 0x0002;
/// The LAST message a window receives — after its children and owned popups
/// are gone. The one place a self-owned popup can free its heap state and
/// still be correct when the OS destroyed it as an owner's dependent rather
/// than the popup closing itself (T1195).
pub const WM_NCDESTROY: u32 = 0x0082;
pub const WM_SIZE: u32 = 0x0005;
// WM_SIZE wParam values.
pub const SIZE_RESTORED: usize = 0;
pub const SIZE_MINIMIZED: usize = 1;
pub const SIZE_MAXIMIZED: usize = 2;
pub const WM_MOVE: u32 = 0x0003;
pub const WM_SETFOCUS: u32 = 0x0007;
pub const WM_KILLFOCUS: u32 = 0x0008;
pub const WM_GETOBJECT: u32 = 0x003D;
/// MSAA object IDs queried via WM_GETOBJECT lparam. OBJID_CLIENT is the
/// main one — returning 0 (not -4 as some docs suggest) before reaching
/// DefWindowProc skips the oleacc default proxy that otherwise causes
/// re-entrant focus / IME deadlocks under our multi-HWND split layout.
/// Typed as isize so it compares cleanly with the LPARAM the WindowProc
/// receives.
pub const OBJID_CLIENT: isize = -4;
pub const WM_ERASEBKGND: u32 = 0x0014;
pub const WM_PAINT: u32 = 0x000F;
/// "Draw yourself into THIS dc, right now." `PrintWindow` sends it, and a
/// window that answers it can be captured exactly and synchronously — the
/// DWM `PW_RENDERFULLCONTENT` path is asynchronous and hands back torn
/// frames instead (T835).
pub const WM_PRINTCLIENT: u32 = 0x0318;
/// What `PrintWindow` actually sends: paint the window whole into this DC.
/// Its default asks for WM_ERASEBKGND and WM_PRINTCLIENT in turn; a window
/// with no frame can answer it directly (T2288).
pub const WM_PRINT: u32 = 0x0317;
/// `WM_PRINT`'s lparam: which parts to paint. A window answering it while
/// hidden still paints - only `PRF_CHECKVISIBLE` would make it decline.
pub const PRF_NONCLIENT: isize = 0x0002;
pub const PRF_CLIENT: isize = 0x0004;
pub const PRF_ERASEBKGND: isize = 0x0008;
pub const WM_TIMER: u32 = 0x0113;
pub const WM_ENTERSIZEMOVE: u32 = 0x0231;
pub const WM_EXITSIZEMOVE: u32 = 0x0232;
pub const WM_KEYDOWN: u32 = 0x0100;
pub const WM_KEYUP: u32 = 0x0101;
pub const WM_CHAR: u32 = 0x0102;
/// Suppress a control's own repainting while a batch of changes is applied,
/// then turn it back on. The control does NOT repaint itself on the way back,
/// so an `InvalidateRect` has to follow.
pub const WM_SETREDRAW: u32 = 0x000B;
pub const WM_PASTE: u32 = 0x0302;
pub const WM_DEADCHAR: u32 = 0x0103;
pub const WM_SYSKEYDOWN: u32 = 0x0104;
pub const WM_SYSKEYUP: u32 = 0x0105;
pub const WM_SYSCHAR: u32 = 0x0106;
pub const WM_SYSDEADCHAR: u32 = 0x0107;
pub const WM_MOUSEMOVE: u32 = 0x0200;
pub const WM_LBUTTONDOWN: u32 = 0x0201;
pub const WM_LBUTTONUP: u32 = 0x0202;
pub const WM_LBUTTONDBLCLK: u32 = 0x0203;
/// Sent when the mouse capture moves to another window. A drag that was
/// holding the capture has to end here, because no button-up is coming.
pub const WM_CAPTURECHANGED: u32 = 0x0215;
pub const WM_RBUTTONDOWN: u32 = 0x0204;
pub const WM_RBUTTONUP: u32 = 0x0205;
pub const WM_MBUTTONDOWN: u32 = 0x0207;
pub const WM_MBUTTONUP: u32 = 0x0208;
pub const WM_XBUTTONDOWN: u32 = 0x020B;
pub const WM_XBUTTONUP: u32 = 0x020C;
// GET_XBUTTON_WPARAM(wParam) high word values.
pub const XBUTTON1: usize = 0x0001; // "Back"
pub const XBUTTON2: usize = 0x0002; // "Forward"
pub const WM_MOUSEWHEEL: u32 = 0x020A;
pub const WM_MOUSEHWHEEL: u32 = 0x020E;
pub const WM_CONTEXTMENU: u32 = 0x007B;
// Mouse-message wparam modifier bits (queue-synchronized key state — the
// authoritative mods for that click, unlike GetKeyState which reads the
// thread's current state and never sees posted/synthetic messages).
pub const MK_SHIFT: usize = 0x0004;
pub const MK_CONTROL: usize = 0x0008;
pub const WM_SETCURSOR: u32 = 0x0020;
pub const WM_DPICHANGED: u32 = 0x02E0;

// WM_SETCURSOR hit-test values
pub const HTCLIENT: u16 = 1;
pub const WM_NCHITTEST: u32 = 0x0084;
/// WM_NCHITTEST return: pass the hit to the next window in the same
/// thread (siblings below in z-order, then the parent).
pub const HTTRANSPARENT: isize = -1;

// --- Custom caption bar (T254) ----------------------------------------------
//
// `WM_NCCALCSIZE` hands the caption band to the client area, so everything
// that used to be DWM's job (paint, hover, click, the resize edge along the
// top) becomes ours. Returning a non-`HTCLIENT` code from `WM_NCHITTEST` is
// what makes Windows route NC mouse messages to those client pixels, and
// returning `HTMAXBUTTON` in particular is what keeps the Snap Layouts flyout
// working — the OS watches for that hit-test code, not for a real button.
pub const HTCAPTION: isize = 2;
pub const HTSYSMENU: isize = 3;
pub const HTMINBUTTON: isize = 8;
pub const HTMAXBUTTON: isize = 9;
pub const HTTOP: isize = 12;
pub const HTTOPLEFT: isize = 13;
pub const HTTOPRIGHT: isize = 14;
pub const HTCLOSE: isize = 20;
/// "An object in the non-client area" — Windows' own code for a caption
/// control that is not one of the system's. `DefWindowProc` attaches no
/// behavior to it, which is exactly what an app-owned control wants: the NC
/// mouse messages arrive and nothing else happens behind our back. The remote
/// connection pill (T367) uses it.
pub const HTOBJECT: isize = 19;

pub const WM_NCCALCSIZE: u32 = 0x0083;
pub const WM_NCMOUSEMOVE: u32 = 0x00A0;
pub const WM_NCLBUTTONDOWN: u32 = 0x00A1;
pub const WM_NCLBUTTONUP: u32 = 0x00A2;
pub const WM_NCLBUTTONDBLCLK: u32 = 0x00A3;
pub const WM_NCMOUSELEAVE: u32 = 0x02A2;

pub const WM_SYSCOMMAND: u32 = 0x0112;
pub const SC_SIZE: usize = 0xF000;
pub const SC_MOVE: usize = 0xF010;
pub const SC_MINIMIZE: usize = 0xF020;
pub const SC_MAXIMIZE: usize = 0xF030;
pub const SC_CLOSE: usize = 0xF060;
pub const SC_RESTORE: usize = 0xF120;
/// wparam low 4 bits are flags on some SC_* values; mask before comparing.
pub const SC_MASK: usize = 0xFFF0;

/// `TRACKMOUSEEVENT.dwFlags` bit that asks for `WM_NCMOUSELEAVE` rather than
/// `WM_MOUSELEAVE`. Without it a hover on a caption button never un-hovers,
/// because the band's pixels are client but its mouse messages are NC.
pub const TME_NONCLIENT: u32 = 0x00000010;

pub const SM_CXSIZEFRAME: i32 = 32;
pub const SM_CYSIZEFRAME: i32 = 33;
pub const SM_CXPADDEDBORDER: i32 = 92;

/// The parameter block `WM_NCCALCSIZE` passes in `lparam` when `wparam` is
/// TRUE. `rgrc[0]` goes in as the proposed WINDOW rect and comes out as the
/// new CLIENT rect.
pub const NCCALCSIZE_PARAMS = extern struct {
    rgrc: [3]RECT,
    lppos: ?*anyopaque,
};

/// DPI-aware `GetSystemMetrics`. The frame thickness we hand back to the
/// resize edge has to be the one for THIS window's DPI, not the primary
/// monitor's — a window dragged to a 200% display would otherwise get a
/// 100%-sized grab band. Windows 10 1607+, which this app already requires
/// (the per-monitor-v2 DPI awareness it runs under arrived in the same
/// release), so it is imported statically like the rest of user32.
pub extern "user32" fn GetSystemMetricsForDpi(
    nIndex: i32,
    dpi: u32,
) callconv(.winapi) i32;

/// Let another process take the foreground with its next `SetForegroundWindow`
/// (T1804). Only the foreground process may grant it; `ASFW_ANY` names no pid,
/// because the process that will need it does not exist yet.
pub extern "user32" fn AllowSetForegroundWindow(dwProcessId: u32) callconv(.winapi) BOOL;
pub const ASFW_ANY: u32 = 0xFFFFFFFF;

// IME messages
pub const WM_IME_STARTCOMPOSITION: u32 = 0x010D;
pub const WM_IME_ENDCOMPOSITION: u32 = 0x010E;
pub const WM_IME_COMPOSITION: u32 = 0x010F;
pub const WM_IME_SETCONTEXT: u32 = 0x0281;
/// The composed character an IME hands a Unicode window once a composition
/// settles. RichEdit inserts it itself, which is why the composer only has to
/// treat it as "text is about to land at the caret" (T642).
pub const WM_IME_CHAR: u32 = 0x0286;
// WM_IME_SETCONTEXT lparam bit: show the default composition window.
pub const ISC_SHOWUICOMPOSITIONWINDOW: isize = 0x80000000;

// IME composition string flags
pub const GCS_COMPSTR: u32 = 0x0008;
pub const GCS_RESULTSTR: u32 = 0x0800;

// IME composition form styles
pub const CFS_POINT: u32 = 0x0002;

// Virtual key codes
pub const VK_PROCESSKEY: u16 = 0xE5;
pub const VK_PACKET: u16 = 0xE7;
pub const VK_BACK: u16 = 0x08;
pub const VK_LBUTTON: u16 = 0x01;
pub const VK_TAB: u16 = 0x09;
pub const VK_RETURN: u16 = 0x0D;
pub const VK_SHIFT: u16 = 0x10;
pub const VK_CONTROL: u16 = 0x11;
pub const VK_MENU: u16 = 0x12; // Alt key
pub const VK_PAUSE: u16 = 0x13;
pub const VK_CAPITAL: u16 = 0x14; // Caps Lock
pub const VK_ESCAPE: u16 = 0x1B;
pub const VK_SPACE: u16 = 0x20;
pub const VK_PRIOR: u16 = 0x21; // Page Up
pub const VK_NEXT: u16 = 0x22; // Page Down
pub const VK_END: u16 = 0x23;
pub const VK_HOME: u16 = 0x24;
pub const VK_LEFT: u16 = 0x25;
pub const VK_UP: u16 = 0x26;
pub const VK_RIGHT: u16 = 0x27;
pub const VK_DOWN: u16 = 0x28;
pub const VK_INSERT: u16 = 0x2D;
pub const VK_DELETE: u16 = 0x2E;
// 0-9 keys are 0x30-0x39 (same as ASCII)
// A-Z keys are 0x41-0x5A (same as ASCII uppercase)
pub const VK_LWIN: u16 = 0x5B;
pub const VK_RWIN: u16 = 0x5C;
pub const VK_APPS: u16 = 0x5D; // Context menu key
pub const VK_NUMPAD0: u16 = 0x60;
pub const VK_NUMPAD1: u16 = 0x61;
pub const VK_NUMPAD2: u16 = 0x62;
pub const VK_NUMPAD3: u16 = 0x63;
pub const VK_NUMPAD4: u16 = 0x64;
pub const VK_NUMPAD5: u16 = 0x65;
pub const VK_NUMPAD6: u16 = 0x66;
pub const VK_NUMPAD7: u16 = 0x67;
pub const VK_NUMPAD8: u16 = 0x68;
pub const VK_NUMPAD9: u16 = 0x69;
pub const VK_MULTIPLY: u16 = 0x6A;
pub const VK_ADD: u16 = 0x6B;
pub const VK_SEPARATOR: u16 = 0x6C;
pub const VK_SUBTRACT: u16 = 0x6D;
pub const VK_DECIMAL: u16 = 0x6E;
pub const VK_DIVIDE: u16 = 0x6F;
pub const VK_F1: u16 = 0x70;
pub const VK_F2: u16 = 0x71;
pub const VK_F3: u16 = 0x72;
pub const VK_F4: u16 = 0x73;
pub const VK_F5: u16 = 0x74;
pub const VK_F6: u16 = 0x75;
pub const VK_F7: u16 = 0x76;
pub const VK_F8: u16 = 0x77;
pub const VK_F9: u16 = 0x78;
pub const VK_F10: u16 = 0x79;
pub const VK_F11: u16 = 0x7A;
pub const VK_F12: u16 = 0x7B;
pub const VK_F13: u16 = 0x7C;
pub const VK_F14: u16 = 0x7D;
pub const VK_F15: u16 = 0x7E;
pub const VK_F16: u16 = 0x7F;
pub const VK_F17: u16 = 0x80;
pub const VK_F18: u16 = 0x81;
pub const VK_F19: u16 = 0x82;
pub const VK_F20: u16 = 0x83;
pub const VK_F21: u16 = 0x84;
pub const VK_F22: u16 = 0x85;
pub const VK_F23: u16 = 0x86;
pub const VK_F24: u16 = 0x87;
pub const VK_NUMLOCK: u16 = 0x90;
pub const VK_SCROLL: u16 = 0x91;
pub const VK_LSHIFT: u16 = 0xA0;
pub const VK_RSHIFT: u16 = 0xA1;
pub const VK_LCONTROL: u16 = 0xA2;
pub const VK_RCONTROL: u16 = 0xA3;
pub const VK_LMENU: u16 = 0xA4;
pub const VK_RMENU: u16 = 0xA5;
pub const VK_OEM_1: u16 = 0xBA; // ';:' on US
pub const VK_OEM_PLUS: u16 = 0xBB; // '=+' on US
pub const VK_OEM_COMMA: u16 = 0xBC; // ',<' on US
pub const VK_OEM_MINUS: u16 = 0xBD; // '-_' on US
pub const VK_OEM_PERIOD: u16 = 0xBE; // '.>' on US
pub const VK_OEM_2: u16 = 0xBF; // '/?' on US
pub const VK_OEM_3: u16 = 0xC0; // '`~' on US
pub const VK_OEM_4: u16 = 0xDB; // '[{' on US
pub const VK_OEM_5: u16 = 0xDC; // '\|' on US
pub const VK_OEM_6: u16 = 0xDD; // ']}' on US
pub const VK_OEM_7: u16 = 0xDE; // ''"' on US

// WHEEL_DELTA for mouse wheel normalization
pub const WHEEL_DELTA: i16 = 120;

// Show window commands
pub const SW_HIDE: i32 = 0;
pub const SW_SHOW: i32 = 5;
/// Show without activating — a chrome bar revealing itself must never steal
/// keyboard focus from the content it sits above.
pub const SW_SHOWNA: i32 = 8;
pub const SW_MAXIMIZE: i32 = 3;
pub const SW_RESTORE: i32 = 9;

// Font weight constants
pub const FW_NORMAL: i32 = 400;

// Character set constants
pub const DEFAULT_CHARSET: u32 = 1;

// Window long pointer indices
pub const GWLP_USERDATA: i32 = -21;
/// On a top-level window, the OWNER (T3202) - which `SetParent` cannot change
/// and which is the only way to move an owned popup to another owner.
pub const GWLP_HWNDPARENT: i32 = -8;

// HWND_MESSAGE for message-only windows
pub const HWND_MESSAGE: ?HWND = @ptrFromInt(@as(usize, @bitCast(@as(isize, -3))));

// Pixel format descriptor flags
pub const PFD_DRAW_TO_WINDOW: u32 = 0x00000004;
pub const PFD_SUPPORT_OPENGL: u32 = 0x00000020;
pub const PFD_DOUBLEBUFFER: u32 = 0x00000001;
/// The pixel format composes with DWM, alpha channel included (T1787).
pub const PFD_SUPPORT_COMPOSITION: u32 = 0x00008000;
pub const PFD_TYPE_RGBA: u8 = 0;

// CreateWindowEx defaults
pub const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));

// Standard icon IDs (MAKEINTRESOURCE values)
pub const IDI_APPLICATION: usize = 32512;

/// Resource ID of the application icon (matches ID_ICON_GHOSTTY in
/// dist/windows/ghostty.rc).
pub const IDI_GHOSTTY: usize = 1;

// SetClassLongPtrW indices (used to swap the class-level background
// brush after a config or OSC color change).
pub const GCLP_HBRBACKGROUND: i32 = -10;

pub extern "user32" fn SetClassLongPtrW(
    hWnd: HWND,
    nIndex: i32,
    dwNewLong: isize,
) callconv(.winapi) isize;

pub extern "user32" fn LoadIconW(
    hInstance: ?HINSTANCE,
    lpIconName: usize,
) callconv(.winapi) ?HICON;

// Standard system icon IDs (MAKEINTRESOURCE values) for LoadIconW(null, ...).
pub const IDI_WARNING: usize = 32515; // IDI_EXCLAMATION
pub const IDI_INFORMATION: usize = 32516; // IDI_ASTERISK

pub const DI_NORMAL: u32 = 0x0003;

pub extern "user32" fn DrawIconEx(
    hdc: HDC,
    xLeft: i32,
    yTop: i32,
    hIcon: HICON,
    cxWidth: i32,
    cyWidth: i32,
    istepIfAniCur: u32,
    hbrFlickerFreeDraw: ?HBRUSH,
    diFlags: u32,
) callconv(.winapi) i32;

// Standard cursor IDs (MAKEINTRESOURCE values)
pub const IDC_ARROW: usize = 32512;
pub const IDC_IBEAM: usize = 32513;
pub const IDC_WAIT: usize = 32514;
pub const IDC_CROSS: usize = 32515;
pub const IDC_SIZEALL: usize = 32646;
pub const IDC_SIZENWSE: usize = 32642;
pub const IDC_SIZENESW: usize = 32643;
pub const IDC_SIZEWE: usize = 32644;
pub const IDC_SIZENS: usize = 32645;
pub const IDC_NO: usize = 32648;
pub const IDC_HAND: usize = 32649;
pub const IDC_APPSTARTING: usize = 32650;

// -----------------------------------------------------------------------
// Win32 API extern declarations
// -----------------------------------------------------------------------

pub extern "user32" fn RegisterClassExW(
    *const WNDCLASSEXW,
) callconv(.winapi) u16;

pub extern "user32" fn UnregisterClassW(
    lpClassName: [*:0]const u16,
    hInstance: ?HINSTANCE,
) callconv(.winapi) i32;

pub extern "user32" fn CreateWindowExW(
    dwExStyle: u32,
    lpClassName: [*:0]const u16,
    lpWindowName: [*:0]const u16,
    dwStyle: u32,
    x: i32,
    y: i32,
    nWidth: i32,
    nHeight: i32,
    hWndParent: ?HWND,
    hMenu: ?HMENU,
    hInstance: ?HINSTANCE,
    lpParam: ?*anyopaque,
) callconv(.winapi) ?HWND;

pub extern "user32" fn ShowWindow(
    hWnd: HWND,
    nCmdShow: i32,
) callconv(.winapi) i32;

pub extern "user32" fn IsWindowVisible(
    hWnd: HWND,
) callconv(.winapi) i32;

pub extern "user32" fn IsWindowEnabled(
    hWnd: HWND,
) callconv(.winapi) i32;

pub extern "user32" fn IsWindow(
    hWnd: ?HWND,
) callconv(.winapi) i32;

pub extern "user32" fn UpdateWindow(
    hWnd: HWND,
) callconv(.winapi) i32;

/// Render the window's full content, including a DirectComposition/layered
/// surface a plain `PrintWindow` would miss. The only capture that works on a
/// BACKGROUND desktop — DWM composes the input desktop only, so a `BitBlt` off
/// the desktop DC returns false there (see `test/win32/lib/TestDesktop.ps1`'s
/// CAPTURE LIMIT header, and `hover_capture.zig` for the T282 use).
pub const PW_RENDERFULLCONTENT: u32 = 0x00000002;

pub extern "user32" fn PrintWindow(
    hWnd: HWND,
    hdcBlt: HDC,
    nFlags: u32,
) callconv(.winapi) i32;

pub extern "user32" fn GetMessageW(
    lpMsg: *MSG,
    hWnd: ?HWND,
    wMsgFilterMin: u32,
    wMsgFilterMax: u32,
) callconv(.winapi) i32;

pub const PM_REMOVE: u32 = 0x0001;
pub const PM_NOREMOVE: u32 = 0x0000;

pub extern "user32" fn PeekMessageW(
    lpMsg: *MSG,
    hWnd: ?HWND,
    wMsgFilterMin: u32,
    wMsgFilterMax: u32,
    wRemoveMsg: u32,
) callconv(.winapi) i32;

pub extern "user32" fn TranslateMessage(
    lpMsg: *const MSG,
) callconv(.winapi) i32;

pub extern "user32" fn DispatchMessageW(
    lpMsg: *const MSG,
) callconv(.winapi) isize;

pub extern "user32" fn PostMessageW(
    hWnd: HWND,
    Msg: u32,
    wParam: usize,
    lParam: isize,
) callconv(.winapi) i32;

pub extern "user32" fn DestroyWindow(
    hWnd: HWND,
) callconv(.winapi) i32;

pub extern "user32" fn DefWindowProcW(
    hWnd: HWND,
    Msg: u32,
    wParam: usize,
    lParam: isize,
) callconv(.winapi) isize;

pub extern "user32" fn PostQuitMessage(
    nExitCode: i32,
) callconv(.winapi) void;

pub extern "user32" fn GetClientRect(
    hWnd: HWND,
    lpRect: *RECT,
) callconv(.winapi) i32;

pub extern "user32" fn MapWindowPoints(
    hWndFrom: ?HWND,
    hWndTo: ?HWND,
    lpPoints: [*]POINT,
    cPoints: u32,
) callconv(.winapi) i32;

pub extern "user32" fn GetDC(
    hWnd: ?HWND,
) callconv(.winapi) ?HDC;

pub extern "user32" fn ReleaseDC(
    hWnd: ?HWND,
    hDC: HDC,
) callconv(.winapi) i32;

/// A DC on `hWnd` whose clipping is exactly what `flags` asks for - without
/// `DCX_CLIPCHILDREN` it reaches under child windows even when the window
/// was created `WS_CLIPCHILDREN` (the viewer's glass sheet under its
/// see-through web view, T1885).
pub extern "user32" fn GetDCEx(
    hWnd: ?HWND,
    hrgnClip: ?*anyopaque,
    flags: u32,
) callconv(.winapi) ?HDC;
pub const DCX_CACHE: u32 = 0x00000002;
pub const DCX_CLIPCHILDREN: u32 = 0x00000008;
pub const DCX_CLIPSIBLINGS: u32 = 0x00000010;

/// The window a DC belongs to, or null for a memory DC. This is how a paint
/// routine can OBSERVE whether it is drawing straight onto the screen or into
/// an offscreen buffer, rather than restating the flag that decided it (T1344).
pub extern "user32" fn WindowFromDC(
    hDC: HDC,
) callconv(.winapi) ?HWND;

pub extern "user32" fn SetWindowLongPtrW(
    hWnd: HWND,
    nIndex: i32,
    dwNewLong: isize,
) callconv(.winapi) isize;

pub extern "user32" fn GetWindowLongPtrW(
    hWnd: HWND,
    nIndex: i32,
) callconv(.winapi) isize;

// Safe only for 16-bit GCW_* indices (e.g. GCW_ATOM). For pointer-sized
// GCLP_* indices use GetClassLongPtrW.
pub extern "user32" fn GetClassLongW(
    hWnd: HWND,
    nIndex: i32,
) callconv(.winapi) u32;

pub const GCW_ATOM: i32 = -32;

/// Window-proc slot, for subclassing a system control (T172: the chooser's
/// LISTBOX, to get hover feedback the parent never sees).
pub const GWLP_WNDPROC: i32 = -4;

pub extern "user32" fn CallWindowProcW(
    lpPrevWndFunc: *const anyopaque,
    hWnd: HWND,
    Msg: u32,
    wParam: usize,
    lParam: isize,
) callconv(.winapi) isize;

pub const GetCursorPos_ = struct {
    extern "user32" fn GetCursorPos(
        lpPoint: *POINT,
    ) callconv(.winapi) i32;
}.GetCursorPos;

pub extern "user32" fn ScreenToClient(
    hWnd: HWND,
    lpPoint: *POINT,
) callconv(.winapi) i32;

pub extern "user32" fn ClientToScreen(
    hWnd: HWND,
    lpPoint: *POINT,
) callconv(.winapi) i32;

pub extern "user32" fn IsIconic(hwnd: HWND) callconv(.winapi) i32;
pub extern "user32" fn GetLastActivePopup(hwnd: HWND) callconv(.winapi) ?HWND;

pub extern "user32" fn GetParent(
    hWnd: HWND,
) callconv(.winapi) ?HWND;

pub extern "user32" fn GetClassNameW(
    hWnd: HWND,
    lpClassName: [*]u16,
    nMaxCount: i32,
) callconv(.winapi) i32;

pub extern "user32" fn AdjustWindowRectEx(
    lpRect: *RECT,
    dwStyle: u32,
    bMenu: i32,
    dwExStyle: u32,
) callconv(.winapi) i32;

pub extern "user32" fn GetDpiForWindow(
    hWnd: HWND,
) callconv(.winapi) u32;

/// The DPI of the primary monitor, for a process that declared itself DPI
/// aware (ours does, PerMonitorV2 in `dist/windows/ghostty.manifest`). The
/// per-WINDOW call above is what every dialog with an owner uses; this is for
/// the app-less paths, which have no window to ask and center on the primary
/// screen anyway.
pub extern "user32" fn GetDpiForSystem() callconv(.winapi) u32;

/// The DPI of one monitor, as it is NOW (T1971). `GetDpiForSystem` is the DPI
/// at sign-in and never moves for a per-monitor-aware process, so after a
/// Remote Desktop reconnect at a different scale it answers the old one; this
/// is the call that knows where a window is about to land. `dpiType` 0 is
/// MDT_EFFECTIVE_DPI. Returns an HRESULT (0 = S_OK).
pub const MDT_EFFECTIVE_DPI: u32 = 0;
pub extern "shcore" fn GetDpiForMonitor(
    hmonitor: HMONITOR,
    dpiType: u32,
    dpiX: *u32,
    dpiY: *u32,
) callconv(.winapi) i32;

pub extern "user32" fn MessageBeep(
    uType: u32,
) callconv(.winapi) i32;

pub extern "user32" fn SetWindowTextW(
    hWnd: HWND,
    lpString: [*:0]const u16,
) callconv(.winapi) i32;

pub extern "user32" fn ValidateRect(
    hWnd: ?HWND,
    lpRect: ?*const RECT,
) callconv(.winapi) i32;

pub extern "user32" fn InvalidateRect(
    hWnd: ?HWND,
    lpRect: ?*const RECT,
    bErase: i32,
) callconv(.winapi) i32;

/// Non-zero when the window has a non-empty update region; fills `lpRect`
/// with its bounding box in client coordinates. Reading it is how a test
/// asserts what a resize actually invalidated, rather than what it looked
/// like it invalidated.
pub extern "user32" fn GetUpdateRect(
    hWnd: HWND,
    lpRect: ?*RECT,
    bErase: i32,
) callconv(.winapi) i32;

/// Copies the window's update region into `hRgn` (which must exist), in
/// client coordinates. Returns the region's type: 0 error, 1 empty
/// (`NULLREGION`), 2 one rectangle, 3 more than one (T2774: a pane batch's
/// vacated strips are several thin rects whose bounding box is the desk).
pub extern "user32" fn GetUpdateRgn(
    hWnd: HWND,
    hRgn: *anyopaque,
    bErase: i32,
) callconv(.winapi) i32;

/// A thread-local message hook (T2896): `capture-hover` installs a
/// `WH_CALLWNDPROC` hook on the GUI thread for the length of its move, so a
/// hover handler that paints synchronously (`UpdateWindow`, `RDW_UPDATENOW`)
/// still has its update region read before `BeginPaint` validates it.
pub const WH_CALLWNDPROC: i32 = 4;
pub const HOOKPROC = *const fn (code: i32, wparam: usize, lparam: isize) callconv(.winapi) isize;
/// What a `WH_CALLWNDPROC` hook's lparam points at.
pub const CWPSTRUCT = extern struct {
    lParam: isize,
    wParam: usize,
    message: u32,
    hwnd: HWND,
};
pub extern "user32" fn SetWindowsHookExW(
    idHook: i32,
    lpfn: HOOKPROC,
    hmod: ?HINSTANCE,
    dwThreadId: u32,
) callconv(.winapi) ?*anyopaque;
pub extern "user32" fn UnhookWindowsHookEx(hhk: *anyopaque) callconv(.winapi) i32;
pub extern "user32" fn CallNextHookEx(
    hhk: ?*anyopaque,
    code: i32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize;
pub const WM_NCPAINT: u32 = 0x0085;

pub extern "user32" fn LoadCursorW(
    hInstance: ?HINSTANCE,
    lpCursorName: usize,
) callconv(.winapi) ?HCURSOR;

/// A named value on a window's property list, readable by any process that
/// can see the window (T1536 publishes the drag cursor this way, because no
/// test on a background desktop can read the real cursor).
pub extern "user32" fn SetPropW(
    hWnd: HWND,
    lpString: [*:0]const u16,
    hData: ?*anyopaque,
) callconv(.winapi) i32;

pub extern "user32" fn RemovePropW(
    hWnd: HWND,
    lpString: [*:0]const u16,
) callconv(.winapi) ?*anyopaque;

pub extern "user32" fn GetKeyState(
    nVirtKey: i32,
) callconv(.winapi) i16;

/// The PHYSICAL key state right now, rather than the state as of the message
/// this thread is currently dispatching. The distinction matters wherever the
/// dispatched message is not the user's input at all — a WebView2 event
/// callback, where `GetKeyState` answers for a browser-process message and
/// never reports the Ctrl the user is holding (T163).
pub extern "user32" fn GetAsyncKeyState(
    vKey: i32,
) callconv(.winapi) i16;

pub extern "kernel32" fn GetModuleHandleW(
    lpModuleName: ?[*:0]const u16,
) callconv(.winapi) ?HINSTANCE;

pub extern "kernel32" fn LoadLibraryW(
    lpLibFileName: [*:0]const u16,
) callconv(.winapi) ?HINSTANCE;

/// Search only System32 for the named DLL (and its dependencies).
pub const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x800;

pub extern "kernel32" fn LoadLibraryExW(
    lpLibFileName: [*:0]const u16,
    hFile: ?*anyopaque,
    dwFlags: u32,
) callconv(.winapi) ?HINSTANCE;

/// lpProcName is either a name or an ordinal packed as a pointer
/// (MAKEINTRESOURCEA semantics).
pub extern "kernel32" fn GetProcAddress(
    hModule: HINSTANCE,
    lpProcName: ?[*:0]const u8,
) callconv(.winapi) ?*anyopaque;

pub extern "kernel32" fn SetConsoleCtrlHandler(
    HandlerRoutine: ?*const fn (u32) callconv(.winapi) i32,
    Add: i32,
) callconv(.winapi) i32;

/// The pid behind a process HANDLE. Returns 0 on failure.
pub extern "kernel32" fn GetProcessId(
    Process: std.os.windows.HANDLE,
) callconv(.winapi) u32;

/// Our own pid. Cannot fail.
pub extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// Monotonic milliseconds since boot; never wraps, never rewinds with the
/// wall clock. What the viewer nav bar's hide deadline is measured in.
pub extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

pub extern "user32" fn ToUnicode(
    wVirtKey: u32,
    wScanCode: u32,
    lpKeyState: *const [256]u8,
    pwszBuff: [*]u16,
    cchBuff: i32,
    wFlags: u32,
) callconv(.winapi) i32;

pub extern "user32" fn GetKeyboardState(
    lpKeyState: *[256]u8,
) callconv(.winapi) i32;

pub extern "user32" fn SetCapture(
    hWnd: HWND,
) callconv(.winapi) ?HWND;

pub extern "user32" fn ReleaseCapture() callconv(.winapi) i32;

pub extern "user32" fn GetCapture() callconv(.winapi) ?HWND;

pub extern "user32" fn GetWindowLongW(
    hWnd: HWND,
    nIndex: i32,
) callconv(.winapi) u32;

pub extern "user32" fn SetWindowLongW(
    hWnd: HWND,
    nIndex: i32,
    dwNewLong: u32,
) callconv(.winapi) u32;

pub extern "user32" fn SetWindowPos(
    hWnd: HWND,
    hWndInsertAfter: ?HWND,
    X: i32,
    Y: i32,
    cx: i32,
    cy: i32,
    uFlags: u32,
) callconv(.winapi) i32;

pub extern "user32" fn GetWindowRect(
    hWnd: HWND,
    lpRect: *RECT,
) callconv(.winapi) i32;

pub extern "user32" fn MonitorFromWindow(
    hwnd: HWND,
    dwFlags: u32,
) callconv(.winapi) HMONITOR;

pub extern "user32" fn GetMonitorInfoW(
    hMonitor: HMONITOR,
    lpmi: *MONITORINFO,
) callconv(.winapi) i32;

/// Walks the desktop's monitors. `hdc`/`lprcClip` are null here — we want every
/// monitor on the virtual screen, not the ones intersecting some device
/// context — and the callback returns 0 to stop early.
pub extern "user32" fn EnumDisplayMonitors(
    hdc: ?HDC,
    lprcClip: ?*const RECT,
    lpfnEnum: *const fn (?HMONITOR, ?HDC, *RECT, isize) callconv(.winapi) i32,
    dwData: isize,
) callconv(.winapi) i32;

pub extern "user32" fn IsZoomed(
    hWnd: HWND,
) callconv(.winapi) i32;

pub extern "user32" fn SetCursor(
    // NULL is documented as valid — it hides the cursor. Make the
    // parameter optional so callers can pass null without a cast.
    hCursor: ?HCURSOR,
) callconv(.winapi) ?HCURSOR;

/// ShowCursor increments (true) or decrements (false) an internal
/// display counter. The cursor is shown when the count is >= 0.
/// Returns the new display count.
pub extern "user32" fn ShowCursor(
    bShow: i32,
) callconv(.winapi) i32;

// WM_GETMINMAXINFO — drives the OS-side resize clamp.
pub const WM_GETMINMAXINFO: u32 = 0x0024;

pub const MINMAXINFO = extern struct {
    ptReserved: POINT,
    ptMaxSize: POINT,
    ptMaxPosition: POINT,
    ptMinTrackSize: POINT,
    ptMaxTrackSize: POINT,
};

// Drag and drop (shell32) — used so dropping files onto a terminal
// pastes their paths.
pub const HDROP = *opaque {};
pub const WM_DROPFILES: u32 = 0x0233;

pub extern "shell32" fn DragAcceptFiles(
    hWnd: HWND,
    fAccept: i32,
) callconv(.winapi) void;

pub extern "shell32" fn DragQueryFileW(
    hDrop: HDROP,
    iFile: u32,
    lpszFile: ?[*]u16,
    cch: u32,
) callconv(.winapi) u32;

pub extern "shell32" fn DragFinish(
    hDrop: HDROP,
) callconv(.winapi) void;

// FlashWindowEx — used to draw attention to an unfocused window.
pub const FLASHW_STOP: u32 = 0;
pub const FLASHW_CAPTION: u32 = 0x00000001;
pub const FLASHW_TRAY: u32 = 0x00000002;
pub const FLASHW_ALL: u32 = 0x00000003;
pub const FLASHW_TIMER: u32 = 0x00000004;
pub const FLASHW_TIMERNOFG: u32 = 0x0000000C;

pub const FLASHWINFO = extern struct {
    cbSize: u32,
    hwnd: HWND,
    dwFlags: u32,
    uCount: u32,
    dwTimeout: u32,
};

pub extern "user32" fn FlashWindowEx(
    pfwi: *FLASHWINFO,
) callconv(.winapi) i32;

// GetSystemMetrics — used for cascade-position bounds checks etc.
// 0=SM_CXSCREEN, 1=SM_CYSCREEN.
pub extern "user32" fn GetSystemMetrics(
    nIndex: i32,
) callconv(.winapi) i32;

/// The VIRTUAL SCREEN: the bounding box of every monitor, whose origin is the
/// primary monitor's top-left and can therefore be NEGATIVE (a monitor placed
/// left of or above it). The manifest declares PerMonitorV2, so these come back
/// in physical pixels with no per-monitor scaling applied — which is exactly
/// what a screen-pixel capture wants (T647).
/// Non-zero when this process is running in a Remote Desktop session
/// (T1295). Layered-window blending is not reliably idempotent there, so the
/// dim overlay resets the pixels under itself before it re-blends.
pub const SM_REMOTESESSION: i32 = 0x1000;

pub const SM_XVIRTUALSCREEN: i32 = 76;
pub const SM_YVIRTUALSCREEN: i32 = 77;
pub const SM_CXVIRTUALSCREEN: i32 = 78;
pub const SM_CYVIRTUALSCREEN: i32 = 79;

pub extern "shell32" fn ShellExecuteW(
    hwnd: ?HWND,
    lpOperation: ?[*:0]const u16,
    lpFile: [*:0]const u16,
    lpParameters: ?[*:0]const u16,
    lpDirectory: ?[*:0]const u16,
    nShowCmd: i32,
) callconv(.winapi) isize;

pub extern "user32" fn SetLayeredWindowAttributes(
    hwnd: HWND,
    crKey: u32,
    bAlpha: u8,
    dwFlags: u32,
) callconv(.winapi) i32;

// RedrawWindow — needed after clearing WS_EX_LAYERED: the style change is
// not repainted automatically (see "Layered Windows" in the Win32 docs).
pub const RDW_INVALIDATE: u32 = 0x0001;
pub const RDW_ERASE: u32 = 0x0004;
pub const RDW_ALLCHILDREN: u32 = 0x0080;
/// Leave the child windows' own invalid regions to their own `WM_PAINT`.
pub const RDW_NOCHILDREN: u32 = 0x0040;
/// Send `WM_PAINT` right now rather than leaving it in the queue. A SENT
/// message, so it runs on the caller's stack — which is the whole ordering
/// guarantee `hover_capture.zig` depends on (T282).
pub const RDW_UPDATENOW: u32 = 0x0100;
pub const RDW_FRAME: u32 = 0x0400;
pub extern "user32" fn RedrawWindow(
    hWnd: ?HWND,
    lprcUpdate: ?*const RECT,
    hrgnUpdate: ?*anyopaque,
    flags: u32,
) callconv(.winapi) i32;

pub extern "user32" fn SetTimer(
    hWnd: ?HWND,
    nIDEvent: usize,
    uElapse: u32,
    lpTimerFunc: ?*const anyopaque,
) callconv(.winapi) usize;

pub extern "user32" fn KillTimer(
    hWnd: ?HWND,
    uIDEvent: usize,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Synchronization API
// -----------------------------------------------------------------------

pub const HANDLE = std.os.windows.HANDLE;
pub const INFINITE: u32 = 0xFFFFFFFF;
pub const WAIT_OBJECT_0: u32 = 0x00000000;
pub const WAIT_TIMEOUT: u32 = 0x00000102;

pub extern "kernel32" fn CreateEventW(
    lpEventAttributes: ?*anyopaque,
    bManualReset: i32,
    bInitialState: i32,
    lpName: ?[*:0]const u16,
) callconv(.winapi) ?HANDLE;

pub extern "kernel32" fn SetEvent(
    hEvent: HANDLE,
) callconv(.winapi) i32;

pub extern "kernel32" fn ResetEvent(
    hEvent: HANDLE,
) callconv(.winapi) i32;

pub extern "kernel32" fn WaitForSingleObject(
    hHandle: HANDLE,
    dwMilliseconds: u32,
) callconv(.winapi) u32;

pub extern "kernel32" fn CloseHandle(
    hObject: HANDLE,
) callconv(.winapi) i32;

/// Wait on handles OR on a message for this thread's windows - what a thread
/// that owns a window waits with, so a broadcast `SendMessage` to that window
/// never hangs on it (T2766's slider thread).
pub extern "user32" fn MsgWaitForMultipleObjects(
    nCount: u32,
    pHandles: ?[*]const HANDLE,
    fWaitAll: i32,
    dwMilliseconds: u32,
    dwWakeMask: u32,
) callconv(.winapi) u32;
pub const QS_ALLINPUT: u32 = 0x04FF;

/// Cross-process coalescing (T695): the URL-scheme activation processes race
/// for this, and whoever creates it first owns the failure dialog. We never
/// wait on it — `ERROR_ALREADY_EXISTS` from `GetLastError` IS the answer.
pub extern "kernel32" fn CreateMutexW(
    lpMutexAttributes: ?*anyopaque,
    bInitialOwner: i32,
    lpName: ?[*:0]const u16,
) callconv(.winapi) ?HANDLE;

/// Ownership taken by a thread that died without releasing it (T850). The wait
/// SUCCEEDED — the caller owns the mutex — and the only extra fact is that the
/// state it guards may be torn. For the clipboard test lock that is a non-event:
/// the clipboard is re-established from scratch inside every critical section.
pub const WAIT_ABANDONED: u32 = 0x00000080;

pub extern "kernel32" fn ReleaseMutex(
    hMutex: HANDLE,
) callconv(.winapi) i32;

pub extern "kernel32" fn GetLastError() callconv(.winapi) u32;

pub const WAIT_FAILED: u32 = 0xFFFFFFFF;

/// A waitable timer that honours sub-tick due times (Windows 10 1803+), the
/// frame clock's fallback when the compositor clock is unavailable (T2365).
pub const CREATE_WAITABLE_TIMER_HIGH_RESOLUTION: u32 = 0x00000002;
pub const TIMER_ALL_ACCESS: u32 = 0x001F0003;

pub extern "kernel32" fn CreateWaitableTimerExW(
    lpTimerAttributes: ?*anyopaque,
    lpTimerName: ?[*:0]const u16,
    dwFlags: u32,
    dwDesiredAccess: u32,
) callconv(.winapi) ?HANDLE;

/// `lpDueTime` is in 100 ns units; negative is relative to now.
pub extern "kernel32" fn SetWaitableTimer(
    hTimer: HANDLE,
    lpDueTime: *const i64,
    lPeriod: i32,
    pfnCompletionRoutine: ?*const anyopaque,
    lpArgToCompletionRoutine: ?*anyopaque,
    fResume: i32,
) callconv(.winapi) i32;

pub extern "kernel32" fn WaitForMultipleObjects(
    nCount: u32,
    lpHandles: [*]const HANDLE,
    bWaitAll: i32,
    dwMilliseconds: u32,
) callconv(.winapi) u32;

// -----------------------------------------------------------------------
// Directory change notifications (T391, the viewer's live reload)
// -----------------------------------------------------------------------

pub const OVERLAPPED = std.os.windows.OVERLAPPED;
pub const INVALID_HANDLE_VALUE = std.os.windows.INVALID_HANDLE_VALUE;

pub const FILE_LIST_DIRECTORY: u32 = 0x0001;
pub const FILE_SHARE_READ: u32 = 0x0000_0001;
pub const FILE_SHARE_WRITE: u32 = 0x0000_0002;
pub const FILE_SHARE_DELETE: u32 = 0x0000_0004;
pub const OPEN_EXISTING: u32 = 3;
/// Required to open a DIRECTORY with `CreateFileW` at all.
pub const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000;
pub const FILE_FLAG_OVERLAPPED: u32 = 0x4000_0000;

pub const FILE_NOTIFY_CHANGE_FILE_NAME: u32 = 0x0000_0001;
pub const FILE_NOTIFY_CHANGE_ATTRIBUTES: u32 = 0x0000_0004;
pub const FILE_NOTIFY_CHANGE_SIZE: u32 = 0x0000_0008;
pub const FILE_NOTIFY_CHANGE_LAST_WRITE: u32 = 0x0000_0010;
pub const FILE_NOTIFY_CHANGE_CREATION: u32 = 0x0000_0040;

pub extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: ?HANDLE,
) callconv(.winapi) HANDLE;

// -----------------------------------------------------------------------
// Append-only file writing and the crash filter (T1686)
//
// The exit ledger opens its file `FILE_APPEND_DATA` WITHOUT `FILE_WRITE_DATA`
// - the same guarantee `main_ghostty.zig` relies on for the shared log sink:
// with append-only access Windows ignores the file pointer and places each
// write at the current end of file as one operation, so several Ghoztty
// processes sharing one ledger interleave whole lines instead of clobbering
// each other's bytes.
// -----------------------------------------------------------------------

pub const FILE_APPEND_DATA: u32 = 0x0000_0004;
pub const SYNCHRONIZE: u32 = 0x0010_0000;
pub const OPEN_ALWAYS: u32 = 4;
pub const FILE_ATTRIBUTE_NORMAL: u32 = 0x0000_0080;

pub extern "kernel32" fn WriteFile(
    hFile: HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: ?*u32,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) i32;

pub const SYSTEMTIME = extern struct {
    wYear: u16,
    wMonth: u16,
    wDayOfWeek: u16,
    wDay: u16,
    wHour: u16,
    wMinute: u16,
    wSecond: u16,
    wMilliseconds: u16,
};

pub extern "kernel32" fn GetSystemTime(lpSystemTime: *SYSTEMTIME) callconv(.winapi) void;

pub const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
pub const STILL_ACTIVE: u32 = 259;

pub extern "kernel32" fn OpenProcess(
    dwDesiredAccess: u32,
    bInheritHandle: i32,
    dwProcessId: u32,
) callconv(.winapi) ?HANDLE;

pub extern "kernel32" fn GetExitCodeProcess(
    hProcess: HANDLE,
    lpExitCode: *u32,
) callconv(.winapi) i32;

/// Returned by an unhandled-exception filter that wants the exception to keep
/// travelling - to WER, to a debugger, to any LocalDumps rule. The ledger's
/// filter always returns this: it makes a death legible, never survivable.
pub const EXCEPTION_CONTINUE_SEARCH: i32 = 0;

pub const EXCEPTION_RECORD = extern struct {
    ExceptionCode: u32,
    ExceptionFlags: u32,
    ExceptionRecord: ?*EXCEPTION_RECORD,
    ExceptionAddress: ?*anyopaque,
    NumberParameters: u32,
    ExceptionInformation: [15]usize,
};

pub const EXCEPTION_POINTERS = extern struct {
    ExceptionRecord: ?*EXCEPTION_RECORD,
    ContextRecord: ?*anyopaque,
};

pub const TOP_LEVEL_EXCEPTION_FILTER = *const fn (
    ?*EXCEPTION_POINTERS,
) callconv(.winapi) i32;

pub extern "kernel32" fn SetUnhandledExceptionFilter(
    lpTopLevelExceptionFilter: ?TOP_LEVEL_EXCEPTION_FILTER,
) callconv(.winapi) ?TOP_LEVEL_EXCEPTION_FILTER;

pub extern "kernel32" fn ReadDirectoryChangesW(
    hDirectory: HANDLE,
    lpBuffer: *anyopaque,
    nBufferLength: u32,
    bWatchSubtree: i32,
    dwNotifyFilter: u32,
    lpBytesReturned: ?*u32,
    lpOverlapped: ?*OVERLAPPED,
    lpCompletionRoutine: ?*const anyopaque,
) callconv(.winapi) i32;

pub extern "kernel32" fn CancelIoEx(
    hFile: HANDLE,
    lpOverlapped: ?*OVERLAPPED,
) callconv(.winapi) i32;

pub extern "kernel32" fn GetOverlappedResult(
    hFile: HANDLE,
    lpOverlapped: *OVERLAPPED,
    lpNumberOfBytesTransferred: *u32,
    bWait: i32,
) callconv(.winapi) i32;

// Stock object indices for GetStockObject
pub const BLACK_BRUSH: i32 = 4;
/// A pen that draws nothing, so `Polygon` fills its interior WITHOUT also
/// outlining it. Chrome glyphs are filled shapes (T232) and an outline would
/// re-introduce exactly the wide-pen bias the fill exists to remove.
pub const NULL_PEN: i32 = 8;

pub extern "gdi32" fn GetStockObject(
    i: i32,
) callconv(.winapi) ?*anyopaque;

/// Fill a closed polygon with the current brush, outlined with the current
/// pen. Right and bottom boundaries are EXCLUSIVE, like `Rectangle`.
pub extern "gdi32" fn Polygon(
    hdc: HDC,
    apt: [*]const POINT,
    cpt: i32,
) callconv(.winapi) i32;

/// Stroke an OPEN polyline with the current pen. Unlike `MoveToEx`/`LineTo`,
/// every supplied point is drawn (§8 of the design system: `LineTo` drops its
/// endpoint), which is what the Activity Monitor's trend charts need.
pub extern "gdi32" fn Polyline(
    hdc: HDC,
    apt: [*]const POINT,
    cpt: i32,
) callconv(.winapi) i32;

/// COLORREF is 0x00BBGGRR (blue in high byte, red in low byte).
pub fn RGB(r: u8, g: u8, b: u8) u32 {
    return @as(u32, r) | (@as(u32, g) << 8) | (@as(u32, b) << 16);
}

pub extern "gdi32" fn CreateSolidBrush(
    color: u32,
) callconv(.winapi) ?HBRUSH;

pub extern "gdi32" fn DeleteObject(
    ho: *anyopaque,
) callconv(.winapi) i32;

/// The COLORREF at (x, y) in `hdc`, or `CLR_INVALID` outside its clip region.
pub extern "gdi32" fn GetPixel(
    hdc: HDC,
    x: i32,
    y: i32,
) callconv(.winapi) u32;
pub const CLR_INVALID: u32 = 0xFFFFFFFF;

pub extern "user32" fn FillRect(
    hDC: HDC,
    lprc: *const RECT,
    hbr: HBRUSH,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Clipboard API
// -----------------------------------------------------------------------

// Clipboard format: Unicode text (UTF-16LE, null-terminated)
pub const CF_UNICODETEXT: u32 = 13;

// Clipboard image formats, in the order a reader should prefer them: V5 first
// because it is the only one carrying an alpha channel, then the plain DIB,
// then a bare HBITMAP (which GDI synthesises for anything else).
pub const CF_BITMAP: u32 = 2;
pub const CF_DIB: u32 = 8;
pub const CF_DIBV5: u32 = 17;
/// A list of files, as Explorer's own ctrl+C writes it (T1909).
pub const CF_HDROP: u32 = 15;

pub extern "user32" fn RegisterClipboardFormatW(
    lpszFormat: [*:0]const u16,
) callconv(.winapi) u32;

pub extern "user32" fn IsClipboardFormatAvailable(
    format: u32,
) callconv(.winapi) i32;

// GlobalAlloc flags
pub const GMEM_MOVEABLE: u32 = 0x0002;

pub extern "user32" fn OpenClipboard(
    hWndNewOwner: ?HWND,
) callconv(.winapi) i32;

pub extern "user32" fn CloseClipboard() callconv(.winapi) i32;

/// The window that currently has the clipboard open, or null when nobody does
/// (or the holder opened it with no window). Diagnostic only (T2231).
pub extern "user32" fn GetOpenClipboardWindow() callconv(.winapi) ?HWND;

pub extern "kernel32" fn QueryFullProcessImageNameW(
    hProcess: HANDLE,
    dwFlags: u32,
    lpExeName: [*]u16,
    lpdwSize: *u32,
) callconv(.winapi) i32;

pub extern "user32" fn EmptyClipboard() callconv(.winapi) i32;

pub extern "user32" fn GetClipboardData(
    uFormat: u32,
) callconv(.winapi) ?*anyopaque;

pub extern "user32" fn SetClipboardData(
    uFormat: u32,
    hMem: *anyopaque,
) callconv(.winapi) ?*anyopaque;

pub extern "kernel32" fn GlobalAlloc(
    uFlags: u32,
    dwBytes: usize,
) callconv(.winapi) ?*anyopaque;

pub extern "kernel32" fn GlobalLock(
    hMem: *anyopaque,
) callconv(.winapi) ?[*]u8;

pub extern "kernel32" fn GlobalUnlock(
    hMem: *anyopaque,
) callconv(.winapi) i32;

pub extern "kernel32" fn GlobalFree(
    hMem: *anyopaque,
) callconv(.winapi) ?*anyopaque;

pub extern "kernel32" fn GlobalSize(
    hMem: *anyopaque,
) callconv(.winapi) usize;

pub extern "kernel32" fn Sleep(
    dwMilliseconds: u32,
) callconv(.winapi) void;

// -----------------------------------------------------------------------
// Edit control / child window API
// -----------------------------------------------------------------------

pub const WM_COMMAND: u32 = 0x0111;
pub const WM_NOTIFY: u32 = 0x004E;
pub const WM_CTLCOLOREDIT: u32 = 0x0133;
pub const WM_CTLCOLORSTATIC: u32 = 0x0138;
pub const WM_CTLCOLORBTN: u32 = 0x0135;
pub const WM_CTLCOLORLISTBOX: u32 = 0x0134;

// LISTBOX control styles, messages, and notifications (T22c machine chooser).
pub const LBS_NOTIFY: u32 = 0x0001;
pub const LBS_HASSTRINGS: u32 = 0x0040;
pub const LB_ADDSTRING: u32 = 0x0180;
pub const LB_RESETCONTENT: u32 = 0x0184;
pub const LB_SETCURSEL: u32 = 0x0186;
pub const LB_GETCURSEL: u32 = 0x0188;
pub const LB_GETCOUNT: u32 = 0x018B;
pub const LBN_SELCHANGE: u16 = 1;
pub const LBN_DBLCLK: u16 = 2;

// Owner-drawn LISTBOX rows (T172 machine chooser). The listbox reports item
// geometry to its parent (WM_MEASUREITEM) and asks it to paint each row
// (WM_DRAWITEM) instead of rendering a system-blue string bar.
pub const LBS_OWNERDRAWFIXED: u32 = 0x0010;
pub const LBS_NOINTEGRALHEIGHT: u32 = 0x0100;
pub const LB_GETITEMRECT: u32 = 0x0198;
pub const LB_GETITEMHEIGHT: u32 = 0x01A1;
pub const LB_ITEMFROMPOINT: u32 = 0x01A9;
pub const LB_SETITEMHEIGHT: u32 = 0x01A0;
pub const WM_MEASUREITEM: u32 = 0x002C;
pub const WM_DRAWITEM: u32 = 0x002B;
pub const ODT_LISTBOX: u32 = 2;
pub const ODT_BUTTON: u32 = 4;
pub const ODA_DRAWENTIRE: u32 = 0x0001;
pub const ODS_SELECTED: u32 = 0x0001;
pub const ODS_DISABLED: u32 = 0x0004;
pub const ODS_FOCUS: u32 = 0x0010;
/// Windows keeps focus rectangles hidden until the user navigates by keyboard
/// (the `UISF_HIDEFOCUS` UI state), and passes that down to an owner-drawn
/// control in `itemState` so its painter can honour it (T828).
pub const ODS_NOFOCUSRECT: u32 = 0x0200;

// The UI-state mechanism itself, for a CUSTOM-painted surface that gets no
// `itemState` to read it from (T1009). A top-level window's state is changed
// with WM_CHANGEUISTATE (DefWindowProc turns that into WM_UPDATEUISTATE for the
// window and its children) and read back with WM_QUERYUISTATE.
pub const WM_CHANGEUISTATE: u32 = 0x0127;
pub const WM_UPDATEUISTATE: u32 = 0x0128;
pub const WM_QUERYUISTATE: u32 = 0x0129;
pub const UIS_SET: u16 = 1;
pub const UIS_CLEAR: u16 = 2;
/// Let the system decide from the LAST INPUT EVENT: keyboard clears the hide
/// bits, mouse sets them. What a dialog does when it is created.
pub const UIS_INITIALIZE: u16 = 3;
pub const UISF_HIDEFOCUS: u16 = 0x1;
pub const UISF_HIDEACCEL: u16 = 0x2;

/// MAKEWPARAM(action, flags) for WM_CHANGEUISTATE / WM_UPDATEUISTATE.
pub fn uiStateWParam(action: u16, flags: u16) usize {
    return @as(usize, action) | (@as(usize, flags) << 16);
}

pub const MEASUREITEMSTRUCT = extern struct {
    CtlType: u32,
    CtlID: u32,
    itemID: u32,
    itemWidth: u32,
    itemHeight: u32,
    itemData: usize,
};

pub const DRAWITEMSTRUCT = extern struct {
    CtlType: u32,
    CtlID: u32,
    itemID: u32,
    itemAction: u32,
    itemState: u32,
    hwndItem: ?HWND,
    hDC: HDC,
    rcItem: RECT,
    itemData: usize,
};

// EDIT cue banner ("placeholder" text shown while empty and unfocused).
pub const EM_SETCUEBANNER: u32 = 0x1501;
/// An EDIT's left (LOWORD) and right (HIWORD) margins, in pixels.
pub const EM_GETMARGINS: u32 = 0x00D4;
/// An EDIT's formatting rectangle (lparam: *RECT): where its text starts.
pub const EM_GETRECT: u32 = 0x00B2;
/// Select a range of an EDIT's text; `(0, -1)` selects all, so typing replaces
/// a seeded value.
pub const EM_GETSEL: u32 = 0x00B0;
pub const EM_SETSEL: u32 = 0x00B1;
/// Cap what an EDIT will accept, in characters — the control's own bound, so a
/// paste is truncated by the control rather than silently overrunning whatever
/// buffer reads it back (T1184's find field).
pub const EM_LIMITTEXT: u32 = 0x00C5;

// COMBOBOX control styles and messages (T174's Host Settings shell field —
// Mac's editable NSComboBox with the shell presets).
/// An editable combo box: a text field plus a drop-down list, so a preset can
/// be picked OR any other path typed. (`CBS_DROPDOWNLIST` would be read-only.)
pub const CBS_DROPDOWN: u32 = 0x0002;
pub const CBS_AUTOHSCROLL: u32 = 0x0040;
pub const CB_ADDSTRING: u32 = 0x0143;
pub const CB_SETITEMHEIGHT: u32 = 0x0153;
pub const CB_GETITEMHEIGHT: u32 = 0x0154;
/// Whether the drop-down list is currently open. Enter/Escape must close the
/// LIST when it is, not commit/cancel the dialog behind it.
pub const CB_GETDROPPEDSTATE: u32 = 0x0157;
/// The combo's own cue banner ("placeholder"), so the inner EDIT never has to
/// be found to set one.
pub const CB_SETCUEBANNER: u32 = 0x1703;

// Button control styles / notifications
pub const BS_DEFPUSHBUTTON: u32 = 0x00000001;
/// A checkbox whose check state the OWNER sets (BM_SETCHECK) — for toggles
/// whose flip can fail or complete asynchronously, so the box never shows a
/// state the underlying work has not reached (T547).
pub const BS_CHECKBOX: u32 = 0x00000002;
/// A checkbox that toggles its own check state on click (no BM_SETCHECK from
/// the WM_COMMAND handler needed).
pub const BS_AUTOCHECKBOX: u32 = 0x00000003;
pub const BN_CLICKED: u16 = 0;
pub const BM_GETCHECK: u32 = 0x00F0;
pub const BM_SETCHECK: u32 = 0x00F1;
pub const BST_UNCHECKED: usize = 0;
pub const BST_CHECKED: usize = 1;
/// A button the owner paints itself (`WM_DRAWITEM`). The chooser's "Sign Out"
/// is a LINK, which no system button style draws — but it still has to be a
/// BUTTON so it keeps a tab stop, a focus rect and BN_CLICKED (T311).
pub const BS_OWNERDRAW: u32 = 0x0000000B;
// STATIC control styles.
pub const SS_CENTER: u32 = 0x0001;
pub const SS_RIGHT: u32 = 0x0002;
pub const SS_CENTERIMAGE: u32 = 0x0200;
/// Middle-truncate with an ellipsis when the text does not fit — Mac
/// middle-truncates the account email (win32-machine-chooser.md §2.4), which
/// keeps the domain visible where `SS_ENDELLIPSIS` would eat it.
pub const SS_PATHELLIPSIS: u32 = 0x00008000;

// -------------------------------------------------------------------------
// RichEdit (T635 — the viewer feedback composer's text control, D43's answer)
//
// The control lives in Msftedit.dll, which is NOT loaded by default: the DLL
// registers its window classes from its entry point, so a `CreateWindowExW`
// before the `LoadLibraryW` fails with "class not registered". Everything
// below is the subset the composer uses; RichEdit's message numbers are all
// `WM_USER (0x0400) + n`, spelled out here so a reader can check them against
// richedit.h without arithmetic.
// -------------------------------------------------------------------------

/// Msftedit's own class, i.e. RichEdit 4.1 and later. `RICHEDIT_CLASS`
/// ("RichEdit20W") is riched20.dll's older one and is deliberately not used.
pub const MSFTEDIT_CLASS = std.unicode.utf8ToUtf16LeStringLiteral("RichEdit50W");
pub const MSFTEDIT_DLL = std.unicode.utf8ToUtf16LeStringLiteral("Msftedit.dll");

/// Background colour of the whole control. wparam 0 = use the given COLORREF,
/// 1 = fall back to the system window colour. RichEdit paints its own
/// background, so this is the ONLY way the pill's fill reaches it.
pub const EM_SETBKGNDCOLOR: u32 = 0x0443; // WM_USER + 67
pub const EM_SETCHARFORMAT: u32 = 0x0444; // WM_USER + 68
pub const EM_SETEVENTMASK: u32 = 0x0445; // WM_USER + 69
/// Read the formatting the composer would otherwise blindly re-set (T644):
/// skipping a set that would change nothing is what keeps RichEdit's
/// group-typing aggregation — and therefore word-at-a-time undo — intact.
pub const EM_GETCHARFORMAT: u32 = 0x043A; // WM_USER + 58
pub const EM_GETPARAFORMAT: u32 = 0x043D; // WM_USER + 61
/// The door to RichEdit's COM side (`IRichEditOle`, and through it the TOM's
/// `ITextDocument`) — how programmatic formatting is kept OFF the undo stack
/// (T644; its one caller, the composer's RichEdit, went in T1704).
pub const EM_GETOLEINTERFACE: u32 = 0x043C; // WM_USER + 60
/// Cap on the undo stack. 0 disables undo entirely; the composer leaves the
/// default in place and only names the message so the intent is greppable.
pub const EM_SETUNDOLIMIT: u32 = 0x0452; // WM_USER + 82
pub const EM_EXSETSEL: u32 = 0x0437; // WM_USER + 55
pub const EM_EXGETSEL: u32 = 0x0434; // WM_USER + 52
/// Paragraph formatting — how the composer indents a quoted block (T641).
/// Applies to every paragraph the selection touches, so a quote is selected
/// and then set.
pub const EM_SETPARAFORMAT: u32 = 0x0447; // WM_USER + 71
/// Replace the selection with text, keeping it on the undo stack when wparam
/// is TRUE. The insertion point ends up after what was inserted.
pub const EM_REPLACESEL: u32 = 0x00C2;
/// Read the control's text WITHOUT the CR->CRLF translation `WM_GETTEXT`
/// does. That is load-bearing for T641: with bare CRs, a byte offset into the
/// pane's LF buffer is the same number as a character index in the control,
/// so a quote's span can be computed in pure code and handed straight to
/// `EM_EXSETSEL`. With CRLF the two drift by one per line break.
pub const EM_GETTEXTEX: u32 = 0x045E; // WM_USER + 94
/// Where a character sits in client coordinates. RichEdit's is NOT the EDIT
/// message of the same name: wparam is a `POINTL*` that receives the position
/// and lparam is the index, where the EDIT version packs the point into the
/// return value.
pub const EM_POSFROMCHAR: u32 = 0x04D6; // WM_USER + 214
pub const EM_GETLINECOUNT: u32 = 0x00BA;
pub const EM_SCROLLCARET: u32 = 0x00B7;

/// Which notifications the control is allowed to send its parent. RichEdit
/// sends NONE by default — an EN_CHANGE that never arrives is the classic
/// "my RichEdit does not notify" bug.
pub const ENM_CHANGE: usize = 0x00000001;

/// `EM_SETCHARFORMAT` targets.
pub const SCF_DEFAULT: usize = 0x0000;
pub const SCF_SELECTION: usize = 0x0001;
pub const SCF_ALL: usize = 0x0004;

/// `CHARFORMAT2W.dwMask` bits the composer sets.
pub const CFM_COLOR: u32 = 0x40000000;
/// The tint behind a quoted block (T641). RichEdit paints a background colour
/// as tight line boxes, which is why the accent bar down the left is drawn by
/// hand rather than asked for here.
pub const CFM_BACKCOLOR: u32 = 0x04000000;

/// `CHARFORMAT2W.dwEffects` bits. Each shares its value with its `CFM_` twin;
/// an effect bit SET on a read means the colour is "auto" and the matching
/// `crTextColor`/`crBackColor` is not what is on screen — which is why the
/// composer's is-it-already-plain check (T644) must see them clear before it
/// trusts the colour fields.
pub const CFE_AUTOCOLOR: u32 = 0x40000000;
pub const CFE_AUTOBACKCOLOR: u32 = 0x04000000;

/// `PARAFORMAT2.dwMask` bits the composer sets: the left indent that makes a
/// quoted block read as a block.
pub const PFM_STARTINDENT: u32 = 0x00000001;

/// Paragraph formatting, v2 (`PARAFORMAT2`) — distinguished from v1 by
/// `cbSize`, exactly like `CHARFORMAT2W`. Indents are in TWIPs (1/1440"), so
/// 15 twips is one DIP and the control does the DPI conversion itself.
pub const PARAFORMAT2 = extern struct {
    cbSize: u32,
    dwMask: u32,
    wNumbering: u16,
    wEffects: u16,
    dxStartIndent: i32,
    dxRightIndent: i32,
    dxOffset: i32,
    wAlignment: u16,
    cTabCount: i16,
    rgxTabs: [32]i32,
    dySpaceBefore: i32,
    dySpaceAfter: i32,
    dyLineSpacing: i32,
    sStyle: i16,
    bLineSpacingRule: u8,
    bOutlineLevel: u8,
    wShadingWeight: u16,
    wShadingStyle: u16,
    wNumberingStart: u16,
    wNumberingStyle: u16,
    wNumberingTab: u16,
    wBorderSpace: u16,
    wBorderWidth: u16,
    wBorders: u16,
};

/// `EM_GETTEXTEX`'s in-parameter. `cb` is a BYTE count for a wide buffer, and
/// `flags` of 0 (`GT_DEFAULT`) is what leaves line breaks as bare CR.
pub const GETTEXTEX = extern struct {
    cb: u32,
    flags: u32,
    codepage: u32,
    lpDefaultChar: ?*const anyopaque,
    lpUsedDefChar: ?*anyopaque,
};

/// `GETTEXTEX.codepage` for UTF-16.
pub const CP_UNICODE: u32 = 1200;

/// The character-formatting struct, in its `CHARFORMAT2W` (v2, wide) form —
/// which is what `EM_SETCHARFORMAT` expects from Msftedit. `cbSize` is how the
/// control tells v1 from v2, so it must be the size of THIS struct.
pub const CHARFORMAT2W = extern struct {
    cbSize: u32,
    dwMask: u32,
    dwEffects: u32,
    yHeight: i32,
    yOffset: i32,
    crTextColor: u32,
    bCharSet: u8,
    bPitchAndFamily: u8,
    szFaceName: [32]u16,
    wWeight: u16,
    sSpacing: i16,
    crBackColor: u32,
    lcid: u32,
    dwReserved: u32,
    sStyle: i16,
    wKerning: u16,
    bUnderlineType: u8,
    bAnimation: u8,
    bRevAuthor: u8,
    bReserved1: u8,
};

/// A character range for `EM_EXSETSEL`. `cpMax` of -1 means "to the end", so
/// `(0, -1)` selects everything.
pub const CHARRANGE = extern struct {
    cpMin: i32,
    cpMax: i32,
};

/// `EM_POSFROMCHAR`'s out-parameter.
pub const POINTL = extern struct {
    x: i32,
    y: i32,
};

// Edit control notification codes (high word of wParam in WM_COMMAND)
pub const EN_CHANGE: u16 = 0x0300;
pub const EN_SETFOCUS: u16 = 0x0100;
pub const EN_KILLFOCUS: u16 = 0x0200;

// Edit control styles
pub const ES_AUTOHSCROLL: u32 = 0x0080;
// Multi-line edit styles for the pane-banner editor (T35).
pub const ES_MULTILINE: u32 = 0x0004;
pub const ES_AUTOVSCROLL: u32 = 0x0040;
pub const ES_WANTRETURN: u32 = 0x1000;
// Selectable-but-not-editable value cells in a dialog's labelled rows (T1556).
// A read-only edit asks its parent for WM_CTLCOLORSTATIC, not ...EDIT.
pub const ES_READONLY: u32 = 0x0800;
pub const EM_SETMARGINS: u32 = 0x00D3;
pub const EC_LEFTMARGIN: usize = 0x0001;
pub const EC_RIGHTMARGIN: usize = 0x0002;

// Window styles for child windows
pub const WS_CHILD: u32 = 0x40000000;
pub const WS_VISIBLE_STYLE: u32 = 0x10000000;
pub const WS_BORDER: u32 = 0x00800000;
/// A control the Tab key stops on. This dialog drives its own focus cycle, so
/// it matters for the SysLink alone, which reads the bit to decide whether its
/// anchors take keyboard focus at all.
pub const WS_TABSTOP: u32 = 0x00010000;
/// Excludes the areas occupied by child windows when painting the parent.
/// A viewer pane needs it: WebView2 parents its own Chromium windows inside
/// the pane's host window, and painting the pane background over them is a
/// visible flash on every resize.
pub const WS_CLIPCHILDREN: u32 = 0x02000000;
pub const WS_CLIPSIBLINGS: u32 = 0x04000000;

pub extern "user32" fn SetFocus(
    hWnd: ?HWND,
) callconv(.winapi) ?HWND;

pub extern "user32" fn GetFocus() callconv(.winapi) ?HWND;
/// Whether `child` is `parent` itself or a descendant of it at any depth.
/// The composer's focus test (T934): its caret lives in a Chromium window
/// several levels down inside the band, which no equality test can name.
pub extern "user32" fn IsChild(parent: HWND, child: HWND) callconv(.winapi) BOOL;

pub extern "user32" fn GetActiveWindow() callconv(.winapi) ?HWND;

/// Enables or disables mouse and keyboard input to the window. Used for
/// modal-ish dialogs: disable the owner while the dialog is open.
pub extern "user32" fn EnableWindow(
    hWnd: HWND,
    bEnable: i32,
) callconv(.winapi) i32;

pub extern "user32" fn GetWindowTextW(
    hWnd: HWND,
    lpString: [*]u16,
    nMaxCount: i32,
) callconv(.winapi) i32;

pub extern "user32" fn GetWindowTextLengthW(
    hWnd: HWND,
) callconv(.winapi) i32;

pub extern "user32" fn MoveWindow(
    hWnd: HWND,
    X: i32,
    Y: i32,
    nWidth: i32,
    nHeight: i32,
    bRepaint: i32,
) callconv(.winapi) i32;

// Imported under an underscore-suffixed Zig name to avoid colliding
// with `std.os.windows.user32.IsWindowVisible`. The `@extern` builtin
// pins the actual import name to "IsWindowVisible".
pub const IsWindowVisible_: *const fn (HWND) callconv(.winapi) i32 = @extern(
    *const fn (HWND) callconv(.winapi) i32,
    .{ .name = "IsWindowVisible", .library_name = "user32" },
);

pub extern "gdi32" fn SetBkColor(
    hdc: HDC,
    color: u32,
) callconv(.winapi) u32;

pub extern "gdi32" fn SetTextColor(
    hdc: HDC,
    color: u32,
) callconv(.winapi) u32;

pub extern "gdi32" fn CreateFontW(
    cHeight: i32,
    cWidth: i32,
    cEscapement: i32,
    cOrientation: i32,
    cWeight: i32,
    bItalic: u32,
    bUnderline: u32,
    bStrikeOut: u32,
    iCharSet: u32,
    iOutPrecision: u32,
    iClipPrecision: u32,
    iQuality: u32,
    iPitchAndFamily: u32,
    pszFaceName: ?[*:0]const u16,
) callconv(.winapi) ?*anyopaque;

/// Grayscale antialiasing (`LOGFONT.lfQuality`). Chrome glyphs from the
/// system icon font are drawn with this rather than ClearType: subpixel
/// fringing on a colored fill (the close button's red) reads as a dirty
/// glyph, and Windows' own caption glyphs are grayscale too.
pub const ANTIALIASED_QUALITY: u32 = 4;

/// `LOGFONT.lfFaceName` capacity, including the terminator.
pub const LF_FACESIZE: usize = 32;

pub extern "gdi32" fn GetTextFaceW(
    hdc: HDC,
    c: i32,
    lpName: ?[*]u16,
) callconv(.winapi) i32;

pub const WM_SETFONT: u32 = 0x0030;

pub extern "user32" fn SendMessageW(
    hWnd: HWND,
    Msg: u32,
    wParam: usize,
    lParam: isize,
) callconv(.winapi) isize;

// -----------------------------------------------------------------------
// MessageBox API
// -----------------------------------------------------------------------

pub const MB_OK: u32 = 0x00000000;
pub const MB_OKCANCEL: u32 = 0x00000001;
pub const MB_YESNO: u32 = 0x00000004;
pub const MB_YESNOCANCEL: u32 = 0x00000003;
pub const MB_ICONWARNING: u32 = 0x00000030;
pub const MB_ICONINFORMATION: u32 = 0x00000040;
pub const MB_DEFBUTTON2: u32 = 0x00000100;
pub const MB_DEFBUTTON3: u32 = 0x00000200;
pub const IDOK: i32 = 1;
pub const IDCANCEL: i32 = 2;
pub const IDYES: i32 = 6;
pub const IDNO: i32 = 7;

pub extern "user32" fn MessageBoxW(
    hWnd: ?HWND,
    lpText: [*:0]const u16,
    lpCaption: [*:0]const u16,
    uType: u32,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Scrollbar API
// -----------------------------------------------------------------------

pub const SB_VERT: i32 = 1;
pub const SIF_ALL: u32 = 0x0017;
pub const SIF_POS: u32 = 0x0004;
pub const SIF_RANGE: u32 = 0x0001;
pub const SIF_PAGE: u32 = 0x0002;
pub const SIF_TRACKPOS: u32 = 0x0010;
pub const SIF_DISABLENOSCROLL: u32 = 0x0008;

pub const WM_VSCROLL: u32 = 0x0115;

// Scrollbar request codes (from wParam low word)
pub const SB_LINEUP: u16 = 0;
pub const SB_LINEDOWN: u16 = 1;
pub const SB_PAGEUP: u16 = 2;
pub const SB_PAGEDOWN: u16 = 3;
pub const SB_THUMBTRACK: u16 = 5;
pub const SB_THUMBPOSITION: u16 = 4;
pub const SB_TOP: u16 = 6;
pub const SB_BOTTOM: u16 = 7;

pub const SCROLLINFO = extern struct {
    cbSize: u32,
    fMask: u32,
    nMin: i32,
    nMax: i32,
    nPage: u32,
    nPos: i32,
    nTrackPos: i32,
};

pub extern "user32" fn SetScrollInfo(
    hwnd: HWND,
    nBar: i32,
    lpsi: *const SCROLLINFO,
    redraw: i32,
) callconv(.winapi) i32;

pub extern "user32" fn GetScrollInfo(
    hwnd: HWND,
    nBar: i32,
    lpsi: *SCROLLINFO,
) callconv(.winapi) i32;

// Window style for vertical scrollbar
pub const WS_VSCROLL: u32 = 0x00200000;

pub extern "user32" fn ShowScrollBar(
    hWnd: HWND,
    wBar: i32,
    bShow: i32,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Shell notification (tray icon + balloon) API
// -----------------------------------------------------------------------

pub const NIM_ADD: u32 = 0x00000000;
pub const NIM_MODIFY: u32 = 0x00000001;
pub const NIM_DELETE: u32 = 0x00000002;
pub const NIM_SETVERSION: u32 = 0x00000004;

/// `uVersion` values for NIM_SETVERSION. Without a NIM_SETVERSION call an
/// icon keeps the shell's DEFAULT pre-5.0 ("Windows 95") behavior, under
/// which the NIN_* balloon notifications below are never sent at all — see
/// `tray_notify.zig` for why that matters and why we pick 3 over 4.
pub const NOTIFYICON_VERSION: u32 = 3;
pub const NOTIFYICON_VERSION_4: u32 = 4;

pub const NIF_MESSAGE: u32 = 0x00000001;
pub const NIF_ICON: u32 = 0x00000002;
pub const NIF_TIP: u32 = 0x00000004;
pub const NIF_INFO: u32 = 0x00000010;

// Tray-icon callback message values (delivered as lparam in the
// uCallbackMessage handler).
pub const NIN_BALLOONSHOW: u32 = 0x0402;
pub const NIN_BALLOONHIDE: u32 = 0x0403;
pub const NIN_BALLOONTIMEOUT: u32 = 0x0404;
pub const NIN_BALLOONUSERCLICK: u32 = 0x0405;

pub const NIIF_INFO: u32 = 0x00000001;

pub const NOTIFYICONDATAW = extern struct {
    cbSize: u32,
    hWnd: ?HWND,
    uID: u32,
    uFlags: u32,
    uCallbackMessage: u32,
    hIcon: ?HICON,
    szTip: [128]u16,
    dwState: u32,
    dwStateMask: u32,
    szInfo: [256]u16,
    uVersion_or_uTimeout: u32,
    szInfoTitle: [64]u16,
    dwInfoFlags: u32,
};

pub extern "shell32" fn Shell_NotifyIconW(
    dwMessage: u32,
    lpData: *NOTIFYICONDATAW,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// IMM32 (Input Method Manager) API
// -----------------------------------------------------------------------

pub const HIMC = *opaque {};

pub const COMPOSITIONFORM = extern struct {
    dwStyle: u32,
    ptCurrentPos: POINT,
    rcArea: RECT,
};

pub extern "imm32" fn ImmGetContext(
    hWnd: HWND,
) callconv(.winapi) ?HIMC;

pub extern "imm32" fn ImmNotifyIME(
    hIMC: HIMC,
    dwAction: u32,
    dwIndex: u32,
    dwValue: u32,
) callconv(.winapi) i32;
pub const NI_COMPOSITIONSTR: u32 = 0x0015;
pub const CPS_CANCEL: u32 = 0x0004;

pub extern "imm32" fn ImmReleaseContext(
    hWnd: HWND,
    hIMC: HIMC,
) callconv(.winapi) i32;

pub extern "imm32" fn ImmGetCompositionStringW(
    hIMC: HIMC,
    dwIndex: u32,
    lpBuf: ?[*]u16,
    dwBufLen: u32,
) callconv(.winapi) i32;

pub extern "imm32" fn ImmSetCompositionWindow(
    hIMC: HIMC,
    lpCompForm: *const COMPOSITIONFORM,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// DWM (Desktop Window Manager) API
// -----------------------------------------------------------------------

/// DWMWA_USE_IMMERSIVE_DARK_MODE — tells DWM to use dark-mode window chrome.
/// Supported on Windows 10 build 18985+ (formally documented from Windows 11).
pub const DWMWA_USE_IMMERSIVE_DARK_MODE: u32 = 20;
/// Title-bar fill color (Windows 11 22H2+). COLORREF 0x00BBGGRR.
pub const DWMWA_CAPTION_COLOR: u32 = 35;
// Sentinel for DWMWA_CAPTION_COLOR/TEXT_COLOR meaning "use the system default".
pub const DWMWA_COLOR_DEFAULT: u32 = 0xFFFFFFFF;
/// Title-bar text color (Windows 11 22H2+). COLORREF 0x00BBGGRR.
pub const DWMWA_TEXT_COLOR: u32 = 36;
/// Border color (Windows 11+). COLORREF 0x00BBGGRR.
pub const DWMWA_BORDER_COLOR: u32 = 34;
/// System backdrop material (Windows 11 22H2+), a `DWM_SYSTEMBACKDROP_TYPE`
/// (`blur_backdrop.Backdrop`). Carries `background-blur` (T1788).
pub const DWMWA_SYSTEMBACKDROP_TYPE: u32 = 38;

// `MARGINS` + `DwmExtendFrameIntoClientArea` used to be declared here and were
// never called. They are the entry point to a DWM system backdrop (Mica /
// Acrylic) behind the chrome, and T306 evaluated that and decided AGAINST it —
// measured: our GDI-painted band writes no alpha, so opening glass into the
// client area washes the band out (#7e6734 -> #a69368) and drops the title to
// 3.0:1, under the 4.5:1 floor. See "Window material" in
// `docs/design/win32-design-system.md` before reaching for them again.

pub extern "uxtheme" fn SetWindowTheme(
    hwnd: HWND,
    pszSubAppName: ?[*:0]const u16,
    pszSubIdList: ?[*:0]const u16,
) callconv(.winapi) i32;

/// `DWM_BLURBEHIND` (T1787). With `fEnable` and an EMPTY `hRgnBlur`, DWM
/// composes the window by the alpha channel of its pixels and blurs nothing -
/// the documented switch from whole-window opacity to per-pixel alpha.
pub const DWM_BLURBEHIND = extern struct {
    dwFlags: u32,
    fEnable: i32,
    hRgnBlur: ?*anyopaque,
    fTransitionOnMaximized: i32,
};
pub const DWM_BB_ENABLE: u32 = 0x1;
pub const DWM_BB_BLURREGION: u32 = 0x2;

pub extern "dwmapi" fn DwmEnableBlurBehindWindow(
    hwnd: HWND,
    pBlurBehind: *const DWM_BLURBEHIND,
) callconv(.winapi) i32;

pub extern "dwmapi" fn DwmSetWindowAttribute(
    hwnd: HWND,
    dwAttribute: u32,
    pvAttribute: *const anyopaque,
    cbAttribute: u32,
) callconv(.winapi) i32;

/// Block until the compositor has presented a frame (T2485: a layered window
/// just shown is only on screen after the next composition).
pub extern "dwmapi" fn DwmFlush() callconv(.winapi) i32;

/// A live DWM thumbnail of `hwndSource` drawn into `hwndDestination` (both
/// top-level windows of this process here). The quick terminal's slide is one
/// (T2766, `QuickTerminalSlider.zig`). `HTHUMBNAIL` is a handle.
pub extern "dwmapi" fn DwmRegisterThumbnail(
    hwndDestination: HWND,
    hwndSource: HWND,
    phThumbnailId: *?*anyopaque,
) callconv(.winapi) i32;

pub extern "dwmapi" fn DwmUnregisterThumbnail(
    hThumbnailId: *anyopaque,
) callconv(.winapi) i32;

/// `ptnProperties` is a packed `DWM_THUMBNAIL_PROPERTIES` (45 bytes; dwmapi.h
/// is `pshpack1`) - build it with `quick_terminal_slide.thumbProps`.
pub extern "dwmapi" fn DwmUpdateThumbnailProperties(
    hThumbnailId: *anyopaque,
    ptnProperties: *const anyopaque,
) callconv(.winapi) i32;

/// `DWMWA_CLOAK` [set] — cloak or uncloak a window of this process (BOOL). A
/// cloaked window is still composed by DWM (so a thumbnail of it is live) but
/// is not drawn and takes no input.
pub const DWMWA_CLOAK: u32 = 13;

/// `sizeof(DWM_TIMING_INFO)`: dwmapi.h declares it under `pshpack1`, so it is
/// handled as raw bytes rather than an extern struct whose padding would make
/// `cbSize` wrong (T2724). `rateRefresh` is the two u32s at offsets 4 and 8.
pub const DWM_TIMING_INFO_SIZE: u32 = 292;
pub const DWM_TIMING_INFO_RATE_REFRESH_OFFSET: usize = 4;

/// The composition's timing; `hwnd` must be null on Windows 8.1 and later.
pub extern "dwmapi" fn DwmGetCompositionTimingInfo(
    hwnd: ?HWND,
    pTimingInfo: *anyopaque,
) callconv(.winapi) i32;

pub extern "dwmapi" fn DwmGetWindowAttribute(
    hwnd: HWND,
    dwAttribute: u32,
    pvAttribute: *anyopaque,
    cbAttribute: u32,
) callconv(.winapi) i32;

/// `DWMWA_CLOAKED` — the window is composed but not drawn. Non-zero for a
/// window on another virtual desktop, or one the shell has cloaked. There is no
/// window message for entering or leaving this state, so it can only be polled
/// (T290).
pub const DWMWA_CLOAKED: u32 = 14;

/// `DWMWA_EXTENDED_FRAME_BOUNDS` — the window's frame as it is actually DRAWN,
/// in screen coordinates. `GetWindowRect` reports a few pixels more on every
/// side: the invisible resize border DWM leaves around a window for grabbing.
/// A screenshot cropped to `GetWindowRect` therefore comes out with a rim of
/// whatever was behind it (T670).
pub const DWMWA_EXTENDED_FRAME_BOUNDS: u32 = 9;

// -----------------------------------------------------------------------
// GDI double-buffered painting API
// -----------------------------------------------------------------------

pub extern "gdi32" fn CreateCompatibleDC(hdc: ?HDC) callconv(.winapi) ?HDC;
pub extern "gdi32" fn CreateCompatibleBitmap(hdc: HDC, cx: i32, cy: i32) callconv(.winapi) ?*anyopaque;
pub extern "gdi32" fn SelectObject(hdc: HDC, h: ?*anyopaque) callconv(.winapi) ?*anyopaque;
pub extern "gdi32" fn DeleteDC(hdc: HDC) callconv(.winapi) i32;
/// Flush the calling thread's GDI batch. Needed before READING the bits of a
/// DIB section that GDI drew into: the drawing calls are batched, so a direct
/// read can otherwise see the surface as it was before them.
pub extern "gdi32" fn GdiFlush() callconv(.winapi) i32;
pub extern "gdi32" fn BitBlt(hdcDest: HDC, x: i32, y: i32, cx: i32, cy: i32, hdcSrc: HDC, x1: i32, y1: i32, rop: u32) callconv(.winapi) i32;
/// Bounding box of a DC's clip region, in logical units (T1787: how big the
/// alpha-correct chrome buffer has to be for this paint).
pub extern "gdi32" fn GetClipBox(hdc: HDC, lprect: *RECT) callconv(.winapi) i32;
pub extern "gdi32" fn SetViewportOrgEx(hdc: HDC, x: i32, y: i32, lppt: ?*POINT) callconv(.winapi) i32;
pub extern "gdi32" fn GetViewportOrgEx(hdc: HDC, lppt: *POINT) callconv(.winapi) i32;
pub extern "gdi32" fn OffsetViewportOrgEx(hdc: HDC, x: i32, y: i32, lppt: ?*POINT) callconv(.winapi) i32;
// DrawTextW is exported by user32.dll, not gdi32.dll. The previous
// declaration on gdi32 worked only because user32 was linked anyway.
pub extern "user32" fn DrawTextW(hdc: HDC, lpchText: [*]const u16, cchText: i32, lprc: *RECT, format: u32) callconv(.winapi) i32;
pub extern "gdi32" fn SetBkMode(hdc: HDC, mode: i32) callconv(.winapi) i32;
// Pane-banner run painting (T35): sequential styled text segments.
pub extern "gdi32" fn TextOutW(hdc: HDC, x: i32, y: i32, lpString: [*]const u16, c: i32) callconv(.winapi) i32;
pub extern "gdi32" fn GetTextExtentPoint32W(hdc: HDC, lpString: [*]const u16, c: i32, psizl: *SIZE) callconv(.winapi) i32;
/// Longest prefix that fits a pixel budget: `lpnFit` receives the number of
/// UTF-16 units of `lpszString` that fit within `nMaxExtent`. One call
/// instead of a measure-per-prefix loop when breaking a long unbroken token
/// mid-string in a banner table cell (T123).
pub extern "gdi32" fn GetTextExtentExPointW(
    hdc: HDC,
    lpszString: [*]const u16,
    cchString: i32,
    nMaxExtent: i32,
    lpnFit: ?*i32,
    lpnDx: ?[*]i32,
    lpSize: *SIZE,
) callconv(.winapi) i32;
pub extern "gdi32" fn CreatePen(iStyle: i32, cWidth: i32, color: u32) callconv(.winapi) ?*anyopaque;
pub const PS_SOLID: i32 = 0;
/// A dotted cosmetic pen. The machine chooser's "checking" presence ring
/// (T711) is drawn with it, so a row seeded from the device cache is visibly
/// unsettled by SHAPE rather than by color alone.
pub const PS_DOT: i32 = 2;
/// A pen with a caller-given dash pattern: the pane sidebar's empty tray is
/// Mac's dashed well, 4 on / 3 off (T2276), which neither PS_DOT nor PS_DASH
/// draws. A cosmetic user-style pen must be 1 pixel wide.
pub const LOGBRUSH = extern struct { lbStyle: u32, lbColor: u32, lbHatch: usize };
pub const BS_SOLID: u32 = 0;
pub const PS_COSMETIC: u32 = 0;
pub const PS_USERSTYLE: u32 = 7;
pub extern "gdi32" fn ExtCreatePen(iPenStyle: u32, cWidth: u32, plbrush: *const LOGBRUSH, cStyle: u32, pstyle: ?[*]const u32) callconv(.winapi) ?*anyopaque;
pub extern "gdi32" fn MoveToEx(hdc: HDC, x: i32, y: i32, lppt: ?*anyopaque) callconv(.winapi) i32;
pub extern "gdi32" fn LineTo(hdc: HDC, x: i32, y: i32) callconv(.winapi) i32;

// Hero-mode carousel painting (T59a): stretch/alpha blits, rounded-rect
// clipping and borders.
pub extern "gdi32" fn StretchBlt(hdcDest: HDC, xDest: i32, yDest: i32, wDest: i32, hDest: i32, hdcSrc: HDC, xSrc: i32, ySrc: i32, wSrc: i32, hSrc: i32, rop: u32) callconv(.winapi) i32;
pub extern "gdi32" fn SetStretchBltMode(hdc: HDC, mode: i32) callconv(.winapi) i32;
pub extern "gdi32" fn SetBrushOrgEx(hdc: HDC, x: i32, y: i32, lppt: ?*anyopaque) callconv(.winapi) i32;
pub const HALFTONE: i32 = 4;
// BLENDFUNCTION is defined below (UpdateLayeredWindow section).
pub extern "msimg32" fn AlphaBlend(hdcDest: HDC, xoriginDest: i32, yoriginDest: i32, wDest: i32, hDest: i32, hdcSrc: HDC, xoriginSrc: i32, yoriginSrc: i32, wSrc: i32, hSrc: i32, ftn: BLENDFUNCTION) callconv(.winapi) i32;
pub extern "gdi32" fn CreateRoundRectRgn(x1: i32, y1: i32, x2: i32, y2: i32, w: i32, h: i32) callconv(.winapi) ?*anyopaque;
pub extern "gdi32" fn CreateRectRgn(x1: i32, y1: i32, x2: i32, y2: i32) callconv(.winapi) ?*anyopaque;
/// Move a region by `x`,`y` - a pane's dim wash covering only the part of
/// the pane in view takes the card shape shifted to its own origin (T2227).
pub extern "gdi32" fn OffsetRgn(hrgn: *anyopaque, x: i32, y: i32) callconv(.winapi) i32;
/// A region's bounding box; 0 (`ERROR`) when it is not a region. A strip
/// face in the composition tree takes its card's region as a clip (T2777).
pub extern "gdi32" fn GetRgnBox(hrgn: *anyopaque, rect: *RECT) callconv(.winapi) i32;
/// The header `GetRegionData` writes ahead of a region's rectangles
/// (`nCount` RECTs, y-x banded). A strip face bakes its card's region into
/// its own pixels from them (T2942).
pub const RGNDATAHEADER = extern struct {
    dwSize: u32 = @sizeOf(RGNDATAHEADER),
    iType: u32 = 1, // RDH_RECTANGLES
    nCount: u32 = 0,
    nRgnSize: u32 = 0,
    rcBound: RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
};
/// A region's header and rectangles into `data` (`size` bytes); with a null
/// `data`, the bytes it needs. 0 on failure.
pub extern "gdi32" fn GetRegionData(hrgn: *anyopaque, size: u32, data: ?*anyopaque) callconv(.winapi) u32;
/// `dst = src1 <mode> src2`; `dst` must already exist (any region). Returns
/// the result's complexity, or `ERROR` (0). The pane sidebar's open card is
/// the rail column OR its rounded card (T1842).
pub extern "gdi32" fn CombineRgn(dst: *anyopaque, src1: *anyopaque, src2: *anyopaque, mode: i32) callconv(.winapi) i32;
pub const RGN_OR: i32 = 2;
pub const RGN_AND: i32 = 1;
/// Reset an existing region to a rectangle - a dim wash over an uncut pane
/// starts from the pane's whole rect below its banner band (T2308).
/// Whether a point lies in a region - a unit test reads a dim wash's cut
/// corners (T2308).
pub extern "gdi32" fn PtInRegion(hrgn: *anyopaque, x: i32, y: i32) callconv(.winapi) i32;
pub extern "gdi32" fn SetRectRgn(hrgn: *anyopaque, left: i32, top: i32, right: i32, bottom: i32) callconv(.winapi) i32;
/// The window under a SCREEN point, honoring window regions - the pane
/// sidebar asks whether the pointer is still on its card (T1842).
pub extern "user32" fn WindowFromPoint(pt: POINT) callconv(.winapi) ?HWND;
/// Clip a WINDOW to a region (the viewer TOC card's rounded corners in its
/// floating overlay mode, T160). The system takes ownership of the region on
/// success — the caller must NOT delete it afterwards.
pub extern "user32" fn SetWindowRgn(hwnd: HWND, hrgn: ?*anyopaque, redraw: i32) callconv(.winapi) i32;
/// Copy a window's region into `hrgn` (which the caller owns). Returns
/// `ERROR` (0) when the window has no region.
pub extern "user32" fn GetWindowRgn(hwnd: HWND, hrgn: ?*anyopaque) callconv(.winapi) i32;
/// Fill a region directly. Preferred over SelectClipRgn+FillRect when
/// painting inside code that already holds a clip (the tab loop holds the
/// chiclet clip): this leaves the current clip untouched, where clearing it
/// with `SelectClipRgn(dc, null)` would silently un-clip everything drawn
/// after.
pub extern "gdi32" fn FillRgn(hdc: HDC, hrgn: *anyopaque, hbr: *anyopaque) callconv(.winapi) i32;
pub extern "gdi32" fn SelectClipRgn(hdc: HDC, hrgn: ?*anyopaque) callconv(.winapi) i32;
/// Combine a region into the DC's clip (`RGN_AND` narrows it), leaving the
/// clip the caller already holds in force - Settings' live preview rounds
/// its corners inside the list's scroll clip (T2683).
/// The font's glyph ids for `lpstr`; with `GGI_MARK_NONEXISTING_GLYPHS` a
/// character the font lacks reads 0xFFFF - Settings' preview draws such a
/// run (the prompt's U+276F under Consolas) in a symbol face (T2683).
pub extern "gdi32" fn GetGlyphIndicesW(hdc: HDC, lpstr: [*]const u16, c: i32, pgi: [*]u16, fl: u32) callconv(.winapi) u32;
pub const GGI_MARK_NONEXISTING_GLYPHS: u32 = 0x0001;
/// A selected font's metrics - the preview lines a symbol run up on the
/// terminal face's baseline by the two ascents (T2683).
pub const TEXTMETRICW = extern struct {
    tmHeight: i32,
    tmAscent: i32,
    tmDescent: i32,
    tmInternalLeading: i32,
    tmExternalLeading: i32,
    tmAveCharWidth: i32,
    tmMaxCharWidth: i32,
    tmWeight: i32,
    tmOverhang: i32,
    tmDigitizedAspectX: i32,
    tmDigitizedAspectY: i32,
    tmFirstChar: u16,
    tmLastChar: u16,
    tmDefaultChar: u16,
    tmBreakChar: u16,
    tmItalic: u8,
    tmUnderlined: u8,
    tmStruckOut: u8,
    tmPitchAndFamily: u8,
    tmCharSet: u8,
};
pub extern "gdi32" fn GetTextMetricsW(hdc: HDC, lptm: *TEXTMETRICW) callconv(.winapi) i32;
/// `GetGlyphOutlineW`'s 16.16 fixed-point transform and the metrics it
/// returns for `GGO_METRICS` (T4378: a capital's ink top above the baseline).
pub const FIXED = extern struct { fract: u16, value: i16 };
pub const MAT2 = extern struct { eM11: FIXED, eM12: FIXED, eM21: FIXED, eM22: FIXED };
pub const GLYPHMETRICS = extern struct {
    gmBlackBoxX: u32,
    gmBlackBoxY: u32,
    gmptGlyphOrigin: POINT,
    gmCellIncX: i16,
    gmCellIncY: i16,
};
pub const GGO_METRICS: u32 = 0;
pub const GDI_ERROR: u32 = 0xFFFFFFFF;
pub extern "gdi32" fn GetGlyphOutlineW(hdc: HDC, uChar: u32, fuFormat: u32, lpgm: *GLYPHMETRICS, cjBuffer: u32, pvBuffer: ?*anyopaque, lpmat2: *const MAT2) callconv(.winapi) u32;
pub extern "gdi32" fn ExtSelectClipRgn(hdc: HDC, hrgn: ?*anyopaque, mode: i32) callconv(.winapi) i32;
/// 1 with the DC's application clip region copied into `hrgn` (device
/// pixels), 0 when it has none, -1 on error.
pub extern "gdi32" fn GetClipRgn(hdc: HDC, hrgn: *anyopaque) callconv(.winapi) i32;
/// Intersect the DC's clip with a rect. Preferred over `SelectClipRgn(dc, null)`
/// to restore, which un-clips everything rather than what the caller added —
/// `SaveDC`/`RestoreDC` around this pair is what puts the previous clip back.
pub extern "gdi32" fn IntersectClipRect(hdc: HDC, left: i32, top: i32, right: i32, bottom: i32) callconv(.winapi) i32;
pub extern "gdi32" fn ExcludeClipRect(hdc: HDC, left: i32, top: i32, right: i32, bottom: i32) callconv(.winapi) i32;
pub extern "gdi32" fn SaveDC(hdc: HDC) callconv(.winapi) i32;
pub extern "gdi32" fn RestoreDC(hdc: HDC, state: i32) callconv(.winapi) i32;
pub extern "gdi32" fn RoundRect(hdc: HDC, left: i32, top: i32, right: i32, bottom: i32, width: i32, height: i32) callconv(.winapi) i32;
pub const NULL_BRUSH: i32 = 5;

/// The system's own focus indicator: an XOR'd dotted outline, so it reads on
/// whatever it lands on. Used by the chooser's owner-drawn account link, which
/// has no border of its own to thicken (T311) — the design system requires focus
/// to be visible and never carried by color alone.
pub extern "user32" fn DrawFocusRect(hdc: HDC, lprc: *const RECT) callconv(.winapi) i32;

// Machine-chooser owner-drawn rows (T172): status dot + machine glyph.
pub extern "gdi32" fn Ellipse(hdc: HDC, left: i32, top: i32, right: i32, bottom: i32) callconv(.winapi) i32;
pub extern "gdi32" fn Rectangle(hdc: HDC, left: i32, top: i32, right: i32, bottom: i32) callconv(.winapi) i32;

// Hero-mode animations (T59b): honor the OS "animate controls and elements
// inside windows" accessibility setting.
pub extern "user32" fn SystemParametersInfoW(uiAction: u32, uiParam: u32, pvParam: ?*anyopaque, fWinIni: u32) callconv(.winapi) i32;
pub const SPI_GETCLIENTAREAANIMATION: u32 = 0x1042;

// Window-placement memory (T85): primary-monitor work area + the restored
// (normal) rect of a maximized window.
pub const SPI_GETWORKAREA: u32 = 0x0030;

pub const WINDOWPLACEMENT = extern struct {
    length: u32,
    flags: u32,
    showCmd: u32,
    ptMinPosition: POINT,
    ptMaxPosition: POINT,
    rcNormalPosition: RECT,
};

pub extern "user32" fn GetWindowPlacement(
    hWnd: HWND,
    lpwndpl: *WINDOWPLACEMENT,
) callconv(.winapi) i32;

/// The only call that sets a window's normal rect and its show state TOGETHER
/// (T748). `SetWindowPos` moves a maximized window without clearing
/// `WS_MAXIMIZE`, which leaves a window Windows still calls maximized sitting at
/// a normal window's size — see `applyRestoreFrame`.
pub extern "user32" fn SetWindowPlacement(
    hWnd: HWND,
    lpwndpl: *const WINDOWPLACEMENT,
) callconv(.winapi) i32;

/// `WINDOWPLACEMENT.showCmd` spellings. `SW_SHOWMAXIMIZED` is the same value as
/// `SW_MAXIMIZE`; both are here because the placement struct documents itself in
/// the `SW_SHOW*` vocabulary.
pub const SW_SHOWNORMAL: u32 = 1;
pub const SW_SHOWMAXIMIZED: u32 = 3;

pub extern "user32" fn BeginPaint(hwnd: HWND, lpPaint: *PAINTSTRUCT) callconv(.winapi) ?HDC;
pub extern "user32" fn EndPaint(hwnd: HWND, lpPaint: *const PAINTSTRUCT) callconv(.winapi) i32;

pub const PAINTSTRUCT = extern struct {
    hdc: HDC,
    fErase: i32,
    rcPaint: RECT,
    fRestore: i32,
    fIncUpdate: i32,
    rgbReserved: [32]u8,
};

pub const SRCCOPY: u32 = 0x00CC0020;
/// OR'd into a `BitBlt` rop to include LAYERED windows in the result. Without
/// it a screen grab silently omits every layered popup — which here is the
/// scrollbars, the dim overlays and the banner cards, i.e. most of Ghoztty's
/// own chrome (T647).
pub const CAPTUREBLT: u32 = 0x40000000;
pub const TRANSPARENT: i32 = 1;
pub const DT_LEFT: u32 = 0;
pub const DT_CENTER: u32 = 1;
pub const DT_RIGHT: u32 = 2;
pub const DT_VCENTER: u32 = 4;
pub const DT_WORDBREAK: u32 = 0x10;
pub const DT_SINGLELINE: u32 = 32;
pub const DT_CALCRECT: u32 = 0x400;
pub const DT_END_ELLIPSIS: u32 = 0x8000;
/// Ellipsize a PATH in the middle, keeping the leaf filename visible — the
/// Path column's `.truncationMode(.head)` on the Mac.
pub const DT_PATH_ELLIPSIS: u32 = 0x4000;
pub const DT_NOPREFIX: u32 = 0x800;
/// Draw past the rect instead of clipping to it. The chooser's CPU meter uses
/// it so a four-digit reading (ten fully busy cores in one session) runs into
/// the slack beside its fixed slot rather than being cut mid-glyph — the slot is
/// sized for the readings that happen, not for the theoretical maximum (T462).
pub const DT_NOCLIP: u32 = 0x100;

// STATIC control styles.
pub const SS_NOPREFIX: u32 = 0x80;

pub extern "gdi32" fn ChoosePixelFormat(
    hdc: HDC,
    ppfd: *const PIXELFORMATDESCRIPTOR,
) callconv(.winapi) i32;

pub extern "gdi32" fn SetPixelFormat(
    hdc: HDC,
    format: i32,
    ppfd: *const PIXELFORMATDESCRIPTOR,
) callconv(.winapi) i32;

pub extern "gdi32" fn SwapBuffers(
    hdc: HDC,
) callconv(.winapi) i32;

// The WGL entry points are deliberately NOT declared here (T1251). They are
// resolved at run time from whichever OpenGL implementation `gl_loader` chose,
// so that a display driver below the renderer's version floor - which is what
// a Remote Desktop session hands us - has a second implementation to try.
// Declaring them `extern "opengl32"` would also put an unavoidable import in
// the exe, and since `opengl32.dll` is not a KnownDLL, a copy laid down beside
// `ghoztty.exe` would then be loaded ahead of System32's on EVERY launch.
// Call `renderer.gl_loader.active()` instead.

// -----------------------------------------------------------------------
// TrackMouseEvent API (for WM_MOUSELEAVE tracking)
// -----------------------------------------------------------------------

pub const WM_MOUSELEAVE: u32 = 0x02A3;

pub const TRACKMOUSEEVENT = extern struct {
    cbSize: u32,
    dwFlags: u32,
    hwndTrack: HWND,
    dwHoverTime: u32,
};

pub const TME_LEAVE: u32 = 0x00000002;

pub extern "user32" fn TrackMouseEvent(
    lpEventTrack: *TRACKMOUSEEVENT,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Pointer input (touch and pen), forwarded to a composition-hosted web
// view's `SendPointerInput` (T4079).
// -----------------------------------------------------------------------

pub const WM_POINTERUPDATE: u32 = 0x0245;
pub const WM_POINTERDOWN: u32 = 0x0246;
pub const WM_POINTERUP: u32 = 0x0247;
pub const WM_POINTERENTER: u32 = 0x0249;
pub const WM_POINTERLEAVE: u32 = 0x024A;

pub const PT_TOUCH: u32 = 2;
pub const PT_PEN: u32 = 3;
pub const POINTER_FLAG_INCONTACT: u32 = 0x0000_0004;

pub const POINTER_INFO = extern struct {
    pointerType: u32,
    pointerId: u32,
    frameId: u32,
    pointerFlags: u32,
    sourceDevice: ?*anyopaque,
    hwndTarget: ?HWND,
    ptPixelLocation: POINT,
    ptHimetricLocation: POINT,
    ptPixelLocationRaw: POINT,
    ptHimetricLocationRaw: POINT,
    dwTime: u32,
    historyCount: u32,
    InputData: i32,
    dwKeyStates: u32,
    PerformanceCount: u64,
    ButtonChangeType: i32,
};

pub const POINTER_TOUCH_INFO = extern struct {
    pointerInfo: POINTER_INFO,
    touchFlags: u32,
    touchMask: u32,
    rcContact: RECT,
    rcContactRaw: RECT,
    orientation: u32,
    pressure: u32,
};

pub const POINTER_PEN_INFO = extern struct {
    pointerInfo: POINTER_INFO,
    penFlags: u32,
    penMask: u32,
    pressure: u32,
    rotation: u32,
    tiltX: i32,
    tiltY: i32,
};

// The x64 layouts winuser.h gives (a wrong field silently shifts every
// later one the page reads).
comptime {
    if (@sizeOf(usize) == 8) {
        std.debug.assert(@sizeOf(POINTER_INFO) == 96);
        std.debug.assert(@offsetOf(POINTER_INFO, "ptPixelLocation") == 32);
        std.debug.assert(@offsetOf(POINTER_INFO, "PerformanceCount") == 80);
        std.debug.assert(@sizeOf(POINTER_TOUCH_INFO) == 144);
        std.debug.assert(@sizeOf(POINTER_PEN_INFO) == 120);
    }
}

pub extern "user32" fn GetPointerType(pointerId: u32, pointerType: *u32) callconv(.winapi) i32;
pub extern "user32" fn GetPointerInfo(pointerId: u32, info: *POINTER_INFO) callconv(.winapi) i32;
pub extern "user32" fn GetPointerTouchInfo(pointerId: u32, info: *POINTER_TOUCH_INFO) callconv(.winapi) i32;
pub extern "user32" fn GetPointerPenInfo(pointerId: u32, info: *POINTER_PEN_INFO) callconv(.winapi) i32;
pub extern "user32" fn GetPointerDeviceRects(device: ?*anyopaque, pointerDeviceRect: *RECT, displayRect: *RECT) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// OLE drag and drop: the composition-hosted viewer's drop target (T4079).
// -----------------------------------------------------------------------

pub extern "ole32" fn OleInitialize(pvReserved: ?*anyopaque) callconv(.winapi) std.os.windows.HRESULT;
pub extern "ole32" fn RegisterDragDrop(hwnd: HWND, target: *anyopaque) callconv(.winapi) std.os.windows.HRESULT;
pub extern "ole32" fn RevokeDragDrop(hwnd: HWND) callconv(.winapi) std.os.windows.HRESULT;

pub const DROPEFFECT_NONE: u32 = 0;

// -----------------------------------------------------------------------
// Tooltip control (comctl32) — the tab-strip cwd tooltip (T447). Track
// mode (TTF_TRACK): the app decides when and where the tip shows, which
// matches the strip's existing hover tracking; the control itself stays
// native-drawn so it inherits the system's own tooltip styling.
//
// A tooltip is NOT one of the overlays `healOverlayZOrder` defends (T721):
// the OS owns its placement and its z-order, and it is torn down on its own
// timer rather than living as long as the pane it decorates. Nothing to heal
// — see `overlay_zorder.zig`'s module doc for the whole popup verdict.
// -----------------------------------------------------------------------

pub const TOOLTIPS_CLASS = std.unicode.utf8ToUtf16LeStringLiteral("tooltips_class32");

pub const TTS_ALWAYSTIP: u32 = 0x01;
pub const TTS_NOPREFIX: u32 = 0x02;

/// `uId` is the tool's own HWND rather than an id in the owner's tool space,
/// and `rect` is ignored: the tool is that whole window. The machine chooser's
/// action buttons (T1633).
pub const TTF_IDISHWND: u32 = 0x0001;
/// The tool's owner window is SUBCLASSED so comctl32 relays its own mouse
/// messages — the viewer nav bar's feedback tooltip (T633), which wants the
/// system's delay and placement rather than a hand-driven one.
///
/// 0x0010, commctrl.h's value. Until T1744 this said 0x0001, which is
/// `TTF_IDISHWND`: every "subclass" tool was really a window tool keyed on a
/// small integer no window has, nothing was subclassed, and the viewer's
/// nav-bar and composer tips were registered, counted and never shown.
/// `tooltip_flags.zig` holds the value to the header AND proves a tool
/// registered with it is actually relayed.
pub const TTF_SUBCLASS: u32 = 0x0010;
pub const TTF_TRACK: u32 = 0x0020;
pub const TTF_ABSOLUTE: u32 = 0x0080;

/// Enable/disable a whole tooltip control. The key-state pill's explainer
/// (T576) switches it off with the pill, so a tip that was up when the key
/// table went away cannot outlive the card it points at.
pub const TTM_ACTIVATE: u32 = WM_USER + 1;
pub const TTM_TRACKACTIVATE: u32 = WM_USER + 17;
pub const TTM_TRACKPOSITION: u32 = WM_USER + 18;
/// Without a max width a tooltip renders on ONE line and `\n` in its text is
/// ignored — setting it is what turns newlines into line breaks (the T556
/// two-line title+cwd tip).
pub const TTM_SETMAXTIPWIDTH: u32 = WM_USER + 24;
/// A bold heading line above the tip text, optionally with a standard icon.
/// The Windows shell's own "what is this" tooltips carry one, and it is what
/// carries Mac's popover TITLE across (T576).
pub const TTM_SETTITLEW: u32 = WM_USER + 33;
/// No icon beside the title — the pill already shows the keyboard glyph.
pub const TTI_NONE: usize = 0;
pub const TTM_ADDTOOLW: u32 = WM_USER + 50;
pub const TTM_DELTOOLW: u32 = WM_USER + 51;
pub const TTM_NEWTOOLRECTW: u32 = WM_USER + 52;
pub const TTM_UPDATETIPTEXTW: u32 = WM_USER + 57;

pub const TOOLINFOW = extern struct {
    cbSize: u32,
    uFlags: u32,
    hwnd: ?HWND,
    uId: usize,
    rect: RECT,
    hinst: ?HINSTANCE,
    lpszText: ?[*:0]u16,
    lParam: isize,
    lpReserved: ?*anyopaque,
};

pub const INITCOMMONCONTROLSEX = extern struct {
    dwSize: u32,
    dwICC: u32,
};

/// Tab AND tooltip control classes (they share one ICC bit).
pub const ICC_TAB_CLASSES: u32 = 0x00000008;

/// The `SysLink` hyperlink control class (T714) — the About box's links.
pub const ICC_LINK_CLASS: u32 = 0x00008000;

/// The `SysLink` window class: static text with `<a>…</a>` runs that draw as
/// links, take the hand cursor, and are reachable by Tab and Enter. The
/// Windows-native counterpart to Mac's SwiftUI `Link`.
pub const WC_LINK = std.unicode.utf8ToUtf16LeStringLiteral("SysLink");

// -----------------------------------------------------------------------
// WM_NOTIFY plumbing (common controls)
// -----------------------------------------------------------------------

pub const NMHDR = extern struct {
    hwndFrom: ?HWND,
    idFrom: usize,
    code: u32,
};

/// The leading fields of `NMLINK` — `NMHDR` followed by the `LITEM` that
/// names which anchor was hit. Deliberately PARTIAL: the real `LITEM` trails
/// a 48-character id and a 2084-character URL, and this app addresses its
/// links by `iLink` (an index into the slice it built the markup from) rather
/// than by reading a URL back out of the control. Read-only, and never
/// allocated by us, so the missing tail cannot be touched.
pub const NMLINK_HEAD = extern struct {
    hdr: NMHDR,
    mask: u32,
    iLink: i32,
    state: u32,
    stateMask: u32,
};

/// `NM_CLICK` / `NM_RETURN` — a SysLink anchor activated by mouse or keyboard.
/// Both are negative `NM_FIRST` offsets, which arrive as large unsigned values
/// in `NMHDR.code`.
pub const NM_CLICK: u32 = @bitCast(@as(i32, -2));
pub const NM_RETURN: u32 = @bitCast(@as(i32, -4));
pub const NM_CUSTOMDRAW: u32 = @bitCast(@as(i32, -12));

/// The leading fields of `NMCUSTOMDRAW`. Enough to answer "which draw stage
/// is this?" and to reach the DC whose text color we override.
pub const NMCUSTOMDRAW_HEAD = extern struct {
    hdr: NMHDR,
    dwDrawStage: u32,
    hdc: HDC,
    rc: RECT,
    dwItemSpec: usize,
    uItemState: u32,
    lItemlParam: isize,
};

pub const CDDS_PREPAINT: u32 = 0x00000001;
pub const CDDS_ITEM: u32 = 0x00010000;
pub const CDDS_ITEMPREPAINT: u32 = CDDS_ITEM | CDDS_PREPAINT;
pub const CDRF_DODEFAULT: isize = 0x00000000;
pub const CDRF_NEWFONT: isize = 0x00000002;
pub const CDRF_NOTIFYITEMDRAW: isize = 0x00000020;

pub extern "comctl32" fn InitCommonControlsEx(
    picce: *const INITCOMMONCONTROLSEX,
) callconv(.winapi) BOOL;

/// The user's double-click interval — also the system's conventional
/// tooltip initial-show delay.
pub extern "user32" fn GetDoubleClickTime() callconv(.winapi) u32;

// -----------------------------------------------------------------------
// Popup menu API
// -----------------------------------------------------------------------

pub const MF_STRING: u32 = 0x00000000;
pub const MF_SEPARATOR: u32 = 0x00000800;
pub const MF_GRAYED: u32 = 0x00000001;
pub const MF_CHECKED: u32 = 0x00000008;
pub const MF_POPUP: u32 = 0x00000010;

pub const MIIM_BITMAP: u32 = 0x00000080;

pub const MENUITEMINFOW = extern struct {
    cbSize: u32 = @sizeOf(MENUITEMINFOW),
    fMask: u32 = 0,
    fType: u32 = 0,
    fState: u32 = 0,
    wID: u32 = 0,
    hSubMenu: ?HMENU = null,
    hbmpChecked: ?HANDLE = null,
    hbmpUnchecked: ?HANDLE = null,
    dwItemData: usize = 0,
    dwTypeData: ?[*:0]u16 = null,
    cch: u32 = 0,
    hbmpItem: ?HANDLE = null,
};

pub extern "user32" fn SetMenuItemInfoW(
    hmenu: HMENU,
    item: u32,
    fByPosition: i32,
    lpmii: *const MENUITEMINFOW,
) callconv(.winapi) i32;

pub const TPM_LEFTALIGN: u32 = 0x0000;
pub const TPM_TOPALIGN: u32 = 0x0000;
pub const TPM_RETURNCMD: u32 = 0x0100;
/// Items track the right button too (a menu opened by a right-click).
pub const TPM_RIGHTBUTTON: u32 = 0x0002;

pub extern "user32" fn CreatePopupMenu() callconv(.winapi) ?HMENU;

pub extern "user32" fn AppendMenuW(
    hMenu: HMENU,
    uFlags: u32,
    uIDNewItem: usize,
    lpNewItem: ?[*:0]const u16,
) callconv(.winapi) i32;

pub extern "user32" fn TrackPopupMenuEx(
    hMenu: HMENU,
    uFlags: u32,
    x: i32,
    y: i32,
    hwnd: HWND,
    lptpm: ?*const anyopaque,
) callconv(.winapi) i32;

pub extern "user32" fn DestroyMenu(
    hMenu: HMENU,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Global hotkey API
// -----------------------------------------------------------------------

pub const WM_HOTKEY: u32 = 0x0312;

pub const MOD_ALT: u32 = 0x0001;
pub const MOD_CONTROL: u32 = 0x0002;
pub const MOD_SHIFT: u32 = 0x0004;
pub const MOD_WIN: u32 = 0x0008;
pub const MOD_NOREPEAT: u32 = 0x4000;

pub extern "user32" fn RegisterHotKey(
    hWnd: ?HWND,
    id: i32,
    fsModifiers: u32,
    vk: u32,
) callconv(.winapi) i32;

pub extern "user32" fn UnregisterHotKey(
    hWnd: ?HWND,
    id: i32,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Monitor API (additional)
// -----------------------------------------------------------------------

pub const MONITOR_DEFAULTTOPRIMARY: u32 = 0x00000001;

pub extern "user32" fn MonitorFromPoint(
    pt: POINT,
    dwFlags: u32,
) callconv(.winapi) ?HMONITOR;

pub extern "user32" fn MonitorFromRect(
    lprc: *const RECT,
    dwFlags: u32,
) callconv(.winapi) ?HMONITOR;

// -----------------------------------------------------------------------
// Performance counter API
// -----------------------------------------------------------------------

pub extern "kernel32" fn QueryPerformanceCounter(
    lpPerformanceCount: *i64,
) callconv(.winapi) i32;

pub extern "kernel32" fn QueryPerformanceFrequency(
    lpFrequency: *i64,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Thread input and foreground focus API
// -----------------------------------------------------------------------

pub const WM_ACTIVATE: u32 = 0x0006;
pub const WA_INACTIVE: u16 = 0;

pub extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
pub extern "kernel32" fn GetCurrentThread() callconv(.winapi) HANDLE;
/// CPU cycles the thread has run (T2712): counts only while it is scheduled,
/// so a wall-clock lap's starvation drops out of it.
pub extern "kernel32" fn QueryThreadCycleTime(thread: HANDLE, cycles: *u64) callconv(.winapi) i32;

pub extern "user32" fn GetForegroundWindow() callconv(.winapi) ?HWND;

/// The session's last-input tick (a `GetTickCount` value). The only view this
/// process has of input delivered to ANOTHER process's windows — WebView2's
/// child windows belong to the browser process (T1423).
pub const LASTINPUTINFO = extern struct {
    cbSize: u32 = @sizeOf(LASTINPUTINFO),
    dwTime: u32 = 0,
};
pub extern "user32" fn GetLastInputInfo(plii: *LASTINPUTINFO) callconv(.winapi) i32;
pub extern "kernel32" fn GetTickCount() callconv(.winapi) u32;

/// Whether the user can be interrupted right now (T1934): a fullscreen app, a
/// Direct3D game or presentation mode answers BUSY / D3D / PRESENTATION.
pub const QUNS_BUSY: i32 = 2;
pub const QUNS_RUNNING_D3D_FULL_SCREEN: i32 = 3;
pub const QUNS_PRESENTATION_MODE: i32 = 4;
pub extern "shell32" fn SHQueryUserNotificationState(pquns: *i32) callconv(.winapi) i32;

// Desktop objects. Only used to answer "am I on the INPUT desktop?" — a
// process on a background desktop (CreateDesktopW, as the T211 acceptance
// harness does) has no foreground window at all, so foreground-based guards
// have to know not to apply there.
pub const HDESK = HANDLE;
pub const UOI_NAME: i32 = 2;
pub const DESKTOP_READOBJECTS: u32 = 0x0001;

const window_active = @import("window_active.zig");

pub extern "user32" fn GetThreadDesktop(dwThreadId: u32) callconv(.winapi) ?HDESK;

pub extern "user32" fn OpenInputDesktop(
    dwFlags: u32,
    fInherit: i32,
    dwDesiredAccess: u32,
) callconv(.winapi) ?HDESK;

pub extern "user32" fn CloseDesktop(hDesktop: HDESK) callconv(.winapi) i32;

pub extern "user32" fn GetUserObjectInformationW(
    hObj: HDESK,
    nIndex: i32,
    pvInfo: ?*anyopaque,
    nLength: u32,
    lpnLengthNeeded: ?*u32,
) callconv(.winapi) i32;

/// Whether this process's GUI thread runs on the INPUT desktop (the one the
/// user sees). The thread's desktop is fixed, but the input desktop switches
/// (lock screen, UAC, RDP), so the answer is held for a second rather than
/// for the app's life (T3274; the rule and its tests are
/// `window_active.InputDesktopCache`). Failure to determine it is reported as
/// `true`, so the interactive path keeps its exact behavior when the query is
/// denied. GUI thread only, like every caller of `activation()`.
var on_input_desktop_cache: window_active.InputDesktopCache = .{};

pub fn onInputDesktop() bool {
    const now = GetTickCount64();
    if (on_input_desktop_cache.get(now)) |v| return v;
    const v = queryOnInputDesktop();
    on_input_desktop_cache.store(v, now);
    return v;
}

/// The input desktop may just have switched (`WM_WTSSESSION_CHANGE`): the
/// next `onInputDesktop()` asks the OS again instead of waiting out the hold.
pub fn invalidateInputDesktop() void {
    on_input_desktop_cache.invalidate();
}

fn queryOnInputDesktop() bool {
    const mine = GetThreadDesktop(GetCurrentThreadId()) orelse return true;
    const input_desk = OpenInputDesktop(0, 0, DESKTOP_READOBJECTS) orelse return true;
    defer _ = CloseDesktop(input_desk);

    // Handles differ even for the same desktop object, so compare names.
    var mine_name: [256]u16 = undefined;
    var input_name: [256]u16 = undefined;
    var mine_len: u32 = 0;
    var input_len: u32 = 0;
    if (GetUserObjectInformationW(
        mine,
        UOI_NAME,
        &mine_name,
        @sizeOf(@TypeOf(mine_name)),
        &mine_len,
    ) == 0) return true;
    if (GetUserObjectInformationW(
        input_desk,
        UOI_NAME,
        &input_name,
        @sizeOf(@TypeOf(input_name)),
        &input_len,
    ) == 0) return true;
    if (mine_len != input_len) return false;
    const n = mine_len / @sizeOf(u16);
    return std.mem.eql(u16, mine_name[0..n], input_name[0..n]);
}

/// Read activation for `window_active`'s two decisions (T215): the one place
/// the GUI thread calls the OS about "which of our windows is active". Call
/// it on the GUI thread — `GetActiveWindow` answers for the CALLING thread's
/// message queue, which is the property that makes it survive off the input
/// desktop, and equally the reason it is meaningless from any other thread.
pub fn activation() window_active.Activation {
    return .{
        .on_input_desktop = onInputDesktop(),
        .foreground = @intFromPtr(GetForegroundWindow()),
        .active = @intFromPtr(GetActiveWindow()),
    };
}

/// True when `hwnd` is the window activation currently sits on. The whole
/// rule — and why it is not simply `GetForegroundWindow() == hwnd` — is in
/// `window_active.zig`.
pub fn windowIsActive(hwnd: ?HWND) bool {
    return window_active.isActive(activation(), @intFromPtr(hwnd));
}

pub const GA_ROOT: u32 = 2;

pub extern "user32" fn GetAncestor(
    hwnd: HWND,
    gaFlags: u32,
) callconv(.winapi) ?HWND;

/// Every top-level window on the calling thread's desktop, in FRONT-TO-BACK
/// z-order. The callback returns 0 to stop the walk and non-zero to continue.
///
/// The z-order guarantee is the whole reason the window picker (T670) uses this
/// rather than `WindowFromPoint`: the picker has to skip its own full-desktop
/// overlay, which is the topmost window at every point, and `WindowFromPoint`
/// has no way to be told to ignore a window.
pub extern "user32" fn EnumWindows(
    lpEnumFunc: *const fn (hwnd: HWND, lparam: isize) callconv(.winapi) i32,
    lparam: isize,
) callconv(.winapi) i32;

/// Every descendant of `hWndParent`, depth-first (T4005: the capture-hover
/// probe finds the terminal panes inside the window it photographs).
pub extern "user32" fn EnumChildWindows(
    hWndParent: ?HWND,
    lpEnumFunc: *const fn (hwnd: HWND, lparam: isize) callconv(.winapi) i32,
    lparam: isize,
) callconv(.winapi) i32;

pub extern "user32" fn GetWindowThreadProcessId(
    hWnd: HWND,
    lpdwProcessId: ?*u32,
) callconv(.winapi) u32;

pub extern "user32" fn AttachThreadInput(
    idAttach: u32,
    idAttachTo: u32,
    fAttach: i32,
) callconv(.winapi) i32;

pub extern "user32" fn SetForegroundWindow(
    hWnd: HWND,
) callconv(.winapi) i32;

/// Activate a window within its own thread's input queue (T1820). It never
/// takes the foreground from another app: in a background queue it changes
/// only which of OUR windows is the active one, without raising it.
pub extern "user32" fn SetActiveWindow(hWnd: ?HWND) callconv(.winapi) ?HWND;

// -----------------------------------------------------------------------
// Window positioning constants (additional)
// -----------------------------------------------------------------------

pub const HWND_TOPMOST: ?HWND = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
pub const HWND_NOTOPMOST: ?HWND = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
pub const SWP_NOACTIVATE: u32 = 0x0010;
pub const SWP_SHOWWINDOW: u32 = 0x0040;
/// Suppress the bit-block copy of the client area's old contents into the
/// new position. Correct whenever the whole surface is about to be
/// repainted anyway: the copy is what smears a stale image across a resize.
pub const SWP_NOCOPYBITS: u32 = 0x0100;
pub const SWP_NOREDRAW: u32 = 0x0008;
pub const SWP_HIDEWINDOW: u32 = 0x0080;
pub const SWP_NOOWNERZORDER: u32 = 0x0200;
pub const SWP_NOSENDCHANGING: u32 = 0x0400;
pub const WS_EX_TOPMOST: u32 = 0x00000008;
pub const SW_SHOWNOACTIVATE: i32 = 4;

// GetWindow relationships (z-order and ownership walks).
pub const GW_HWNDFIRST: u32 = 0;
pub const GW_HWNDNEXT: u32 = 2;
pub const GW_HWNDPREV: u32 = 3;
pub const GW_OWNER: u32 = 4;
pub const GW_CHILD: u32 = 5;

/// Re-parent a child window onto a different parent, keeping the window and
/// everything it owns alive (T1538: a pane moving between top-level windows).
///
/// Returns the PREVIOUS parent, or null on failure. Note that Windows clears
/// the child's position relative to the new parent's client area, so every
/// caller must re-run its layout afterwards — which is the same thing a split
/// mutation does anyway.
pub extern "user32" fn SetParent(
    hWndChild: HWND,
    hWndNewParent: ?HWND,
) callconv(.winapi) ?HWND;

pub extern "user32" fn GetWindow(
    hWnd: HWND,
    uCmd: u32,
) callconv(.winapi) ?HWND;

const overlay_zorder = @import("overlay_zorder.zig");
const chrome_fanout = @import("chrome_fanout.zig");

comptime {
    // The policy module duplicates this bit so it can be pure.
    std.debug.assert(WS_EX_TOPMOST == overlay_zorder.ex_topmost);
}

/// Hand an owned popup to `owner_hint`'s top-level window (T3202), and report
/// whether it had to move.
///
/// Windows never lets a child window own a popup: a `WS_POPUP` created
/// against one is owned by that child's TOP-LEVEL ancestor, and stays owned
/// by it when the child is later re-parented under another window. So a pane
/// that changes window (a cross-window rearrange, a single-window-mode
/// hand-off, a park) leaves its popups owned by the window it LEFT - and when
/// that window is destroyed, Windows destroys them with it and the pane is left
/// holding dead handles. Every path that moves a pane to another top-level calls
/// this for each popup the pane owns.
pub fn reownPopup(popup: HWND, owner_hint: HWND) bool {
    const root = GetAncestor(owner_hint, GA_ROOT) orelse owner_hint;
    if (root == popup) return false;
    if (GetWindow(popup, GW_OWNER) == root) return false;
    _ = SetWindowLongPtrW(popup, GWLP_HWNDPARENT, @bitCast(@intFromPtr(root)));
    return true;
}

/// Is `popup` owned by anything other than `owner_hint`'s top-level window?
/// The read `reownPopup` answers to, for the debug seam (T3202).
pub fn popupMisowned(popup: HWND, owner_hint: HWND) bool {
    const root = GetAncestor(owner_hint, GA_ROOT) orelse owner_hint;
    return GetWindow(popup, GW_OWNER) != root;
}

/// Walk down from `root` through the windows directly above it, and report
/// whether `hwnd` is in that run — i.e. whether any VISIBLE window that is
/// not one of `root`'s own overlays sits between the two.
///
/// Hidden windows are part of the z-order but cannot occlude anything, so
/// they are skipped; other popups owned by `root` (a sibling overlay of
/// another pane) are fine to have between us and the owner.
fn seatedAboveOwner(hwnd: HWND, root: HWND) bool {
    var next: ?HWND = GetWindow(root, GW_HWNDPREV);
    // Bounded: a pathological chain must fall through to a reseat, not spin.
    for (0..64) |_| {
        const cur = next orelse return false;
        switch (overlay_zorder.walkStep(.{
            .is_self = cur == hwnd,
            .is_visible = IsWindowVisible_(cur) != 0,
            .is_sibling = GetWindow(cur, GW_OWNER) == root,
        })) {
            .seated => return true,
            .reseat => return false,
            .keep_walking => next = GetWindow(cur, GW_HWNDPREV),
        }
    }
    return false;
}

/// Move `hwnd` into (or out of) the always-on-top band and CONFIRM it landed
/// there, returning whether it did (T277).
///
/// `SetWindowPos` is not a reliable report of its own outcome here: with no
/// foreground window — a background desktop, a locked session, the moment
/// between two windows taking focus — the first `HWND_TOPMOST` returns TRUE
/// with `GetLastError() == 0` and leaves `WS_EX_TOPMOST` clear. Measured on
/// this box: `ok=1 lasterr=0 after=0x100`, then an identical call issued on
/// the very next line lands (`after=0x108`). That is why
/// `toggle_window_float_on_top` read as "a feature that does nothing" from a
/// keybind while the same code worked from the menu — the menu happened to
/// run with a foreground window and the keybind path did not.
///
/// So the ex-style is read back and the call retried, up to
/// `overlay_zorder.band_change_attempts`. Callers that care get `false` and
/// can say so rather than reporting a float that never happened.
///
/// What actually refuses a promotion (T3609): a window this one OWNS that
/// already carries a stray `WS_EX_TOPMOST` while its owner does not. Measured
/// on the test desktop: a HIDDEN pane scrollbar sat at `ex=0x80800a8`, and
/// every `HWND_TOPMOST` on its owner — 63 calls over five seconds — returned
/// TRUE and left the owner at `0x100`; one `HWND_NOTOPMOST` on the scrollbar
/// and the very next call landed (`0x108`). The overlay heal cannot catch it
/// first, because a hidden popup is not re-seated. So when a promotion does
/// not take, every stray owned window is demoted before the retry: the OS
/// lifts the owned windows into the band along with their owner anyway, so
/// nothing that belongs there is lost.
pub fn setTopmost(hwnd: HWND, want: bool) bool {
    const insert_after = if (want) HWND_TOPMOST else HWND_NOTOPMOST;
    const flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE;
    var attempt: u8 = 0;
    while (attempt < overlay_zorder.band_change_attempts) : (attempt += 1) {
        if (overlay_zorder.bandSettled(GetWindowLongW(hwnd, GWL_EXSTYLE), want)) return true;
        if (want and attempt == 1) _ = demoteStrayOwnedWindows(hwnd);
        _ = SetWindowPos(hwnd, insert_after, 0, 0, 0, 0, flags);
    }
    const settled = overlay_zorder.bandSettled(GetWindowLongW(hwnd, GWL_EXSTYLE), want);
    if (!settled) std.log.scoped(.win32).warn(
        "topmost band change did not take want={} attempts={d}",
        .{ want, overlay_zorder.band_change_attempts },
    );
    return settled;
}

/// Clear a stray `WS_EX_TOPMOST` (`overlay_zorder.isStray`) from every window
/// `owner` owns, visible or not — the blocker `setTopmost` describes (T3609).
/// Returns how many were demoted. Walks every top-level window, so it belongs
/// on a failure path, not a hot one.
pub fn demoteStrayOwnedWindows(owner: HWND) u32 {
    const Ctx = struct {
        owner: HWND,
        owner_ex: u32,
        demoted: u32 = 0,
        fn visit(h: HWND, lparam: isize) callconv(.winapi) i32 {
            const ctx: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            if (GetWindow(h, GW_OWNER) != ctx.owner) return 1;
            if (!overlay_zorder.isStray(GetWindowLongW(h, GWL_EXSTYLE), ctx.owner_ex)) return 1;
            _ = SetWindowPos(h, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            ctx.demoted += 1;
            return 1;
        }
    };
    var ctx: Ctx = .{ .owner = owner, .owner_ex = GetWindowLongW(owner, GWL_EXSTYLE) };
    _ = EnumWindows(&Ctx.visit, @bitCast(@intFromPtr(&ctx)));
    if (ctx.demoted > 0) std.log.scoped(.win32).info(
        "topmost: demoted {d} stray topmost owned window(s) blocking a promotion",
        .{ctx.demoted},
    );
    return ctx.demoted;
}

/// Re-assert the z-order of an owned overlay popup — the banner strip, dim
/// overlay, themed scrollbar and resize overlay — so that it sits directly
/// above the window it decorates and nowhere else (T142). Call after every
/// reposition; both failure modes are permanent until something does.
///
///   1. A stray `WS_EX_TOPMOST` another process left on the popup. We never
///      set it, and nothing else was clearing it.
///   2. A popup that was shown while its owner was NOT in front. Showing a
///      popup lifts it to the top of the non-topmost band, and ownership
///      only guarantees it stays above its OWNER — not below unrelated
///      windows. That is the "banner of a background window floats over the
///      foreground app" report, with no stray bit involved at all.
///
/// A no-op once the popup is seated, so the common path is a short z-order
/// walk and two `GetWindowLongW` reads.
///
/// When the owner is legitimately topmost (`toggle_window_float_on_top`, the
/// quick terminal) the topmost bit on the popup is NOT a stray and must be
/// left alone — demoting it would drop the banner out of the band its own
/// window is in, and Windows drags an owner out of the topmost band along with
/// any owned window that is demoted. The SEATING half still runs, though
/// (T277): being in the same band as your owner does not put you above it, and
/// a banner that was re-laid-out while its window was pinned measured three
/// windows BELOW its own window — a banner hidden behind the terminal it
/// describes. Only the demotion is skipped, not the re-seat.
///
/// `owner` may be a child window (the pane overlays are owned by the surface
/// HWND); the z-order — and the topmost bit — live on its top-level ancestor.
pub fn healOverlayZOrder(hwnd: HWND, owner: HWND) void {
    healOverlayZOrderScoped(hwnd, owner, .full);
}

/// `healOverlayZOrder`, told how much of itself to do. See
/// `chrome_fanout.HealScope`: `.full` is the historical behavior, `.stray_only`
/// keeps the two style reads that catch another process's stray topmost and
/// drops the z-order walk that a live layout pass cannot have invalidated.
///
/// A stray that WAS there is followed by the walk regardless of scope: the
/// demotion just moved the popup, so its seating is exactly the question that
/// has stopped being answerable from what the pass knows.
fn healOverlayZOrderScoped(
    hwnd: HWND,
    owner: HWND,
    scope: chrome_fanout.HealScope,
) void {
    const root = GetAncestor(owner, GA_ROOT) orelse owner;
    const root_ex = GetWindowLongW(root, GWL_EXSTYLE);

    const flags = SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE;
    const stray = overlay_zorder.isStray(GetWindowLongW(hwnd, GWL_EXSTYLE), root_ex);
    if (stray) _ = SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, flags);
    if (scope == .stray_only and !stray) {
        chrome_fanout.noteHealSkipped();
        return;
    }
    chrome_fanout.noteHeal();
    if (seatedAboveOwner(hwnd, root)) return;

    // Insert AFTER whatever is directly above the owner (null = top of the
    // band, when the owner is already at the top). Inserting after the OWNER
    // itself would put the overlay behind it — an owned window is kept above
    // its owner when the SYSTEM orders them, but an explicit SetWindowPos is
    // honored as given, and the banner would vanish behind the terminal.
    _ = SetWindowPos(hwnd, GetWindow(root, GW_HWNDPREV), 0, 0, 0, 0, flags);
}

/// `healOverlayZOrder` for the case that dominates a splitter drag: an overlay
/// being re-glued to a pane that just moved (T1345).
///
/// The heal is not cheap — `seatedAboveOwner` walks the desktop's z-order with
/// `GetWindow`, up to 64 steps of three kernel transitions each — and a
/// splitter drag pays it once per overlay per pane per mouse move. At 8 panes
/// that is dozens of walks for a single frame of drag, and every one of them
/// asks a question whose answer cannot have changed: the pass moved
/// already-visible popups with `SWP_NOZORDER`, so it did not touch the
/// ordering, and nothing else runs on this thread while it does.
///
/// So during a live layout pass an already-shown overlay skips the WALK — and
/// only the walk (T1413). The stray-topmost half is two `GetWindowLongW` reads
/// and it is about what ANOTHER process did, which a pass on this thread knows
/// nothing about, so it runs on every reposition exactly as it always did.
/// T1345 dropped it along with the walk, and since a whole-window `WM_SIZE` is a
/// live pass too (T1393), that left the reposition path unable to clear a stray
/// bit at all: resizing the window — the gesture a user reaches for when a
/// background window's chrome is floating over the app in front — stopped
/// healing a dim overlay or a scrollbar.
///
/// A popup coming back from hidden still heals in full — `SWP_SHOWWINDOW` lifts
/// it above unrelated windows, which is the other T142 case — and `WM_ACTIVATE`
/// still heals every overlay a window owns whichever way this went.
pub fn healOverlayZOrderAfterMove(hwnd: HWND, owner: HWND, was_shown: bool) void {
    healOverlayZOrderScoped(hwnd, owner, chrome_fanout.healScope(.{
        .suppressed = chrome_fanout.state.suppressed(),
        .was_shown = was_shown,
    }));
}

/// Is `lower` anywhere beneath `upper` before `owner`'s top-level window?
/// Two popups with one owner sit in whatever order last moved them, so the
/// layering a pane needs - the frozen copy under the dim (T2261), the dim
/// over the banner (T2308) - is read, not assumed. Owned popups always sit
/// above their owner, so the walk ends there.
pub fn isBelowInBand(owner: HWND, upper: HWND, lower: HWND) bool {
    const root = GetAncestor(owner, GA_ROOT) orelse owner;
    var next = GetWindow(upper, GW_HWNDNEXT);
    // Bounded: a pathological chain answers "not below".
    for (0..512) |_| {
        const cur = next orelse return false;
        if (cur == lower) return true;
        if (cur == root) return false;
        next = GetWindow(cur, GW_HWNDNEXT);
    }
    return false;
}

// -----------------------------------------------------------------------
// WinINet — HTTP client for update checks
// -----------------------------------------------------------------------

pub const HINTERNET = *opaque {};

pub const INTERNET_OPEN_TYPE_PRECONFIG: u32 = 0;
pub const INTERNET_FLAG_SECURE: u32 = 0x00800000;
pub const INTERNET_FLAG_NO_CACHE_WRITE: u32 = 0x04000000;
pub const INTERNET_FLAG_RELOAD: u32 = 0x80000000;

pub extern "wininet" fn InternetOpenW(
    lpszAgent: [*:0]const u16,
    dwAccessType: u32,
    lpszProxy: ?[*:0]const u16,
    lpszProxyBypass: ?[*:0]const u16,
    dwFlags: u32,
) callconv(.winapi) ?HINTERNET;

pub extern "wininet" fn InternetOpenUrlW(
    hInternet: HINTERNET,
    lpszUrl: [*:0]const u16,
    lpszHeaders: ?[*:0]const u16,
    dwHeadersLength: u32,
    dwFlags: u32,
    dwContext: usize,
) callconv(.winapi) ?HINTERNET;

pub extern "wininet" fn InternetReadFile(
    hFile: HINTERNET,
    lpBuffer: [*]u8,
    dwNumberOfBytesToRead: u32,
    lpdwNumberOfBytesRead: *u32,
) callconv(.winapi) i32;

/// `HttpQueryInfoW` levels. `CONTENT_LENGTH | FLAG_NUMBER` writes a u32 into
/// the buffer instead of a string, which is what the update download asks for
/// so it can show a determinate progress bar (T1195).
pub const HTTP_QUERY_CONTENT_LENGTH: u32 = 5;
pub const HTTP_QUERY_FLAG_NUMBER: u32 = 0x20000000;
/// The response's status code (T3991: the update check must not scan a 403
/// rate-limit page as if it were the releases list). With `FLAG_NUMBER`.
pub const HTTP_QUERY_STATUS_CODE: u32 = 19;
/// A named header: the buffer goes in holding the header NAME (UTF-16, NUL
/// terminated) and comes back holding its value.
pub const HTTP_QUERY_CUSTOM: u32 = 65535;

pub extern "wininet" fn HttpQueryInfoW(
    hRequest: HINTERNET,
    dwInfoLevel: u32,
    lpvBuffer: ?*anyopaque,
    lpdwBufferLength: *u32,
    lpdwIndex: ?*u32,
) callconv(.winapi) i32;

pub extern "wininet" fn InternetCloseHandle(hInternet: HINTERNET) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Layered window painting
// -----------------------------------------------------------------------

pub const ULW_ALPHA: u32 = 0x00000002;
pub const AC_SRC_OVER: u8 = 0x00;
pub const AC_SRC_ALPHA: u8 = 0x01;
pub const WS_EX_TRANSPARENT: u32 = 0x00000020;
pub const WS_EX_NOACTIVATE: u32 = 0x08000000;
pub const WS_EX_NOREDIRECTIONBITMAP: u32 = 0x00200000;

pub const BLENDFUNCTION = extern struct {
    BlendOp: u8 = AC_SRC_OVER,
    BlendFlags: u8 = 0,
    SourceConstantAlpha: u8 = 255,
    AlphaFormat: u8 = AC_SRC_ALPHA,
};

pub const SIZE = extern struct { cx: i32, cy: i32 };

pub extern "user32" fn UpdateLayeredWindow(
    hwnd: HWND,
    hdcDst: ?HDC,
    pptDst: ?*const POINT,
    psize: ?*const SIZE,
    hdcSrc: ?HDC,
    pptSrc: ?*const POINT,
    crKey: u32,
    pblend: ?*const BLENDFUNCTION,
    dwFlags: u32,
) callconv(.winapi) c_int;

// -----------------------------------------------------------------------
// DIB section
// -----------------------------------------------------------------------

pub const BI_RGB: u32 = 0;
pub const DIB_RGB_COLORS: u32 = 0;

pub const BITMAPINFOHEADER = extern struct {
    biSize: u32 = @sizeOf(BITMAPINFOHEADER),
    biWidth: i32,
    biHeight: i32,
    biPlanes: u16 = 1,
    biBitCount: u16 = 32,
    biCompression: u32 = BI_RGB,
    biSizeImage: u32 = 0,
    biXPelsPerMeter: i32 = 0,
    biYPelsPerMeter: i32 = 0,
    biClrUsed: u32 = 0,
    biClrImportant: u32 = 0,
};

pub const BITMAPINFO = extern struct {
    bmiHeader: BITMAPINFOHEADER,
    bmiColors: [1]u32 = .{0},
};

pub extern "gdi32" fn CreateDIBSection(
    hdc: ?HDC,
    pbmi: *const BITMAPINFO,
    usage: u32,
    ppvBits: *?*anyopaque,
    hSection: ?HANDLE,
    offset: u32,
) callconv(.winapi) ?HANDLE;

/// A pagefile-backed section a DIB can be created over (T2529), so its
/// pages outlive any one bitmap.
pub extern "kernel32" fn CreateFileMappingW(
    hFile: HANDLE,
    lpAttributes: ?*anyopaque,
    flProtect: u32,
    dwMaximumSizeHigh: u32,
    dwMaximumSizeLow: u32,
    lpName: ?[*:0]const u16,
) callconv(.winapi) ?HANDLE;

pub extern "kernel32" fn MapViewOfFile(
    hFileMappingObject: HANDLE,
    dwDesiredAccess: u32,
    dwFileOffsetHigh: u32,
    dwFileOffsetLow: u32,
    dwNumberOfBytesToMap: usize,
) callconv(.winapi) ?*anyopaque;

pub extern "kernel32" fn UnmapViewOfFile(lpBaseAddress: *const anyopaque) callconv(.winapi) i32;

pub const PAGE_READWRITE: u32 = 0x04;
pub const FILE_MAP_WRITE: u32 = 0x0002;
pub const FILE_MAP_READ: u32 = 0x0004;

/// The `BITMAPV5HEADER` prefix, which is what `CF_DIBV5` on the clipboard
/// starts with. Only the fields up to the masks are named: everything past
/// them is colour-management metadata that GDI reads for us.
pub const BITMAPV5HEADER = extern struct {
    bV5Size: u32 = @sizeOf(BITMAPV5HEADER),
    bV5Width: i32,
    bV5Height: i32,
    bV5Planes: u16 = 1,
    bV5BitCount: u16 = 32,
    bV5Compression: u32 = BI_RGB,
    bV5SizeImage: u32 = 0,
    bV5XPelsPerMeter: i32 = 0,
    bV5YPelsPerMeter: i32 = 0,
    bV5ClrUsed: u32 = 0,
    bV5ClrImportant: u32 = 0,
    bV5RedMask: u32 = 0,
    bV5GreenMask: u32 = 0,
    bV5BlueMask: u32 = 0,
    bV5AlphaMask: u32 = 0,
    bV5CSType: u32 = 0,
    bV5Endpoints: [36]u8 = [_]u8{0} ** 36,
    bV5GammaRed: u32 = 0,
    bV5GammaGreen: u32 = 0,
    bV5GammaBlue: u32 = 0,
    bV5Intent: u32 = 0,
    bV5ProfileData: u32 = 0,
    bV5ProfileSize: u32 = 0,
    bV5Reserved: u32 = 0,
};

pub const BI_BITFIELDS: u32 = 3;

pub const BITMAP = extern struct {
    bmType: i32 = 0,
    bmWidth: i32 = 0,
    bmHeight: i32 = 0,
    bmWidthBytes: i32 = 0,
    bmPlanes: u16 = 0,
    bmBitsPixel: u16 = 0,
    bmBits: ?*anyopaque = null,
};

pub extern "gdi32" fn GetObjectW(
    h: HANDLE,
    c: i32,
    pv: ?*anyopaque,
) callconv(.winapi) i32;

pub extern "gdi32" fn GetDIBits(
    hdc: HDC,
    hbm: HANDLE,
    start: u32,
    lines: u32,
    bits: ?*anyopaque,
    bmi: *BITMAPINFO,
    usage: u32,
) callconv(.winapi) i32;

pub extern "gdi32" fn StretchDIBits(
    hdc: HDC,
    xDest: i32,
    yDest: i32,
    destWidth: i32,
    destHeight: i32,
    xSrc: i32,
    ySrc: i32,
    srcWidth: i32,
    srcHeight: i32,
    bits: ?*const anyopaque,
    bmi: *const anyopaque,
    usage: u32,
    rop: u32,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// Mouse activate
// -----------------------------------------------------------------------

pub const WM_MOUSEACTIVATE: u32 = 0x0021;
/// WM_MOUSEACTIVATE: activate the window and pass the click on (T1336).
pub const MA_ACTIVATE: isize = 1;
pub const MA_NOACTIVATE: isize = 3;

// -----------------------------------------------------------------------
// Registry
// -----------------------------------------------------------------------

pub const HKEY = *opaque {};
pub const HKEY_CURRENT_USER: HKEY = @ptrFromInt(0x80000001);
pub const HKEY_LOCAL_MACHINE: HKEY = @ptrFromInt(0x80000002);
pub const KEY_READ: u32 = 0x00020019;
/// Read the 32-bit registry view (`WOW6432Node` on a 64-bit box). EdgeUpdate
/// writes there, and letting the flag do the redirection keeps one path
/// string correct on both bitnesses (T372).
pub const KEY_WOW64_32KEY: u32 = 0x0200;
pub const KEY_QUERY_VALUE: u32 = 0x0001;
pub const KEY_SET_VALUE: u32 = 0x0002;
pub const REG_SZ: u32 = 1;
pub const REG_EXPAND_SZ: u32 = 2;
pub const REG_DWORD: u32 = 4;
pub const ERROR_SUCCESS: u32 = 0;
pub const ERROR_FILE_NOT_FOUND: u32 = 2;

pub extern "advapi32" fn RegOpenKeyExW(
    hKey: HKEY,
    lpSubKey: [*:0]const u16,
    ulOptions: u32,
    samDesired: u32,
    phkResult: *HKEY,
) callconv(.winapi) u32;

pub extern "advapi32" fn RegQueryValueExW(
    hKey: HKEY,
    lpValueName: [*:0]const u16,
    lpReserved: ?*u32,
    lpType: ?*u32,
    lpData: ?[*]u8,
    lpcbData: *u32,
) callconv(.winapi) u32;

pub extern "advapi32" fn RegSetValueExW(
    hKey: HKEY,
    lpValueName: [*:0]const u16,
    Reserved: u32,
    dwType: u32,
    lpData: [*]const u8,
    cbData: u32,
) callconv(.winapi) u32;

/// Open, creating it (and every missing parent) when absent. The URL-scheme
/// handler (T695) writes a three-level key path into a hive that has none of it
/// yet, which `RegOpenKeyExW` cannot do.
pub extern "advapi32" fn RegCreateKeyExW(
    hKey: HKEY,
    lpSubKey: [*:0]const u16,
    Reserved: u32,
    lpClass: ?[*:0]const u16,
    dwOptions: u32,
    samDesired: u32,
    lpSecurityAttributes: ?*anyopaque,
    phkResult: *HKEY,
    lpdwDisposition: ?*u32,
) callconv(.winapi) u32;

pub extern "advapi32" fn RegCloseKey(hKey: HKEY) callconv(.winapi) u32;

/// Set (or, with a null value, remove) a process environment variable.
/// `std.process` has no portable setter, and the T372 probe tests need the
/// real process environment to change so the runtime-absent branch is
/// reachable on a box that HAS the runtime.
pub extern "kernel32" fn SetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpValue: ?[*:0]const u16,
) callconv(.winapi) i32;

pub extern "kernel32" fn ExpandEnvironmentStringsW(
    lpSrc: [*:0]const u16,
    lpDst: ?[*]u16,
    nSize: u32,
) callconv(.winapi) u32;

// -----------------------------------------------------------------------
// Settings change broadcast
// -----------------------------------------------------------------------

pub const WM_SETTINGCHANGE: u32 = 0x001A;
/// A display's resolution changed (a Remote Desktop client resize or
/// reconnect included). Broadcast to top-level windows only.
pub const WM_DISPLAYCHANGE: u32 = 0x007E;
/// Broadcast by DWM when the user changes their accent color. `wparam` carries
/// the composed colorization color, which is NOT the accent (it is blended
/// with the afterglow and the opacity slider) — treat the message as a signal
/// and re-read the accent from the registry (`system_colors.zig`, T305).
pub const WM_DWMCOLORIZATIONCOLORCHANGED: u32 = 0x0320;
pub const WM_SHOWWINDOW: u32 = 0x0018;
/// Sent after any `SetWindowPos`/`DeferWindowPos`/`ShowWindow`; `lparam` is a
/// `*const WINDOWPOS`. Unlike `WM_SHOWWINDOW` it also fires for a window
/// shown or hidden by a position call's `SWP_SHOWWINDOW`/`SWP_HIDEWINDOW`.
pub const WM_WINDOWPOSCHANGED: u32 = 0x0047;
/// Sent BEFORE a size/position change takes effect; `lparam` is a mutable
/// `*WINDOWPOS` (DefWindowProc clamps it to the min/max track size).
pub const WM_WINDOWPOSCHANGING: u32 = 0x0046;
pub const WINDOWPOS = extern struct {
    hwnd: ?HWND,
    hwndInsertAfter: ?HWND,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    flags: u32,
};
pub const HWND_BROADCAST: HWND = @ptrFromInt(0xFFFF);
pub const SMTO_ABORTIFHUNG: u32 = 0x0002;

/// Case-insensitive wide-string compare. Used on the `WM_SETTINGCHANGE`
/// `lparam`, which is a pointer supplied by whoever broadcast the message —
/// `lstrcmpiW` is the canonical reader for it precisely because it guards the
/// dereference with structured exception handling, so a sender that passes a
/// bad pointer costs a mismatch rather than an access violation.
pub extern "kernel32" fn lstrcmpiW(
    lpString1: [*:0]const u16,
    lpString2: [*:0]const u16,
) callconv(.winapi) i32;

pub extern "user32" fn SendMessageTimeoutW(
    hWnd: HWND,
    Msg: u32,
    wParam: usize,
    lParam: isize,
    fuFlags: u32,
    uTimeout: u32,
    lpdwResult: ?*usize,
) callconv(.winapi) isize;

// -----------------------------------------------------------------------
// SetWindowCompositionAttribute — accent blur-behind for background-blur.
// Undocumented but stable since Windows 10 (used by Windows Terminal et al).
// -----------------------------------------------------------------------

pub const ACCENT_DISABLED: i32 = 0;
pub const ACCENT_ENABLE_BLURBEHIND: i32 = 3;
pub const WCA_ACCENT_POLICY: u32 = 19;

pub const ACCENT_POLICY = extern struct {
    AccentState: i32,
    AccentFlags: u32,
    GradientColor: u32,
    AnimationId: u32,
};

pub const WINDOWCOMPOSITIONATTRIBDATA = extern struct {
    Attrib: u32,
    pvData: *anyopaque,
    cbData: usize,
};

pub extern "user32" fn SetWindowCompositionAttribute(
    hwnd: HWND,
    data: *WINDOWCOMPOSITIONATTRIBDATA,
) callconv(.winapi) i32;

// -----------------------------------------------------------------------
// COM: ITaskbarList3 — taskbar button progress (OSC 9;4 progress reports)
// -----------------------------------------------------------------------

pub const GUID = std.os.windows.GUID;
pub const HRESULT = std.os.windows.HRESULT;
pub const BOOL = std.os.windows.BOOL;

pub const CLSCTX_INPROC_SERVER: u32 = 0x1;
pub const COINIT_APARTMENTTHREADED: u32 = 0x2;
pub const COINIT_MULTITHREADED: u32 = 0x0;

pub extern "ole32" fn CoInitializeEx(pvReserved: ?*anyopaque, dwCoInit: u32) callconv(.winapi) HRESULT;
pub extern "ole32" fn CoUninitialize() callconv(.winapi) void;
/// Free a buffer a COM method allocated with `CoTaskMemAlloc` — e.g. the
/// string `ICoreWebView2Environment::get_BrowserVersionString` hands back
/// (T372).
pub extern "ole32" fn CoTaskMemFree(pv: ?*anyopaque) callconv(.winapi) void;

pub extern "ole32" fn CoCreateInstance(
    rclsid: *const GUID,
    pUnkOuter: ?*anyopaque,
    dwClsContext: u32,
    riid: *const GUID,
    ppv: *?*anyopaque,
) callconv(.winapi) HRESULT;

/// Create a growable in-memory `IStream`. `hGlobal` null + `fDeleteOnRelease`
/// TRUE means "allocate as I write, and free it with the stream" — the shape a
/// viewer response body wants, since the bytes are read once by the browser
/// process and then thrown away (T90e).
///
/// Typed as an opaque out-pointer because `IStream` itself is declared in
/// `webview2_iface.zig`, which this module must not depend on.
pub extern "ole32" fn CreateStreamOnHGlobal(
    hGlobal: ?*anyopaque,
    fDeleteOnRelease: BOOL,
    ppstm: *?*anyopaque,
) callconv(.winapi) HRESULT;

/// The memory behind a `CreateStreamOnHGlobal` stream (T3044). A viewer
/// response sizes the stream first and then reads the file straight into this
/// block, so a resource is held once — not once in a heap buffer and again in
/// the stream it was copied into.
pub extern "ole32" fn GetHGlobalFromStream(
    pstm: *anyopaque,
    phglobal: *?*anyopaque,
) callconv(.winapi) HRESULT;

// {56FDF344-FD6D-11D0-958A-006097C9A090}
pub const CLSID_TaskbarList: GUID = .{
    .Data1 = 0x56FDF344,
    .Data2 = 0xFD6D,
    .Data3 = 0x11D0,
    .Data4 = .{ 0x95, 0x8A, 0x00, 0x60, 0x97, 0xC9, 0xA0, 0x90 },
};
// {EA1AFB91-9E28-4B86-90E9-9E9F8A5EEFAF}
pub const IID_ITaskbarList3: GUID = .{
    .Data1 = 0xEA1AFB91,
    .Data2 = 0x9E28,
    .Data3 = 0x4B86,
    .Data4 = .{ 0x90, 0xE9, 0x9E, 0x9F, 0x8A, 0x5E, 0xEF, 0xAF },
};

// TBPFLAG taskbar progress states.
pub const TBPF_NOPROGRESS: c_int = 0x0;
pub const TBPF_INDETERMINATE: c_int = 0x1;
pub const TBPF_NORMAL: c_int = 0x2;
pub const TBPF_ERROR: c_int = 0x4;
pub const TBPF_PAUSED: c_int = 0x8;

/// Minimal ITaskbarList3, declared through SetProgressState (the only methods
/// we call). The vtable layout mirrors the COM inheritance chain
/// IUnknown -> ITaskbarList -> ITaskbarList2 -> ITaskbarList3; trailing
/// ITaskbarList3 methods are omitted because we never call them.
pub const ITaskbarList3 = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        // IUnknown
        QueryInterface: *const fn (*ITaskbarList3, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ITaskbarList3) callconv(.winapi) u32,
        Release: *const fn (*ITaskbarList3) callconv(.winapi) u32,
        // ITaskbarList
        HrInit: *const fn (*ITaskbarList3) callconv(.winapi) HRESULT,
        AddTab: *const fn (*ITaskbarList3, ?HWND) callconv(.winapi) HRESULT,
        DeleteTab: *const fn (*ITaskbarList3, ?HWND) callconv(.winapi) HRESULT,
        ActivateTab: *const fn (*ITaskbarList3, ?HWND) callconv(.winapi) HRESULT,
        SetActiveAlt: *const fn (*ITaskbarList3, ?HWND) callconv(.winapi) HRESULT,
        // ITaskbarList2
        MarkFullscreenWindow: *const fn (*ITaskbarList3, ?HWND, BOOL) callconv(.winapi) HRESULT,
        // ITaskbarList3
        SetProgressValue: *const fn (*ITaskbarList3, ?HWND, u64, u64) callconv(.winapi) HRESULT,
        SetProgressState: *const fn (*ITaskbarList3, ?HWND, c_int) callconv(.winapi) HRESULT,
    };

    pub fn HrInit(self: *ITaskbarList3) HRESULT {
        return self.vtable.HrInit(self);
    }
    pub fn Release(self: *ITaskbarList3) void {
        _ = self.vtable.Release(self);
    }
    pub fn SetProgressState(self: *ITaskbarList3, hwnd: ?HWND, flags: c_int) void {
        _ = self.vtable.SetProgressState(self, hwnd, flags);
    }
    pub fn SetProgressValue(self: *ITaskbarList3, hwnd: ?HWND, completed: u64, total: u64) void {
        _ = self.vtable.SetProgressValue(self, hwnd, completed, total);
    }
};

// --- Common color dialog (comdlg32) — T67 "Background Color…" picker ---

/// CHOOSECOLORW for ChooseColorW. rgbResult/lpCustColors are COLORREF
/// (0x00BBGGRR).
pub const CHOOSECOLORW = extern struct {
    lStructSize: u32 = @sizeOf(CHOOSECOLORW),
    hwndOwner: ?HWND = null,
    hInstance: ?HWND = null,
    rgbResult: u32 = 0,
    lpCustColors: ?*[16]u32 = null,
    Flags: u32 = 0,
    lCustData: usize = 0,
    lpfnHook: ?*anyopaque = null,
    lpTemplateName: ?[*:0]const u16 = null,
};

pub const CC_RGBINIT: u32 = 0x00000001;
pub const CC_FULLOPEN: u32 = 0x00000002;
pub const CC_ANYCOLOR: u32 = 0x00000100;

pub extern "comdlg32" fn ChooseColorW(lpcc: *CHOOSECOLORW) callconv(.winapi) BOOL;

// --- Common open-file dialog (comdlg32) — T396 "Viewer: Open File in Pane…" ---

/// OPENFILENAMEW for GetOpenFileNameW (the post-Win2000 shape, with the
/// three reserved trailing fields — comdlg32 sizes its behavior off
/// lStructSize, so the struct must be the full modern one).
pub const OPENFILENAMEW = extern struct {
    lStructSize: u32 = @sizeOf(OPENFILENAMEW),
    hwndOwner: ?HWND = null,
    hInstance: ?*anyopaque = null,
    lpstrFilter: ?[*:0]const u16 = null,
    lpstrCustomFilter: ?[*:0]u16 = null,
    nMaxCustFilter: u32 = 0,
    nFilterIndex: u32 = 0,
    lpstrFile: ?[*:0]u16 = null,
    nMaxFile: u32 = 0,
    lpstrFileTitle: ?[*:0]u16 = null,
    nMaxFileTitle: u32 = 0,
    lpstrInitialDir: ?[*:0]const u16 = null,
    lpstrTitle: ?[*:0]const u16 = null,
    Flags: u32 = 0,
    nFileOffset: u16 = 0,
    nFileExtension: u16 = 0,
    lpstrDefExt: ?[*:0]const u16 = null,
    lCustData: usize = 0,
    lpfnHook: ?*anyopaque = null,
    lpTemplateName: ?[*:0]const u16 = null,
    pvReserved: ?*anyopaque = null,
    dwReserved: u32 = 0,
    FlagsEx: u32 = 0,
};

pub const OFN_FILEMUSTEXIST: u32 = 0x00001000;
pub const OFN_PATHMUSTEXIST: u32 = 0x00000800;
pub const OFN_HIDEREADONLY: u32 = 0x00000004;
/// Without this the dialog CHANGES THE PROCESS CWD to the browsed
/// directory, which would silently re-aim every later relative-path
/// resolution in the app.
pub const OFN_NOCHANGEDIR: u32 = 0x00000008;
pub const OFN_EXPLORER: u32 = 0x00080000;

pub extern "comdlg32" fn GetOpenFileNameW(lpofn: *OPENFILENAMEW) callconv(.winapi) BOOL;

// ---------------------------------------------------------------------------
// Batched child-window positioning (T1031).
//
// `MoveWindow` per child means every pane in a split layout lands in its own
// frame: for the moments between the first and the last call the siblings sit
// at mismatched geometry, and each move schedules its own erase+paint. The
// defer batch is the OS-provided way to make one layout pass ONE frame.

pub const HDWP = *opaque {};

pub extern "user32" fn BeginDeferWindowPos(
    nNumWindows: i32,
) callconv(.winapi) ?HDWP;

pub extern "user32" fn DeferWindowPos(
    hWinPosInfo: HDWP,
    hWnd: HWND,
    hWndInsertAfter: ?HWND,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    uFlags: u32,
) callconv(.winapi) ?HDWP;

pub extern "user32" fn EndDeferWindowPos(
    hWinPosInfo: HDWP,
) callconv(.winapi) i32;
