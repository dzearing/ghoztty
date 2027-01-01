//! The WebView2 COM interfaces we call, hand-declared (T373).
//!
//! `com.zig` is the floor for the objects **we** implement; this is the other
//! direction — the vtables Microsoft's browser process hands us. They live in
//! their own module because there is nothing to run here: no state, no window,
//! no allocation. It imports `std` and `com.zig` and nothing else, so a
//! mistake in a vtable is a compile-time or a `@offsetOf` failure rather than
//! something that only shows up under a live runtime.
//!
//! ## How these were derived, and how to check them
//!
//! Vtable ORDER is the whole contract: a slot in the wrong position calls a
//! different function with the wrong arguments, in someone else's process. So
//! none of this was written from memory or from the online reference (which
//! lists members alphabetically, not in vtable order). Each interface below
//! was transcribed from the `MIDL_INTERFACE` C vtable structs in the SDK's own
//! `WebView2.h` (`Microsoft.Web.WebView2` 1.0.3485.44), whose
//! `DECLSPEC_XFGVIRT(Interface, method)` annotations state, per slot, which
//! interface in the derivation chain contributed it. Nothing from that package
//! is vendored — it was read, and the slot counts recorded here are what
//! survived.
//!
//! Two rules follow from the COM versioning contract and both are load-bearing:
//!
//! 1. **A later revision is a different IID with its own vtable**, reached by
//!    `QueryInterface`, never by assuming trailing slots exist on the one you
//!    have. `ICoreWebView2Controller3` is not "a Controller with extra
//!    methods" you can cast to; it is its own interface whose vtable happens
//!    to start with Controller's.
//! 2. **A revision's vtable prefix is stable forever.** That is what makes
//!    declaring `ICoreWebView2_13` as "105 slots we never call, then
//!    `get_Profile`" safe against a runtime newer than the header: a QI for
//!    `_13` returns a pointer whose first 106 slots are `_13`'s, whatever the
//!    runtime's latest revision is.
//!
//! Slots we do not call are declared `*const anyopaque` (or, where there are
//! dozens in a row, one `[N]*const anyopaque` block). An opaque slot cannot be
//! called at all, which is exactly the property we want: an unused slot with a
//! *guessed* signature is a crash waiting for the day somebody calls it.
//!
//! The slot counts are asserted at the bottom of this file, and the ABI itself
//! is proven against a live runtime in `ViewerPane.zig`'s on-box test — the
//! T372 rule that an undocumented ABI is proven rather than believed.
const std = @import("std");
const com = @import("com.zig");

pub const GUID = com.GUID;
pub const HRESULT = com.HRESULT;

/// `std.os.windows.HWND`, not `win32.zig`'s alias, so this module needs no
/// OS-surface import of ours to compile.
pub const HWND = std.os.windows.HWND;
pub const BOOL = i32;

/// Win32 `RECT`. Declared here rather than imported from `win32.zig` for the
/// same reason; it is layout-identical (four `LONG`s).
pub const RECT = extern struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
};

/// `COREWEBVIEW2_MOVE_FOCUS_REASON`.
pub const MoveFocusReason = enum(i32) {
    programmatic = 0,
    next = 1,
    previous = 2,
};

/// `COREWEBVIEW2_KEY_EVENT_KIND`: which window message an
/// `AcceleratorKeyPressed` event stands for (T394). `system_key_down` is
/// WM_SYSKEYDOWN — an Alt chord — and counts as a press for forwarding.
pub const KeyEventKind = enum(i32) {
    key_down = 0,
    key_up = 1,
    system_key_down = 2,
    system_key_up = 3,
    /// The SDK enum is open-ended across runtime versions; an unknown kind
    /// must decode rather than trap, and is simply not a press.
    _,
};

/// `COREWEBVIEW2_PHYSICAL_KEY_STATUS`: the key-message LPARAM, unpacked by
/// the runtime so nobody re-derives bit 24 by hand.
pub const PhysicalKeyStatus = extern struct {
    RepeatCount: u32,
    ScanCode: u32,
    IsExtendedKey: BOOL,
    IsMenuKeyDown: BOOL,
    WasKeyDown: BOOL,
    IsKeyReleased: BOOL,
};

/// `COREWEBVIEW2_PREFERRED_COLOR_SCHEME`. `auto` follows the OS and is what an
/// older runtime without `ICoreWebView2_13` degrades to (T90a design §14).
pub const PreferredColorScheme = enum(i32) {
    auto = 0,
    light = 1,
    dark = 2,
};

/// `COREWEBVIEW2_WEB_RESOURCE_CONTEXT`. Only `all` is used: the bundled
/// template asks for a document, stylesheets, scripts and images, and one
/// filter that covers every kind is a smaller contract than five that have to
/// stay in sync with the page.
pub const WebResourceContext = enum(i32) {
    all = 0,
    document = 1,
    stylesheet = 2,
    image = 3,
};

// ------------------------------------------------------------------- IIDs

// {B96D755E-0319-4E92-A296-23436F46A1FC}
pub const IID_ICoreWebView2Environment: GUID = .{
    .Data1 = 0xB96D755E,
    .Data2 = 0x0319,
    .Data3 = 0x4E92,
    .Data4 = .{ 0xA2, 0x96, 0x23, 0x43, 0x6F, 0x46, 0xA1, 0xFC },
};

// {6C4819F3-C9B7-4260-8127-C9F5BDE7F68C}
pub const IID_ControllerCompletedHandler: GUID = .{
    .Data1 = 0x6C4819F3,
    .Data2 = 0xC9B7,
    .Data3 = 0x4260,
    .Data4 = .{ 0x81, 0x27, 0xC9, 0xF5, 0xBD, 0xE7, 0xF6, 0x8C },
};

// {4D00C0D1-9434-4EB6-8078-8697A560334F}
pub const IID_ICoreWebView2Controller: GUID = .{
    .Data1 = 0x4D00C0D1,
    .Data2 = 0x9434,
    .Data3 = 0x4EB6,
    .Data4 = .{ 0x80, 0x78, 0x86, 0x97, 0xA5, 0x60, 0x33, 0x4F },
};

// {F9614724-5D2B-41DC-AEF7-73D62B51543B}
pub const IID_ICoreWebView2Controller3: GUID = .{
    .Data1 = 0xF9614724,
    .Data2 = 0x5D2B,
    .Data3 = 0x41DC,
    .Data4 = .{ 0xAE, 0xF7, 0x73, 0xD6, 0x2B, 0x51, 0x54, 0x3B },
};

// {76ECEACB-0462-4D94-AC83-423A6793775E}
pub const IID_ICoreWebView2: GUID = .{
    .Data1 = 0x76ECEACB,
    .Data2 = 0x0462,
    .Data3 = 0x4D94,
    .Data4 = .{ 0xAC, 0x83, 0x42, 0x3A, 0x67, 0x93, 0x77, 0x5E },
};

// {F75F09A8-667E-4983-88D6-C8773F315E84}
pub const IID_ICoreWebView2_13: GUID = .{
    .Data1 = 0xF75F09A8,
    .Data2 = 0x667E,
    .Data3 = 0x4983,
    .Data4 = .{ 0x88, 0xD6, 0xC8, 0x77, 0x3F, 0x31, 0x5E, 0x84 },
};

// {79110AD3-CD5D-4373-8BC3-C60658F17A5F}
pub const IID_ICoreWebView2Profile: GUID = .{
    .Data1 = 0x79110AD3,
    .Data2 = 0xCD5D,
    .Data3 = 0x4373,
    .Data4 = .{ 0x8B, 0xC3, 0xC6, 0x06, 0x58, 0xF1, 0x7A, 0x5F },
};

// {D4C185FE-C81C-4989-97AF-2D3FA7AB5651}
pub const IID_NewWindowRequestedHandler: GUID = .{
    .Data1 = 0xD4C185FE,
    .Data2 = 0xC81C,
    .Data3 = 0x4989,
    .Data4 = .{ 0x97, 0xAF, 0x2D, 0x3F, 0xA7, 0xAB, 0x56, 0x51 },
};

// {34ACB11C-FC37-4418-9132-F9C21D1EAFB9}
pub const IID_ICoreWebView2NewWindowRequestedEventArgs: GUID = .{
    .Data1 = 0x34ACB11C,
    .Data2 = 0xFC37,
    .Data3 = 0x4418,
    .Data4 = .{ 0x91, 0x32, 0xF9, 0xC2, 0x1D, 0x1E, 0xAF, 0xB9 },
};

// {5C19E9E0-092F-486B-AFFA-CA8231913039}
// `ICoreWebView2WindowCloseRequestedEventHandler` — the page called
// `window.close()` (T163). Its `Invoke` takes `(sender, args)` like every other
// event handler, and the args object carries nothing at all.
pub const IID_WindowCloseRequestedHandler: GUID = .{
    .Data1 = 0x5C19E9E0,
    .Data2 = 0x092F,
    .Data3 = 0x486B,
    .Data4 = .{ 0xAF, 0xFA, 0xCA, 0x82, 0x31, 0x91, 0x30, 0x39 },
};

// {B99369F3-9B11-47B5-BC6F-8E7895FCEA17}
// `ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler`.
pub const IID_AddScriptCompletedHandler: GUID = .{
    .Data1 = 0xB99369F3,
    .Data2 = 0x9B11,
    .Data3 = 0x47B5,
    .Data4 = .{ 0xBC, 0x6F, 0x8E, 0x78, 0x95, 0xFC, 0xEA, 0x17 },
};

// {57213F19-00E6-49FA-8E07-898EA01ECBD2}
pub const IID_WebMessageReceivedHandler: GUID = .{
    .Data1 = 0x57213F19,
    .Data2 = 0x00E6,
    .Data3 = 0x49FA,
    .Data4 = .{ 0x8E, 0x07, 0x89, 0x8E, 0xA0, 0x1E, 0xCB, 0xD2 },
};

// {0F99A40C-E962-4207-9E92-E3D542EFF849}
pub const IID_ICoreWebView2WebMessageReceivedEventArgs: GUID = .{
    .Data1 = 0x0F99A40C,
    .Data2 = 0xE962,
    .Data3 = 0x4207,
    .Data4 = .{ 0x9E, 0x92, 0xE3, 0xD5, 0x42, 0xEF, 0xF8, 0x49 },
};

// {AB00B74C-15F1-4646-80E8-E76341D25D71}
// `ICoreWebView2WebResourceRequestedEventHandler`.
pub const IID_WebResourceRequestedHandler: GUID = .{
    .Data1 = 0xAB00B74C,
    .Data2 = 0x15F1,
    .Data3 = 0x4646,
    .Data4 = .{ 0x80, 0xE8, 0xE7, 0x63, 0x41, 0xD2, 0x5D, 0x71 },
};

// {9ADBE429-F36D-432B-9DDC-F8881FBD76E3}
// `ICoreWebView2NavigationStartingEventHandler` (T392). Like every handler IID
// here, proven by the live test: the runtime QIs the handler for exactly this
// GUID before invoking it, so a wrong one is an event that never fires.
pub const IID_NavigationStartingHandler: GUID = .{
    .Data1 = 0x9ADBE429,
    .Data2 = 0xF36D,
    .Data3 = 0x432B,
    .Data4 = .{ 0x9D, 0xDC, 0xF8, 0x88, 0x1F, 0xBD, 0x76, 0xE3 },
};

// {DDFFE494-4942-4BD2-AB73-35B8FF40E19F}
// `ICoreWebView2NavigationStartingEventArgs3` — the revision that carries
// `NavigationKind`, QI'd for from the base args (T392). A runtime that
// predates it answers E_NOINTERFACE and the caller degrades to "kind
// unknown".
pub const IID_ICoreWebView2NavigationStartingEventArgs3: GUID = .{
    .Data1 = 0xDDFFE494,
    .Data2 = 0x4942,
    .Data3 = 0x4BD2,
    .Data4 = .{ 0xAB, 0x73, 0x35, 0xB8, 0xFF, 0x40, 0xE1, 0x9F },
};

// {D33A35BF-1C49-4F98-93AB-006E0533FE1C}
// `ICoreWebView2NavigationCompletedEventHandler`.
pub const IID_NavigationCompletedHandler: GUID = .{
    .Data1 = 0xD33A35BF,
    .Data2 = 0x1C49,
    .Data3 = 0x4F98,
    .Data4 = .{ 0x93, 0xAB, 0x00, 0x6E, 0x05, 0x33, 0xFE, 0x1C },
};

// {F5F2B923-953E-4042-9F95-F3A118E1AFD4}
// `ICoreWebView2DocumentTitleChangedEventHandler`. Its `Invoke` takes
// `(sender, args)` where the args are a bare `IUnknown` — the event carries no
// payload, and the title is read back off the sender.
pub const IID_DocumentTitleChangedHandler: GUID = .{
    .Data1 = 0xF5F2B923,
    .Data2 = 0x953E,
    .Data3 = 0x4042,
    .Data4 = .{ 0x9F, 0x95, 0xF3, 0xA1, 0x18, 0xE1, 0xAF, 0xD4 },
};

// {3C067F9F-5388-4772-8B48-79F7EF1AB37C}
// `ICoreWebView2SourceChangedEventHandler`. Its `Invoke` args carry only
// `IsNewDocument`, which we never read — the source itself is read back off
// the sender. Like every handler IID here, its correctness is PROVEN by the
// live test (the runtime QIs the handler for exactly this IID before ever
// invoking it, so a wrong GUID is an event that never fires).
pub const IID_SourceChangedHandler: GUID = .{
    .Data1 = 0x3C067F9F,
    .Data2 = 0x5388,
    .Data3 = 0x4772,
    .Data4 = .{ 0x8B, 0x48, 0x79, 0xF7, 0xEF, 0x1A, 0xB3, 0x7C },
};

// {79E0AEA4-990B-42D9-AA1D-0FCC2E5BC7F1}
// `ICoreWebView2ProcessFailedEventHandler` (T3107). Its args are
// `ICoreWebView2ProcessFailedEventArgs`. Proven by the live test the same way
// as every handler IID here: a wrong GUID is an event that never fires.
pub const IID_ProcessFailedHandler: GUID = .{
    .Data1 = 0x79E0AEA4,
    .Data2 = 0x990B,
    .Data3 = 0x42D9,
    .Data4 = .{ 0xAA, 0x1D, 0x0F, 0xCC, 0x2E, 0x5B, 0xC7, 0xF1 },
};

// {C79A420C-EFD9-4058-9295-3E8B4BCAB645}
// `ICoreWebView2HistoryChangedEventHandler`. Args are a bare `IUnknown` — the
// event carries no payload; CanGoBack/CanGoForward are read off the sender.
pub const IID_HistoryChangedHandler: GUID = .{
    .Data1 = 0xC79A420C,
    .Data2 = 0xEFD9,
    .Data3 = 0x4058,
    .Data4 = .{ 0x92, 0x95, 0x3E, 0x8B, 0x4B, 0xCA, 0xB6, 0x45 },
};

// {49511172-CC67-4BCA-9923-137112F4C4CC}
// `ICoreWebView2ExecuteScriptCompletedHandler`.
pub const IID_ExecuteScriptCompletedHandler: GUID = .{
    .Data1 = 0x49511172,
    .Data2 = 0xCC67,
    .Data3 = 0x4BCA,
    .Data4 = .{ 0x99, 0x23, 0x13, 0x71, 0x12, 0xF4, 0xC4, 0xCC },
};
// `ICoreWebView2CallDevToolsProtocolMethodCompletedHandler` (T927). Same
// `Invoke(HRESULT, LPCWSTR json)` shape as the one above; production passes
// null for it, and the test harness's press waits on it (`testPressAt`).
pub const IID_CallDevToolsProtocolMethodCompletedHandler: GUID = .{
    .Data1 = 0x5C4889F0,
    .Data2 = 0x5EF6,
    .Data3 = 0x4C5A,
    .Data4 = .{ 0x95, 0x2C, 0xD8, 0xF1, 0xB9, 0x2D, 0x05, 0x74 },
};

// {697E05E9-3D8F-45FA-96F4-8FFE1EDEDAF5}
// `ICoreWebView2CapturePreviewCompletedHandler` (T397). The only handler on
// the box whose `Invoke` takes ONE parameter — the encoded image went into the
// stream we passed in, so all that comes back is whether it worked.
pub const IID_CapturePreviewCompletedHandler: GUID = .{
    .Data1 = 0x697E05E9,
    .Data2 = 0x3D8F,
    .Data3 = 0x45FA,
    .Data4 = .{ 0x96, 0xF4, 0x8F, 0xFE, 0x1E, 0xDE, 0xDA, 0xF5 },
};

// {A0D6DF20-3B92-416D-AA0C-437A9C727857}
// `ICoreWebView2_3` (T3035): `TrySuspend` / `Resume` / `get_IsSuspended`.
pub const IID_ICoreWebView2_3: GUID = .{
    .Data1 = 0xA0D6DF20,
    .Data2 = 0x3B92,
    .Data3 = 0x416D,
    .Data4 = .{ 0xAA, 0x0C, 0x43, 0x7A, 0x9C, 0x72, 0x78, 0x57 },
};

// {517B2D1D-7DAE-4A66-A4F4-10352FFB9518}
// `ICoreWebView2_15` (T4275): the page's favicon - `add_FaviconChanged`,
// `get_FaviconUri`, `GetFavicon`.
pub const IID_ICoreWebView2_15: GUID = .{
    .Data1 = 0x517B2D1D,
    .Data2 = 0x7DAE,
    .Data3 = 0x4A66,
    .Data4 = .{ 0xA4, 0xF4, 0x10, 0x35, 0x2F, 0xFB, 0x95, 0x18 },
};

// {2913DA94-833D-4DE0-8DCA-900FC524A1A4}
// `ICoreWebView2FaviconChangedEventHandler` (T4275): `Invoke(sender, args)`,
// the args a bare `IUnknown`; the icon is asked of the sender.
pub const IID_FaviconChangedHandler: GUID = .{
    .Data1 = 0x2913DA94,
    .Data2 = 0x833D,
    .Data3 = 0x4DE0,
    .Data4 = .{ 0x8D, 0xCA, 0x90, 0x0F, 0xC5, 0x24, 0xA1, 0xA4 },
};

// {A2508329-7DA8-49D7-8C05-FA125E4AEE8D}
// `ICoreWebView2GetFaviconCompletedHandler` (T4275): `Invoke(HRESULT, IStream*)`.
pub const IID_GetFaviconCompletedHandler: GUID = .{
    .Data1 = 0xA2508329,
    .Data2 = 0x7DA8,
    .Data3 = 0x49D7,
    .Data4 = .{ 0x8C, 0x05, 0xFA, 0x12, 0x5E, 0x4A, 0xEE, 0x8D },
};

// {6921F954-79B0-437F-A997-C85811897C68}
// `ICoreWebView2_19` (T3035): `MemoryUsageTargetLevel`.
pub const IID_ICoreWebView2_19: GUID = .{
    .Data1 = 0x6921F954,
    .Data2 = 0x79B0,
    .Data3 = 0x437F,
    .Data4 = .{ 0xA9, 0x97, 0xC8, 0x58, 0x11, 0x89, 0x7C, 0x68 },
};

// {00F206A7-9D17-4605-91F6-4E8E4DE192E3}
// `ICoreWebView2TrySuspendCompletedHandler` (T3035): `Invoke(HRESULT, BOOL)`.
pub const IID_TrySuspendCompletedHandler: GUID = .{
    .Data1 = 0x00F206A7,
    .Data2 = 0x9D17,
    .Data3 = 0x4605,
    .Data4 = .{ 0x91, 0xF6, 0x4E, 0x8E, 0x4D, 0xE1, 0x92, 0xE3 },
};

// {B29C7E28-FA79-41A8-8E44-65811C76DCB2}
// `ICoreWebView2AcceleratorKeyPressedEventHandler` (T394). Registered on the
// CONTROLLER, not the web view — its `Invoke` sender is the controller.
pub const IID_AcceleratorKeyPressedHandler: GUID = .{
    .Data1 = 0xB29C7E28,
    .Data2 = 0xFA79,
    .Data3 = 0x41A8,
    .Data4 = .{ 0x8E, 0x44, 0x65, 0x81, 0x1C, 0x76, 0xDC, 0xB2 },
};

// {05EA24BD-6452-4926-9014-4B82B498135D}
// `ICoreWebView2FocusChangedEventHandler` (T1809): the controller's `GotFocus`
// and `LostFocus` share it. Its `Invoke` takes `(controller, IUnknown args)`,
// and the args carry nothing.
pub const IID_FocusChangedHandler: GUID = .{
    .Data1 = 0x05EA24BD,
    .Data2 = 0x6452,
    .Data3 = 0x4926,
    .Data4 = .{ 0x90, 0x14, 0x4B, 0x82, 0xB4, 0x98, 0x13, 0x5D },
};

// {9F760F8A-FB79-42BE-9990-7B56900FA9C7}
pub const IID_ICoreWebView2AcceleratorKeyPressedEventArgs: GUID = .{
    .Data1 = 0x9F760F8A,
    .Data2 = 0xFB79,
    .Data3 = 0x42BE,
    .Data4 = .{ 0x99, 0x90, 0x7B, 0x56, 0x90, 0x0F, 0xA9, 0xC7 },
};

/// `EventRegistrationToken` (winrt's `eventtoken.h`), the out-parameter every
/// `add_*` writes. We keep no tokens — a handler lives exactly as long as the
/// web view it was added to, and `Close` tears both down — but the slot has to
/// be the right SIZE and the pointer non-null, or the runtime writes eight
/// bytes somewhere we did not intend.
pub const EventRegistrationToken = extern struct { value: i64 = 0 };

// ---------------------------- ICoreWebView2NewWindowRequestedEventArgs
/// The `window.open()` / target=_blank request. All eleven slots are declared
/// as of T163, which needs the four the browser hand-off never did:
/// `put_NewWindow`, `GetDeferral` and `get_WindowFeatures` are how a popup
/// becomes a real ghoztty window.
///
/// **A deferral is a promise, not a convenience.** Taking one and dropping it
/// wedges the requesting page forever — the script's `window.open()` call never
/// returns — so every path that reaches `getDeferral` here owes exactly one
/// `Complete`, on success AND on every failure. `ViewerPane.PopupRequest` is
/// the one owner of that obligation; nothing else in the tree calls this.
pub const ICoreWebView2NewWindowRequestedEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2NewWindowRequestedEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2NewWindowRequestedEventArgs) callconv(.winapi) u32,
        get_Uri: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, *?[*:0]u16) callconv(.winapi) HRESULT,
        put_NewWindow: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, *ICoreWebView2) callconv(.winapi) HRESULT,
        get_NewWindow: *const anyopaque,
        put_Handled: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, BOOL) callconv(.winapi) HRESULT,
        get_Handled: *const anyopaque,
        get_IsUserInitiated: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, *BOOL) callconv(.winapi) HRESULT,
        GetDeferral: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, *?*ICoreWebView2Deferral) callconv(.winapi) HRESULT,
        get_WindowFeatures: *const fn (*ICoreWebView2NewWindowRequestedEventArgs, *?*ICoreWebView2WindowFeatures) callconv(.winapi) HRESULT,
    };

    pub fn addRef(self: *ICoreWebView2NewWindowRequestedEventArgs) void {
        _ = self.vtable.AddRef(self);
    }

    pub fn release(self: *ICoreWebView2NewWindowRequestedEventArgs) void {
        _ = self.vtable.Release(self);
    }

    /// The requested URL. Caller frees it with `CoTaskMemFree`.
    pub fn uriRaw(self: *ICoreWebView2NewWindowRequestedEventArgs) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_Uri(self, &raw))) return null;
        return raw;
    }

    /// "We dealt with it; do not open a WebView2 popup window."
    pub fn setHandled(self: *ICoreWebView2NewWindowRequestedEventArgs, handled: bool) bool {
        return !com.failed(self.vtable.put_Handled(self, if (handled) 1 else 0));
    }

    /// Hand the runtime the web view the popup should BE. It navigates that
    /// view itself — which is the whole point: a view we navigated ourselves
    /// would be a different window as far as the opener is concerned, and
    /// `window.close()` and `window.opener` would both be dead.
    ///
    /// Must be paired with `setHandled(true)`, and (because our view is created
    /// asynchronously) with a deferral.
    pub fn setNewWindow(
        self: *ICoreWebView2NewWindowRequestedEventArgs,
        web: *ICoreWebView2,
    ) bool {
        return !com.failed(self.vtable.put_NewWindow(self, web));
    }

    /// Whether a USER ACTION caused this popup — a click, a keypress on a link
    /// — as opposed to a script calling `window.open()` on its own.
    ///
    /// This is win32's half of Mac's `navigationAction.modifierFlags`: the
    /// modifier that keeps a popup in Ghoztty belongs to the gesture that asked
    /// for the popup, and a scripted `window.open()` has no gesture to read one
    /// off. Without it the Ctrl escape hatch is decided by
    /// `GetAsyncKeyState` alone, which answers for the whole desktop.
    ///
    /// False when the runtime cannot answer: an unreadable gesture is not a
    /// gesture, and the alternative (assuming one) is what routes a background
    /// popup by whatever key happens to be down.
    pub fn isUserInitiated(self: *ICoreWebView2NewWindowRequestedEventArgs) bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_IsUserInitiated(self, &out))) return false;
        return out != 0;
    }

    /// Park the request until `Complete` is called on the returned deferral.
    /// Caller owns the reference and OWES the `Complete`; see the type comment.
    pub fn getDeferral(self: *ICoreWebView2NewWindowRequestedEventArgs) ?*ICoreWebView2Deferral {
        var out: ?*ICoreWebView2Deferral = null;
        if (com.failed(self.vtable.GetDeferral(self, &out))) return null;
        return out;
    }

    /// What the opener asked its window to look like. Caller owns the
    /// reference. Null is not an error — a size the popup did not ask for is
    /// simply a window at the default size.
    pub fn windowFeatures(self: *ICoreWebView2NewWindowRequestedEventArgs) ?*ICoreWebView2WindowFeatures {
        var out: ?*ICoreWebView2WindowFeatures = null;
        if (com.failed(self.vtable.get_WindowFeatures(self, &out))) return null;
        return out;
    }
};

// ---------------------------------------------- ICoreWebView2Deferral

/// A parked event. One slot past `IUnknown`, and it is the whole interface:
/// `Complete` says "the answer I owed you is on the object now, carry on".
///
/// Completing twice is not defined behavior we want to explore, and never
/// completing hangs the page, so exactly one owner holds each of these —
/// `ViewerPane.PopupRequest` for a popup, `ViewerImageDecode.Job` for an image
/// decoded off the GUI thread (T3043) — and completes it on its way out.
pub const ICoreWebView2Deferral = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2Deferral, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2Deferral) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2Deferral) callconv(.winapi) u32,
        Complete: *const fn (*ICoreWebView2Deferral) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2Deferral) void {
        _ = self.vtable.Release(self);
    }

    pub fn complete(self: *ICoreWebView2Deferral) bool {
        return !com.failed(self.vtable.Complete(self));
    }
};

// ----------------------------------------- ICoreWebView2WindowFeatures

/// The `window.open(url, name, "width=600,height=700")` feature string, parsed
/// by the runtime. Ten slots; we read three.
///
/// **`Height` comes before `Width` in this vtable.** That is the interface's
/// own order, not a typo, and it is the single easiest slot pair in the whole
/// file to swap — which is why the live host-floor test reads both back and
/// compares them against a page that deliberately asks for a NON-SQUARE window.
/// A square test page could not tell the two apart.
pub const ICoreWebView2WindowFeatures = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2WindowFeatures, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2WindowFeatures) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2WindowFeatures) callconv(.winapi) u32,
        get_HasPosition: *const anyopaque,
        get_HasSize: *const fn (*ICoreWebView2WindowFeatures, *BOOL) callconv(.winapi) HRESULT,
        get_Left: *const anyopaque,
        get_Top: *const anyopaque,
        get_Height: *const fn (*ICoreWebView2WindowFeatures, *u32) callconv(.winapi) HRESULT,
        get_Width: *const fn (*ICoreWebView2WindowFeatures, *u32) callconv(.winapi) HRESULT,
        get_ShouldDisplayMenuBar: *const anyopaque,
        get_ShouldDisplayStatus: *const anyopaque,
        get_ShouldDisplayToolbar: *const anyopaque,
        get_ShouldDisplayScrollBars: *const anyopaque,
    };

    pub fn release(self: *ICoreWebView2WindowFeatures) void {
        _ = self.vtable.Release(self);
    }

    /// Whether the opener named a size at all. False ⇒ the width/height slots
    /// below are meaningless, not zero.
    pub fn hasSize(self: *ICoreWebView2WindowFeatures) bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_HasSize(self, &out))) return false;
        return out != 0;
    }

    /// CSS pixels. Zero on failure, which `viewer_popup.requestedSize` reads as
    /// "asked for nothing usable".
    pub fn width(self: *ICoreWebView2WindowFeatures) u32 {
        var out: u32 = 0;
        if (com.failed(self.vtable.get_Width(self, &out))) return 0;
        return out;
    }

    pub fn height(self: *ICoreWebView2WindowFeatures) u32 {
        var out: u32 = 0;
        if (com.failed(self.vtable.get_Height(self, &out))) return 0;
        return out;
    }
};

// ------------------------- ICoreWebView2WebMessageReceivedEventArgs

/// What `window.chrome.webview.postMessage(obj)` arrives as. Six slots, all
/// declared because there are so few.
///
/// `get_WebMessageAsJson` is the one T375 calls, and the choice matters:
/// `TryGetWebMessageAsString` fails outright unless the page posted a bare
/// string, and every message the shared viewer JS posts is an OBJECT. The JSON
/// it returns is the same shape Mac's `WKScriptMessage.body` dictionary carries,
/// which is what lets `viewer_bridge.parse` be a straight port of
/// `handleTOCMessage` rather than a second protocol.
pub const ICoreWebView2WebMessageReceivedEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2WebMessageReceivedEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2WebMessageReceivedEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2WebMessageReceivedEventArgs) callconv(.winapi) u32,
        get_Source: *const fn (*ICoreWebView2WebMessageReceivedEventArgs, *?[*:0]u16) callconv(.winapi) HRESULT,
        get_WebMessageAsJson: *const fn (*ICoreWebView2WebMessageReceivedEventArgs, *?[*:0]u16) callconv(.winapi) HRESULT,
        TryGetWebMessageAsString: *const anyopaque,
    };

    /// The message, as JSON. Caller frees it with `CoTaskMemFree`.
    pub fn jsonRaw(self: *ICoreWebView2WebMessageReceivedEventArgs) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_WebMessageAsJson(self, &raw))) return null;
        return raw;
    }

    /// The URI of the document that posted it. Caller frees it with
    /// `CoTaskMemFree`.
    pub fn sourceRaw(self: *ICoreWebView2WebMessageReceivedEventArgs) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_Source(self, &raw))) return null;
        return raw;
    }
};

// ------------------------------------------------------------------ IStream

/// `IStream`, the only shape `CreateWebResourceResponse` accepts for a
/// response body. Declared here rather than in `win32.zig` because this is the
/// only thing on the box that needs one, and it exists purely to hand bytes to
/// the browser process.
///
/// Fourteen slots: `IUnknown`, then `ISequentialStream`'s `Read`/`Write`, then
/// `IStream`'s own nine. Only `Write`, `Seek`, `SetSize` and `Release` are
/// called.
pub const IStream = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*IStream, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*IStream) callconv(.winapi) u32,
        Release: *const fn (*IStream) callconv(.winapi) u32,
        Read: *const anyopaque,
        Write: *const fn (*IStream, [*]const u8, u32, ?*u32) callconv(.winapi) HRESULT,
        /// `(LARGE_INTEGER move, DWORD origin, ULARGE_INTEGER *newPosition)`.
        /// The 64-bit displacement is a single register under the x64 ABI.
        Seek: *const fn (*IStream, i64, u32, ?*u64) callconv(.winapi) HRESULT,
        /// `(ULARGE_INTEGER newSize)`, one register under the x64 ABI.
        SetSize: *const fn (*IStream, u64) callconv(.winapi) HRESULT,
        CopyTo: *const anyopaque,
        Commit: *const anyopaque,
        Revert: *const anyopaque,
        LockRegion: *const anyopaque,
        UnlockRegion: *const anyopaque,
        Stat: *const anyopaque,
        Clone: *const anyopaque,
    };

    /// `STREAM_SEEK_SET`.
    pub const seek_set: u32 = 0;

    pub fn release(self: *IStream) void {
        _ = self.vtable.Release(self);
    }

    /// Append `bytes`. Partial writes are a failure here: a truncated response
    /// body renders as a corrupt page, which is worse than no page.
    pub fn writeAll(self: *IStream, bytes: []const u8) bool {
        if (bytes.len == 0) return true;
        if (bytes.len > std.math.maxInt(u32)) return false;
        var written: u32 = 0;
        if (com.failed(self.vtable.Write(self, bytes.ptr, @intCast(bytes.len), &written))) return false;
        return written == bytes.len;
    }

    /// Trim (or grow) the stream to exactly `len` bytes. A stream made over an
    /// existing HGLOBAL starts at `GlobalSize`, which the heap may round up,
    /// and the browser would read the slack as part of the body (T3043).
    pub fn setSize(self: *IStream, len: u64) bool {
        return !com.failed(self.vtable.SetSize(self, len));
    }

    /// Rewind to the start. Non-optional: `CreateStreamOnHGlobal` leaves the
    /// seek pointer where `Write` left it — at the END — and a response whose
    /// stream starts there is a zero-byte body that reports success.
    pub fn rewind(self: *IStream) bool {
        return !com.failed(self.vtable.Seek(self, 0, seek_set, null));
    }

    /// `STREAM_SEEK_CUR`.
    pub const seek_cur: u32 = 1;

    /// The seek pointer, without moving it; null on failure. A stream the
    /// runtime has just written leaves it at the END, so this is the length
    /// of what was written (T3050).
    pub fn position(self: *IStream) ?u64 {
        var pos: u64 = 0;
        if (com.failed(self.vtable.Seek(self, 0, seek_cur, &pos))) return null;
        return pos;
    }
};

// ------------------------------------------ ICoreWebView2WebResourceRequest

/// The request being intercepted. We read the URI and, since T1580, the
/// headers — a media element's `Range` is what makes a video seekable. The
/// template itself only ever issues GETs for its own origin.
pub const ICoreWebView2WebResourceRequest = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2WebResourceRequest, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2WebResourceRequest) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2WebResourceRequest) callconv(.winapi) u32,
        get_Uri: *const fn (*ICoreWebView2WebResourceRequest, *?[*:0]u16) callconv(.winapi) HRESULT,
        put_Uri: *const anyopaque,
        get_Method: *const anyopaque,
        put_Method: *const anyopaque,
        get_Content: *const anyopaque,
        put_Content: *const anyopaque,
        get_Headers: *const fn (*ICoreWebView2WebResourceRequest, *?*ICoreWebView2HttpRequestHeaders) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2WebResourceRequest) void {
        _ = self.vtable.Release(self);
    }

    /// The requested URL. Caller frees it with `CoTaskMemFree`.
    pub fn uriRaw(self: *ICoreWebView2WebResourceRequest) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_Uri(self, &raw))) return null;
        return raw;
    }

    /// The request's header collection. Caller owns the reference.
    pub fn headers(self: *ICoreWebView2WebResourceRequest) ?*ICoreWebView2HttpRequestHeaders {
        var out: ?*ICoreWebView2HttpRequestHeaders = null;
        if (com.failed(self.vtable.get_Headers(self, &out))) return null;
        return out;
    }
};

// ------------------------------------------ ICoreWebView2HttpRequestHeaders

/// The headers of an intercepted request (T1580). Read-only use: `Contains`
/// then `GetHeader`, because `GetHeader` on an absent name is an error HRESULT
/// and the common case — no `Range` at all — should not look like one.
///
/// Nine slots: `IUnknown`, then `GetHeader`, `GetHeaders`, `Contains`,
/// `SetHeader`, `RemoveHeader`, `GetIterator`.
pub const ICoreWebView2HttpRequestHeaders = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2HttpRequestHeaders, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2HttpRequestHeaders) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2HttpRequestHeaders) callconv(.winapi) u32,
        GetHeader: *const fn (*ICoreWebView2HttpRequestHeaders, [*:0]const u16, *?[*:0]u16) callconv(.winapi) HRESULT,
        GetHeaders: *const anyopaque,
        Contains: *const fn (*ICoreWebView2HttpRequestHeaders, [*:0]const u16, *i32) callconv(.winapi) HRESULT,
        SetHeader: *const anyopaque,
        RemoveHeader: *const anyopaque,
        GetIterator: *const anyopaque,
    };

    pub fn release(self: *ICoreWebView2HttpRequestHeaders) void {
        _ = self.vtable.Release(self);
    }

    /// The value of `name`, or null when the request does not carry it.
    /// Caller frees a non-null result with `CoTaskMemFree`.
    pub fn valueRaw(self: *ICoreWebView2HttpRequestHeaders, name: [*:0]const u16) ?[*:0]u16 {
        var has: i32 = 0;
        if (com.failed(self.vtable.Contains(self, name, &has)) or has == 0) return null;
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.GetHeader(self, name, &raw))) return null;
        return raw;
    }
};

// ----------------------------------------- ICoreWebView2WebResourceResponse

/// A response we built with `ICoreWebView2Environment::CreateWebResourceResponse`
/// and are about to hand back. Nothing is read off it; it is carried from the
/// factory to `put_Response` and released.
pub const ICoreWebView2WebResourceResponse = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2WebResourceResponse, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2WebResourceResponse) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2WebResourceResponse) callconv(.winapi) u32,
        get_Content: *const anyopaque,
        put_Content: *const anyopaque,
        get_Headers: *const anyopaque,
        get_StatusCode: *const anyopaque,
        put_StatusCode: *const anyopaque,
        get_ReasonPhrase: *const anyopaque,
        put_ReasonPhrase: *const anyopaque,
    };

    pub fn release(self: *ICoreWebView2WebResourceResponse) void {
        _ = self.vtable.Release(self);
    }
};

// ------------------------------- ICoreWebView2WebResourceRequestedEventArgs

/// One intercepted request. Answered synchronously everywhere but one place:
/// the image viewer's `wic` route decodes a HEIC/TIFF on a worker (T3043), so
/// it parks the request on `GetDeferral` and answers from the completion.
pub const ICoreWebView2WebResourceRequestedEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2WebResourceRequestedEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2WebResourceRequestedEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2WebResourceRequestedEventArgs) callconv(.winapi) u32,
        get_Request: *const fn (*ICoreWebView2WebResourceRequestedEventArgs, *?*ICoreWebView2WebResourceRequest) callconv(.winapi) HRESULT,
        get_Response: *const anyopaque,
        put_Response: *const fn (*ICoreWebView2WebResourceRequestedEventArgs, *ICoreWebView2WebResourceResponse) callconv(.winapi) HRESULT,
        GetDeferral: *const fn (*ICoreWebView2WebResourceRequestedEventArgs, *?*ICoreWebView2Deferral) callconv(.winapi) HRESULT,
        get_ResourceContext: *const anyopaque,
    };

    pub fn addRef(self: *ICoreWebView2WebResourceRequestedEventArgs) void {
        _ = self.vtable.AddRef(self);
    }

    pub fn release(self: *ICoreWebView2WebResourceRequestedEventArgs) void {
        _ = self.vtable.Release(self);
    }

    /// Park the request until the deferral is completed. Caller owns the
    /// deferral and owes exactly one `complete`; null when the runtime
    /// refuses, and the caller then answers synchronously.
    pub fn getDeferral(self: *ICoreWebView2WebResourceRequestedEventArgs) ?*ICoreWebView2Deferral {
        var out: ?*ICoreWebView2Deferral = null;
        if (com.failed(self.vtable.GetDeferral(self, &out))) return null;
        return out;
    }

    /// The request. Caller owns the reference.
    pub fn request(self: *ICoreWebView2WebResourceRequestedEventArgs) ?*ICoreWebView2WebResourceRequest {
        var out: ?*ICoreWebView2WebResourceRequest = null;
        if (com.failed(self.vtable.get_Request(self, &out))) return null;
        return out;
    }

    /// Answer the request ourselves. Leaving this unset lets the request go to
    /// the network, which for our synthetic origin means a DNS failure.
    pub fn setResponse(
        self: *ICoreWebView2WebResourceRequestedEventArgs,
        response: *ICoreWebView2WebResourceResponse,
    ) bool {
        return !com.failed(self.vtable.put_Response(self, response));
    }
};

// --------------------------------- ICoreWebView2NavigationStartingEventArgs

/// `COREWEBVIEW2_NAVIGATION_KIND` (T392): what KIND of navigation is starting.
/// Lives on the Args3 revision; `viewer_content.NavKind` is its COM-free twin.
pub const NavigationKind = enum(i32) {
    reload = 0,
    back_or_forward = 1,
    new_document = 2,
    _,
};

/// A top-level navigation about to happen — the interception point link
/// routing lives on (T392). Ten slots; four are read/written: the URI, the
/// two provenance bits, and `put_Cancel`, which is what makes this event a
/// POLICY rather than a notification.
pub const ICoreWebView2NavigationStartingEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2NavigationStartingEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2NavigationStartingEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2NavigationStartingEventArgs) callconv(.winapi) u32,
        get_Uri: *const fn (*ICoreWebView2NavigationStartingEventArgs, *?[*:0]u16) callconv(.winapi) HRESULT,
        get_IsUserInitiated: *const fn (*ICoreWebView2NavigationStartingEventArgs, *BOOL) callconv(.winapi) HRESULT,
        get_IsRedirected: *const fn (*ICoreWebView2NavigationStartingEventArgs, *BOOL) callconv(.winapi) HRESULT,
        get_RequestHeaders: *const anyopaque,
        get_Cancel: *const anyopaque,
        put_Cancel: *const fn (*ICoreWebView2NavigationStartingEventArgs, BOOL) callconv(.winapi) HRESULT,
        get_NavigationId: *const fn (*ICoreWebView2NavigationStartingEventArgs, *u64) callconv(.winapi) HRESULT,
    };

    /// The browser's id for this navigation: the same one in its starting and
    /// completed events (T4674).
    pub fn navigationId(self: *ICoreWebView2NavigationStartingEventArgs) ?u64 {
        var out: u64 = 0;
        if (com.failed(self.vtable.get_NavigationId(self, &out))) return null;
        return out;
    }

    /// Where the navigation is going. Caller frees it with `CoTaskMemFree`.
    pub fn uriRaw(self: *ICoreWebView2NavigationStartingEventArgs) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_Uri(self, &raw))) return null;
        return raw;
    }

    pub fn isUserInitiated(self: *ICoreWebView2NavigationStartingEventArgs) bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_IsUserInitiated(self, &out))) return false;
        return out != 0;
    }

    pub fn isRedirected(self: *ICoreWebView2NavigationStartingEventArgs) bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_IsRedirected(self, &out))) return false;
        return out != 0;
    }

    /// "Do not perform this navigation." The routed replacement (a browser, a
    /// split, a default app) is the handler's business, not the runtime's.
    pub fn setCancel(self: *ICoreWebView2NavigationStartingEventArgs, cancel: bool) bool {
        return !com.failed(self.vtable.put_Cancel(self, if (cancel) 1 else 0));
    }

    /// The Args3 view of this object, or null on a runtime that predates it.
    /// Caller owns the reference.
    pub fn queryArgs3(
        self: *ICoreWebView2NavigationStartingEventArgs,
    ) ?*ICoreWebView2NavigationStartingEventArgs3 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(
            self,
            &IID_ICoreWebView2NavigationStartingEventArgs3,
            &out,
        ))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }
};

/// The Args3 revision: the base ten slots, Args2's ancestor pair, then
/// `get_NavigationKind` — the one slot this exists for, because the KIND is
/// what separates a link activation from the pane's own reloads and history
/// walks (`viewer_content.routesAsLink`).
pub const ICoreWebView2NavigationStartingEventArgs3 = extern struct {
    vtable: *const Vtbl,

    /// Slots 3..9: the base interface's members past `IUnknown`.
    pub const base_slots = 7;
    /// Slots 10..11: Args2's `get_`/`put_AdditionalAllowedFrameAncestors`.
    pub const args2_slots = 2;

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2NavigationStartingEventArgs3, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2NavigationStartingEventArgs3) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2NavigationStartingEventArgs3) callconv(.winapi) u32,
        base: [base_slots]*const anyopaque,
        args2: [args2_slots]*const anyopaque,
        get_NavigationKind: *const fn (*ICoreWebView2NavigationStartingEventArgs3, *NavigationKind) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2NavigationStartingEventArgs3) void {
        _ = self.vtable.Release(self);
    }

    pub fn navigationKind(self: *ICoreWebView2NavigationStartingEventArgs3) ?NavigationKind {
        var out: NavigationKind = .new_document;
        if (com.failed(self.vtable.get_NavigationKind(self, &out))) return null;
        return out;
    }
};

// -------------------------------- ICoreWebView2NavigationCompletedEventArgs

/// Whether the navigation that just finished actually loaded. Three slots
/// past `IUnknown`; only the first is read, because the file content injection
/// must not run on a page that failed to load.
pub const ICoreWebView2NavigationCompletedEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2NavigationCompletedEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2NavigationCompletedEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2NavigationCompletedEventArgs) callconv(.winapi) u32,
        get_IsSuccess: *const fn (*ICoreWebView2NavigationCompletedEventArgs, *BOOL) callconv(.winapi) HRESULT,
        get_WebErrorStatus: *const fn (*ICoreWebView2NavigationCompletedEventArgs, *u32) callconv(.winapi) HRESULT,
        get_NavigationId: *const fn (*ICoreWebView2NavigationCompletedEventArgs, *u64) callconv(.winapi) HRESULT,
    };

    /// The browser's id for this navigation: the same one in its starting and
    /// completed events (T4674).
    pub fn navigationId(self: *ICoreWebView2NavigationCompletedEventArgs) ?u64 {
        var out: u64 = 0;
        if (com.failed(self.vtable.get_NavigationId(self, &out))) return null;
        return out;
    }

    pub fn isSuccess(self: *ICoreWebView2NavigationCompletedEventArgs) bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_IsSuccess(self, &out))) return false;
        return out != 0;
    }

    /// WHY a failed navigation failed (`COREWEBVIEW2_WEB_ERROR_STATUS`, as
    /// its raw ordinal). Read for the log line alone: a navigation aborted
    /// by a newer one is routine, a genuine load failure is a defect, and a
    /// warn that cannot tell them apart sent T159's first live run chasing
    /// the wrong one.
    pub fn webErrorStatus(self: *ICoreWebView2NavigationCompletedEventArgs) ?u32 {
        var out: u32 = 0;
        if (com.failed(self.vtable.get_WebErrorStatus(self, &out))) return null;
        return out;
    }
};

/// `ICoreWebView2ProcessFailedEventArgs` (T3107). Only the kind is read: it is
/// what decides between reloading the page (a renderer died or hung) and
/// giving up on the controller (the browser process died under it).
pub const ICoreWebView2ProcessFailedEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2ProcessFailedEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2ProcessFailedEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2ProcessFailedEventArgs) callconv(.winapi) u32,
        get_ProcessFailedKind: *const fn (*ICoreWebView2ProcessFailedEventArgs, *u32) callconv(.winapi) HRESULT,
    };

    /// `COREWEBVIEW2_PROCESS_FAILED_KIND` as its raw ordinal, or null when
    /// the runtime would not say.
    pub fn kind(self: *ICoreWebView2ProcessFailedEventArgs) ?u32 {
        var out: u32 = 0;
        if (com.failed(self.vtable.get_ProcessFailedKind(self, &out))) return null;
        return out;
    }
};

// ------------------------------------------------------- ICoreWebView2Profile

/// The per-profile settings object. We reach it only for
/// `put_PreferredColorScheme`, which is what drives the page's
/// `prefers-color-scheme` (T90a design §14) — 10 slots, all of them declared
/// because there are so few.
pub const ICoreWebView2Profile = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2Profile, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2Profile) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2Profile) callconv(.winapi) u32,
        get_ProfileName: *const anyopaque,
        get_IsInPrivateModeEnabled: *const anyopaque,
        get_ProfilePath: *const anyopaque,
        get_DefaultDownloadFolderPath: *const anyopaque,
        put_DefaultDownloadFolderPath: *const anyopaque,
        get_PreferredColorScheme: *const fn (*ICoreWebView2Profile, *PreferredColorScheme) callconv(.winapi) HRESULT,
        put_PreferredColorScheme: *const fn (*ICoreWebView2Profile, PreferredColorScheme) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2Profile) void {
        _ = self.vtable.Release(self);
    }

    pub fn setPreferredColorScheme(self: *ICoreWebView2Profile, scheme: PreferredColorScheme) bool {
        return !com.failed(self.vtable.put_PreferredColorScheme(self, scheme));
    }

    pub fn preferredColorScheme(self: *ICoreWebView2Profile) ?PreferredColorScheme {
        var out: PreferredColorScheme = .auto;
        if (com.failed(self.vtable.get_PreferredColorScheme(self, &out))) return null;
        return out;
    }
};

// ------------------------------------------------------------ ICoreWebView2

/// The web view itself. T373 needed exactly one thing from it — a
/// `QueryInterface` to `ICoreWebView2_13` for the profile — and declared only
/// `IUnknown`. T374 added the two slots web mode calls: `Navigate` (slot 5) and
/// `add_NewWindowRequested` (slot 44). T375 adds the bridge's two:
/// `AddScriptToExecuteOnDocumentCreated` (slot 27) and
/// `add_WebMessageReceived` (slot 34), which is why what used to be one
/// 38-slot opaque block is now three shorter ones.
///
/// Declaring 60 slots of an interface that has 61 is safe and deliberate: the
/// vtable pointer is the runtime's, we only ever index the ones named here,
/// and a slot that is not declared cannot be called by mistake. The ones we do
/// not call are opaque — individually where a named neighbor makes the
/// position readable, and as one length-only block where there are dozens in a
/// row (`ICoreWebView2_13`'s rule, applied here).
///
/// T90e added the four file-mode slots — `add_NavigationCompleted` (15),
/// `ExecuteScript` (29), `add_WebResourceRequested` (55) and
/// `AddWebResourceRequestedFilter` (57) — which is why the opaque runs are
/// shorter again. T390 added `+reload`'s two: `Reload` (31) and
/// `CallDevToolsProtocolMethod` (36), T383 the title pair
/// `add_DocumentTitleChanged` (46) and `get_DocumentTitle` (48), and T392 the
/// link-routing interception `add_NavigationStarting` (7), and T163 the
/// popup-adoption `add_WindowCloseRequested` (59), which is the last slot the
/// declaration reaches. Every block's LENGTH is what holds the named slots in
/// place, and `@offsetOf` asserts all of them at the bottom of this file.
pub const ICoreWebView2 = extern struct {
    vtable: *const Vtbl,

    /// Slots 8..10: `remove_NavigationStarting` through
    /// `remove_ContentLoading`.
    pub const post_nav_starting_slots = 3;
    /// Slot 12: `remove_SourceChanged`.
    pub const remove_source_slots = 1;
    /// Slot 14: `remove_HistoryChanged`.
    pub const remove_history_slots = 1;
    /// Slots 16..24: `remove_NavigationCompleted` through
    /// `remove_PermissionRequested`.
    pub const post_nav_slots = 9;
    /// Slot 26: `remove_ProcessFailed`.
    pub const remove_process_failed_slots = 1;
    /// Slot 28: `RemoveScriptToExecuteOnDocumentCreated`.
    pub const remove_script_slots = 1;
    /// `COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT`.
    pub const CaptureFormat = enum(u32) { png = 0, jpeg = 1 };
    /// Slot 35: `remove_WebMessageReceived`.
    pub const remove_message_slots = 1;
    /// Slots 42..43: `GetDevToolsProtocolEventReceiver`, `Stop`.
    pub const post_forward_slots = 2;
    /// Slot 45: `remove_NewWindowRequested`.
    pub const remove_new_window_slots = 1;
    /// Slot 47: `remove_DocumentTitleChanged`.
    pub const remove_title_slots = 1;
    /// Slots 49..54: `AddHostObjectToScript` through
    /// `get_ContainsFullScreenElement`.
    pub const post_title_slots = 6;
    /// Slot 56: `remove_WebResourceRequested`.
    pub const remove_resource_slots = 1;
    /// Slot 58: `RemoveWebResourceRequestedFilter`.
    pub const remove_resource_filter_slots = 1;

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2) callconv(.winapi) u32,
        get_Settings: *const anyopaque,
        get_Source: *const fn (*ICoreWebView2, *?[*:0]u16) callconv(.winapi) HRESULT,
        Navigate: *const fn (*ICoreWebView2, [*:0]const u16) callconv(.winapi) HRESULT,
        /// Slot 6. Load a document from a string rather than from a URI — how
        /// the feedback composer's own page gets in (T934). The string is a
        /// whole HTML document and the runtime copies it; the resulting page
        /// has an opaque origin, which is exactly right for chrome we author.
        NavigateToString: *const fn (*ICoreWebView2, [*:0]const u16) callconv(.winapi) HRESULT,
        add_NavigationStarting: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        post_nav_starting: [post_nav_starting_slots]*const anyopaque,
        add_SourceChanged: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_source: [remove_source_slots]*const anyopaque,
        add_HistoryChanged: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_history: [remove_history_slots]*const anyopaque,
        add_NavigationCompleted: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        post_nav: [post_nav_slots]*const anyopaque,
        /// Slot 25 (T3107). A process the page depends on died or hung: the
        /// renderer (the pane goes blank), or the browser process itself (the
        /// controller is gone).
        add_ProcessFailed: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_process_failed: [remove_process_failed_slots]*const anyopaque,
        AddScriptToExecuteOnDocumentCreated: *const fn (*ICoreWebView2, [*:0]const u16, *anyopaque) callconv(.winapi) HRESULT,
        remove_script: [remove_script_slots]*const anyopaque,
        ExecuteScript: *const fn (*ICoreWebView2, [*:0]const u16, ?*anyopaque) callconv(.winapi) HRESULT,
        CapturePreview: *const fn (
            *ICoreWebView2,
            CaptureFormat,
            *IStream,
            *anyopaque,
        ) callconv(.winapi) HRESULT,
        Reload: *const fn (*ICoreWebView2) callconv(.winapi) HRESULT,
        /// Slot 32. Post a JSON payload DOWN to the page, where it arrives as
        /// the already-parsed `event.data` of a `chrome.webview` message — the
        /// other direction of `add_WebMessageReceived` (T934).
        PostWebMessageAsJson: *const fn (*ICoreWebView2, [*:0]const u16) callconv(.winapi) HRESULT,
        /// Slot 33. The same, as a bare string.
        PostWebMessageAsString: *const anyopaque,
        add_WebMessageReceived: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_message: [remove_message_slots]*const anyopaque,
        CallDevToolsProtocolMethod: *const fn (
            *ICoreWebView2,
            [*:0]const u16,
            [*:0]const u16,
            ?*anyopaque,
        ) callconv(.winapi) HRESULT,
        /// Slot 37. The pid of the browser process this web view's whole
        /// environment runs in (T3115: the live test kills it).
        get_BrowserProcessId: *const fn (*ICoreWebView2, *u32) callconv(.winapi) HRESULT,
        get_CanGoBack: *const fn (*ICoreWebView2, *BOOL) callconv(.winapi) HRESULT,
        get_CanGoForward: *const fn (*ICoreWebView2, *BOOL) callconv(.winapi) HRESULT,
        GoBack: *const fn (*ICoreWebView2) callconv(.winapi) HRESULT,
        GoForward: *const fn (*ICoreWebView2) callconv(.winapi) HRESULT,
        post_forward: [post_forward_slots]*const anyopaque,
        add_NewWindowRequested: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_new_window: [remove_new_window_slots]*const anyopaque,
        add_DocumentTitleChanged: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_title: [remove_title_slots]*const anyopaque,
        get_DocumentTitle: *const fn (*ICoreWebView2, *?[*:0]u16) callconv(.winapi) HRESULT,
        post_title: [post_title_slots]*const anyopaque,
        add_WebResourceRequested: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_resource: [remove_resource_slots]*const anyopaque,
        AddWebResourceRequestedFilter: *const fn (*ICoreWebView2, [*:0]const u16, WebResourceContext) callconv(.winapi) HRESULT,
        remove_resource_filter: [remove_resource_filter_slots]*const anyopaque,
        add_WindowCloseRequested: *const fn (*ICoreWebView2, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2) void {
        _ = self.vtable.Release(self);
    }

    /// Point the view at `uri`. Asynchronous: success means the navigation
    /// STARTED, and the page arrives later on the message loop.
    pub fn navigate(self: *ICoreWebView2, uri: [*:0]const u16) bool {
        return !com.failed(self.vtable.Navigate(self, uri));
    }

    /// Load `html` as this view's document (T934). Asynchronous like
    /// `navigate`: success means the load STARTED. The runtime caps the string
    /// at 2 MB, which the composer's own page is three orders of magnitude
    /// under.
    pub fn navigateToString(self: *ICoreWebView2, html: [*:0]const u16) bool {
        return !com.failed(self.vtable.NavigateToString(self, html));
    }

    /// Post `json` to the page as a `chrome.webview` message. The payload must
    /// be valid JSON — the runtime rejects anything else, which is why every
    /// caller here builds it with `std.json.Stringify` rather than by hand.
    pub fn postWebMessageAsJson(self: *ICoreWebView2, json: [*:0]const u16) bool {
        return !com.failed(self.vtable.PostWebMessageAsJson(self, json));
    }

    /// Encode the view's current visual into `stream` and call `handler` when
    /// the bytes are all there (T397). Asynchronous, like `Navigate`: success
    /// means the capture STARTED. The runtime writes an encoded IMAGE, not raw
    /// pixels — there is no size parameter and no bitmap variant, which is why
    /// the win32 hero thumbnail costs a PNG round trip where Mac's
    /// `WKWebView.takeSnapshot` hands back a bitmap directly.
    pub fn capturePreview(
        self: *ICoreWebView2,
        format: CaptureFormat,
        stream: *IStream,
        handler: *anyopaque,
    ) bool {
        return !com.failed(self.vtable.CapturePreview(self, format, stream, handler));
    }

    /// Where the view actually IS — the browser's answer, not ours. Caller
    /// frees it with `CoTaskMemFree`. This is what makes `navigate` verifiable:
    /// a `Navigate` at the wrong vtable slot can still return `S_OK`, and only
    /// reading the source back proves the page moved.
    pub fn sourceRaw(self: *ICoreWebView2) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_Source(self, &raw))) return null;
        return raw;
    }

    /// Subscribe to the Source property changing — every top-level document
    /// change, including back/forward and same-document moves. The win32
    /// analog of Mac's KVO on `webView.url`: what keeps the address field and
    /// the pane's mode honest about where the view actually IS (T159).
    pub fn addSourceChanged(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_SourceChanged(self, handler, &token));
    }

    /// Subscribe to the joint back/forward list changing — the runtime's own
    /// "re-read CanGoBack/CanGoForward now" signal (T159).
    pub fn addHistoryChanged(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_HistoryChanged(self, handler, &token));
    }

    /// Whether there is a page to go Back to. Null on failure — which the
    /// caller treats as false, a disabled button being the honest degrade.
    pub fn canGoBack(self: *ICoreWebView2) ?bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_CanGoBack(self, &out))) return null;
        return out != 0;
    }

    pub fn canGoForward(self: *ICoreWebView2) ?bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_CanGoForward(self, &out))) return null;
        return out != 0;
    }

    /// Navigate one entry back in this view's own history. A no-op (S_OK)
    /// when there is nowhere to go, per the API contract.
    pub fn goBack(self: *ICoreWebView2) bool {
        return !com.failed(self.vtable.GoBack(self));
    }

    pub fn goForward(self: *ICoreWebView2) bool {
        return !com.failed(self.vtable.GoForward(self));
    }

    /// Subscribe to `window.open()` / target=_blank. `handler` is one of OUR
    /// objects (a `com.Callback` instantiation), so it is typed as the opaque
    /// pointer COM needs and nothing more — same rule as
    /// `CreateCoreWebView2Controller`.
    pub fn addNewWindowRequested(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_NewWindowRequested(self, handler, &token));
    }

    /// Subscribe to the page calling `window.close()` — Mac's
    /// `webViewDidClose` (T163). Chromium only honors the call on a window it
    /// opened by script, so on a pane the user opened this simply never fires;
    /// it is registered on every viewer anyway, because that is what makes the
    /// popup path need no special case.
    pub fn addWindowCloseRequested(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_WindowCloseRequested(self, handler, &token));
    }

    /// Subscribe to `document.title` changing — including the title a page
    /// carries when it first loads, which arrives as a change from the empty
    /// string. This is the ONLY way a viewer learns a website's name; there is
    /// no "the load finished, go read the title" moment that beats it, because
    /// a page can retitle itself long after `NavigationCompleted`.
    pub fn addDocumentTitleChanged(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_DocumentTitleChanged(self, handler, &token));
    }

    /// The page's current `document.title`. Caller frees it with
    /// `CoTaskMemFree`, like every other string the runtime hands back.
    pub fn documentTitleRaw(self: *ICoreWebView2) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_DocumentTitle(self, &raw))) return null;
        return raw;
    }

    /// Run `js` at document-created time in every page this view loads, from
    /// the next navigation on (design P2). `handler` is one of OUR objects and
    /// is NOT optional: the runtime dereferences it to report the script id.
    ///
    /// Success here means "the request was accepted", not "the script is
    /// installed" — the completed handler is what says that, and a navigation
    /// started before it fires may load without the script.
    pub fn addScriptToExecuteOnDocumentCreated(
        self: *ICoreWebView2,
        js: [*:0]const u16,
        handler: *anyopaque,
    ) bool {
        return !com.failed(self.vtable.AddScriptToExecuteOnDocumentCreated(self, js, handler));
    }

    /// Subscribe to `window.chrome.webview.postMessage` (design P1).
    pub fn addWebMessageReceived(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_WebMessageReceived(self, handler, &token));
    }

    /// Subscribe to "a top-level navigation is about to start" — the policy
    /// point where file-mode link routing cancels and redirects (T392, Mac's
    /// `decidePolicyFor`).
    pub fn addNavigationStarting(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_NavigationStarting(self, handler, &token));
    }

    /// Subscribe to "a navigation finished". File mode injects the viewed
    /// file's content from here: the page's `window.__viewer` API does not
    /// exist until its own script has run.
    pub fn addProcessFailed(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_ProcessFailed(self, handler, &token));
    }

    pub fn addNavigationCompleted(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_NavigationCompleted(self, handler, &token));
    }

    /// Subscribe to intercepted resource requests. Only requests matching a
    /// filter added by `addWebResourceRequestedFilter` are delivered — with no
    /// filter the event never fires, which is a silent no-op rather than an
    /// error, so the two calls belong together.
    pub fn addWebResourceRequested(self: *ICoreWebView2, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_WebResourceRequested(self, handler, &token));
    }

    /// Ask for `uri` (a `*` wildcard pattern) to be routed to the handler.
    pub fn addWebResourceRequestedFilter(
        self: *ICoreWebView2,
        uri: [*:0]const u16,
        context: WebResourceContext,
    ) bool {
        return !com.failed(self.vtable.AddWebResourceRequestedFilter(self, uri, context));
    }

    /// Run `js` in the current document. Asynchronous; `handler` may be null
    /// when the result and the failure are both uninteresting.
    pub fn executeScript(self: *ICoreWebView2, js: [*:0]const u16, handler: ?*anyopaque) bool {
        return !com.failed(self.vtable.ExecuteScript(self, js, handler));
    }

    /// A NORMAL reload — the browser revalidates and may serve its cache. Kept
    /// as the FALLBACK for `callDevToolsProtocolMethod` (design P8) rather than
    /// as the reload: `+reload` exists to pick up changes at the origin, and a
    /// cache hit is a wrong answer that is indistinguishable from a right one.
    pub fn reload(self: *ICoreWebView2) bool {
        return !com.failed(self.vtable.Reload(self));
    }

    /// The browser process's pid (T3115), or null when the runtime will not
    /// say (a web view whose browser is already gone).
    pub fn browserProcessId(self: *ICoreWebView2) ?u32 {
        var pid: u32 = 0;
        if (com.failed(self.vtable.get_BrowserProcessId(self, &pid)) or pid == 0) return null;
        return pid;
    }

    /// Call one Chrome DevTools Protocol method (`Page.reload`, …) with its
    /// parameters as a JSON object. Asynchronous, and `handler` is optional the
    /// way `ExecuteScript`'s is — every caller here wants the side effect, not
    /// the return object.
    ///
    /// A failed HRESULT means the CALL was refused (an unknown method, a
    /// malformed parameter object); it is the caller's cue to fall back.
    pub fn callDevToolsProtocolMethod(
        self: *ICoreWebView2,
        method: [*:0]const u16,
        params_json: [*:0]const u16,
        handler: ?*anyopaque,
    ) bool {
        return !com.failed(self.vtable.CallDevToolsProtocolMethod(
            self,
            method,
            params_json,
            handler,
        ));
    }

    /// The `ICoreWebView2_13` view of this object, or null on a runtime that
    /// predates it. Caller owns the reference.
    pub fn queryV13(self: *ICoreWebView2) ?*ICoreWebView2_13 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2_13, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }

    /// The `ICoreWebView2_3` view (suspend / resume), or null on a runtime
    /// that predates it. Caller owns the reference.
    pub fn queryV3(self: *ICoreWebView2) ?*ICoreWebView2_3 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2_3, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }

    /// The `ICoreWebView2_15` view (the page's favicon, T4275), or null on a
    /// runtime that predates it. Caller owns the reference.
    pub fn queryV15(self: *ICoreWebView2) ?*ICoreWebView2_15 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2_15, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }

    /// The `ICoreWebView2_19` view (memory target level), or null on a
    /// runtime that predates it. Caller owns the reference.
    pub fn queryV19(self: *ICoreWebView2) ?*ICoreWebView2_19 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2_19, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }
};

/// `ICoreWebView2_3` — revision 3 (T3035). Slots 68..70 are `TrySuspend`,
/// `Resume` and `get_IsSuspended`; 61..67 are revision 2's seven, opaque; 71
/// and 72 are the virtual-host folder mapping pair (T3223). Counted from
/// the `DECLSPEC_XFGVIRT` annotations of `ICoreWebView2_3Vtbl` in the SDK's
/// `WebView2.h` (1.0.2903.40), which agree with `ICoreWebView2_13`'s 105.
pub const ICoreWebView2_3 = extern struct {
    vtable: *const Vtbl,

    /// Slots 3..67: `ICoreWebView2`'s 58 and `ICoreWebView2_2`'s 7.
    pub const inherited_slots = 65;

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2_3, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2_3) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2_3) callconv(.winapi) u32,
        inherited: [inherited_slots]*const anyopaque,
        TrySuspend: *const fn (*ICoreWebView2_3, ?*anyopaque) callconv(.winapi) HRESULT,
        Resume: *const fn (*ICoreWebView2_3) callconv(.winapi) HRESULT,
        get_IsSuspended: *const fn (*ICoreWebView2_3, *BOOL) callconv(.winapi) HRESULT,
        /// `(LPCWSTR hostName, LPCWSTR folderPath,
        /// COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND accessKind)`.
        SetVirtualHostNameToFolderMapping: *const fn (*ICoreWebView2_3, [*:0]const u16, [*:0]const u16, HostResourceAccessKind) callconv(.winapi) HRESULT,
        ClearVirtualHostNameToFolderMapping: *const fn (*ICoreWebView2_3, [*:0]const u16) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2_3) void {
        _ = self.vtable.Release(self);
    }

    /// Ask the runtime to suspend this (hidden) view. `handler` is an
    /// `ICoreWebView2TrySuspendCompletedHandler`; the answer arrives there.
    pub fn trySuspend(self: *ICoreWebView2_3, handler: *anyopaque) bool {
        return !com.failed(self.vtable.TrySuspend(self, handler));
    }

    pub fn @"resume"(self: *ICoreWebView2_3) bool {
        return !com.failed(self.vtable.Resume(self));
    }

    /// Serve `https://<host>/...` straight from `folder` in the BROWSER
    /// process (T3223): the bytes never cross this process, unlike a
    /// `WebResourceRequested` body, which the runtime copies several times
    /// over on its way out. Setting a host that is already mapped replaces it.
    pub fn mapHostToFolder(self: *ICoreWebView2_3, host: [*:0]const u16, folder: [*:0]const u16, access: HostResourceAccessKind) bool {
        return !com.failed(self.vtable.SetVirtualHostNameToFolderMapping(self, host, folder, access));
    }

    pub fn clearHostMapping(self: *ICoreWebView2_3, host: [*:0]const u16) bool {
        return !com.failed(self.vtable.ClearVirtualHostNameToFolderMapping(self, host));
    }

    pub fn isSuspended(self: *ICoreWebView2_3) ?bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_IsSuspended(self, &out))) return null;
        return out != 0;
    }
};

/// `COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND`. `deny_cors` lets another
/// origin's document embed the host's files (an `<img>`) but not read them
/// (`fetch` / XHR), which is exactly what a picture served to the viewer page
/// needs and no more.
pub const HostResourceAccessKind = enum(u32) { deny = 0, allow = 1, deny_cors = 2 };

/// `COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL`.
pub const MemoryUsageTargetLevel = enum(u32) { normal = 0, low = 1 };

/// `COREWEBVIEW2_FAVICON_IMAGE_FORMAT`.
pub const FaviconImageFormat = enum(u32) { png = 0, jpeg = 1 };

/// `ICoreWebView2_15` — revision 15 (T4275), whose four additions are the
/// favicon: `add_FaviconChanged` (slot 109), `remove_FaviconChanged`,
/// `get_FaviconUri`, `GetFavicon` (112). Everything before them - revisions 1
/// through 14 - is one length-only block, `ICoreWebView2_13`'s rule (slot
/// numbers counted off `WebView2.h` 1.0.3485.44).
pub const ICoreWebView2_15 = extern struct {
    vtable: *const Vtbl,

    /// Slots 3..108: every method from `ICoreWebView2` through
    /// `ICoreWebView2_14`.
    pub const inherited_slots = 106;

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2_15, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2_15) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2_15) callconv(.winapi) u32,
        inherited: [inherited_slots]*const anyopaque,
        add_FaviconChanged: *const fn (*ICoreWebView2_15, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_FaviconChanged: *const fn (*ICoreWebView2_15, EventRegistrationToken) callconv(.winapi) HRESULT,
        get_FaviconUri: *const fn (*ICoreWebView2_15, *?[*:0]u16) callconv(.winapi) HRESULT,
        GetFavicon: *const fn (*ICoreWebView2_15, FaviconImageFormat, *anyopaque) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2_15) void {
        _ = self.vtable.Release(self);
    }

    pub fn addFaviconChanged(self: *ICoreWebView2_15, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_FaviconChanged(self, handler, &token));
    }

    /// The page's favicon URL, empty when it has none. Caller frees it with
    /// `CoTaskMemFree`.
    pub fn faviconUriRaw(self: *ICoreWebView2_15) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_FaviconUri(self, &raw))) return null;
        return raw;
    }

    /// Ask for the icon's encoded bytes; `handler` is an
    /// `ICoreWebView2GetFaviconCompletedHandler`.
    pub fn getFavicon(self: *ICoreWebView2_15, format: FaviconImageFormat, handler: *anyopaque) bool {
        return !com.failed(self.vtable.GetFavicon(self, format, handler));
    }
};

/// `ICoreWebView2_19` — revision 19 (T3035), whose additions are the
/// memory-target pair at slots 119 and 120, the last two. Same rule as
/// `ICoreWebView2_13`: everything before them is one length-only block.
pub const ICoreWebView2_19 = extern struct {
    vtable: *const Vtbl,

    /// Slots 3..118: every method from `ICoreWebView2` through
    /// `ICoreWebView2_18`.
    pub const inherited_slots = 116;

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2_19, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2_19) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2_19) callconv(.winapi) u32,
        inherited: [inherited_slots]*const anyopaque,
        get_MemoryUsageTargetLevel: *const fn (*ICoreWebView2_19, *MemoryUsageTargetLevel) callconv(.winapi) HRESULT,
        put_MemoryUsageTargetLevel: *const fn (*ICoreWebView2_19, MemoryUsageTargetLevel) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2_19) void {
        _ = self.vtable.Release(self);
    }

    pub fn setMemoryUsageTargetLevel(self: *ICoreWebView2_19, level: MemoryUsageTargetLevel) bool {
        return !com.failed(self.vtable.put_MemoryUsageTargetLevel(self, level));
    }

    pub fn memoryUsageTargetLevel(self: *ICoreWebView2_19) ?MemoryUsageTargetLevel {
        var out: MemoryUsageTargetLevel = .normal;
        if (com.failed(self.vtable.get_MemoryUsageTargetLevel(self, &out))) return null;
        return out;
    }
};

/// `ICoreWebView2_13` — revision 13, whose one addition is `get_Profile`.
///
/// It inherits 105 slots (3 `IUnknown` + 58 from `ICoreWebView2` + the
/// additions of revisions 2 through 12) and adds `get_Profile` as slot 105,
/// the last. Naming those 102 middle slots individually would be 102 chances
/// to typo a name that is never used; the block is one declaration whose only
/// contract is its LENGTH, and `@offsetOf` asserts that below.
pub const ICoreWebView2_13 = extern struct {
    vtable: *const Vtbl,

    /// Slots 3..104: every method from `ICoreWebView2` through
    /// `ICoreWebView2_12`, in vtable order. We call none of them.
    pub const inherited_slots = 102;

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2_13, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2_13) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2_13) callconv(.winapi) u32,
        inherited: [inherited_slots]*const anyopaque,
        get_Profile: *const fn (*ICoreWebView2_13, *?*ICoreWebView2Profile) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2_13) void {
        _ = self.vtable.Release(self);
    }

    /// This web view's profile. Caller owns the reference.
    pub fn profile(self: *ICoreWebView2_13) ?*ICoreWebView2Profile {
        var out: ?*ICoreWebView2Profile = null;
        if (com.failed(self.vtable.get_Profile(self, &out))) return null;
        return out;
    }
};

// ------------------------ ICoreWebView2AcceleratorKeyPressedEventArgs

/// One accelerator chord the browser saw before the page did (T394). The
/// slots are the IDL's, in order; `put_Handled(TRUE)` is what keeps the
/// browser from also acting on the key, and it must be decided inside the
/// `Invoke` — the browser process is blocked waiting on it.
pub const ICoreWebView2AcceleratorKeyPressedEventArgs = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs) callconv(.winapi) u32,
        get_KeyEventKind: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, *KeyEventKind) callconv(.winapi) HRESULT,
        get_VirtualKey: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, *u32) callconv(.winapi) HRESULT,
        get_KeyEventLParam: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, *i32) callconv(.winapi) HRESULT,
        get_PhysicalKeyStatus: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, *PhysicalKeyStatus) callconv(.winapi) HRESULT,
        get_Handled: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, *BOOL) callconv(.winapi) HRESULT,
        put_Handled: *const fn (*ICoreWebView2AcceleratorKeyPressedEventArgs, BOOL) callconv(.winapi) HRESULT,
    };

    pub fn keyEventKind(self: *ICoreWebView2AcceleratorKeyPressedEventArgs) ?KeyEventKind {
        var out: KeyEventKind = .key_down;
        if (com.failed(self.vtable.get_KeyEventKind(self, &out))) return null;
        return out;
    }

    pub fn virtualKey(self: *ICoreWebView2AcceleratorKeyPressedEventArgs) ?u32 {
        var out: u32 = 0;
        if (com.failed(self.vtable.get_VirtualKey(self, &out))) return null;
        return out;
    }

    pub fn physicalKeyStatus(self: *ICoreWebView2AcceleratorKeyPressedEventArgs) ?PhysicalKeyStatus {
        var out: PhysicalKeyStatus = std.mem.zeroes(PhysicalKeyStatus);
        if (com.failed(self.vtable.get_PhysicalKeyStatus(self, &out))) return null;
        return out;
    }

    pub fn setHandled(self: *ICoreWebView2AcceleratorKeyPressedEventArgs, handled: bool) bool {
        return !com.failed(self.vtable.put_Handled(self, if (handled) 1 else 0));
    }
};

// -------------------------------------------------- ICoreWebView2Controller

/// The host-side handle on a web view: where it sits, whether it is visible,
/// where its keyboard focus goes, and when to tear it down (T90a design §4).
/// Every slot is declared in order; the ones we do not call are opaque.
pub const ICoreWebView2Controller = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2Controller, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2Controller) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2Controller) callconv(.winapi) u32,
        get_IsVisible: *const fn (*ICoreWebView2Controller, *BOOL) callconv(.winapi) HRESULT,
        put_IsVisible: *const fn (*ICoreWebView2Controller, BOOL) callconv(.winapi) HRESULT,
        get_Bounds: *const fn (*ICoreWebView2Controller, *RECT) callconv(.winapi) HRESULT,
        /// Takes the RECT **by value** (the x64 ABI passes a 16-byte aggregate
        /// indirectly; `callconv(.winapi)` on an extern struct gets that right,
        /// and passing a pointer here instead would put a pointer where the
        /// callee reads a rectangle).
        put_Bounds: *const fn (*ICoreWebView2Controller, RECT) callconv(.winapi) HRESULT,
        get_ZoomFactor: *const fn (*ICoreWebView2Controller, *f64) callconv(.winapi) HRESULT,
        /// Host-driven page zoom (T161): the keyboard ctrl+plus/minus/0
        /// chords land here. 1.0 is 100%.
        put_ZoomFactor: *const fn (*ICoreWebView2Controller, f64) callconv(.winapi) HRESULT,
        add_ZoomFactorChanged: *const anyopaque,
        remove_ZoomFactorChanged: *const anyopaque,
        SetBoundsAndZoomFactor: *const anyopaque,
        MoveFocus: *const fn (*ICoreWebView2Controller, MoveFocusReason) callconv(.winapi) HRESULT,
        add_MoveFocusRequested: *const anyopaque,
        remove_MoveFocusRequested: *const anyopaque,
        /// T1809: a click into the page moves focus without a `WM_SETFOCUS`
        /// on the host, and this is the only signal that it happened.
        add_GotFocus: *const fn (*ICoreWebView2Controller, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_GotFocus: *const anyopaque,
        add_LostFocus: *const anyopaque,
        remove_LostFocus: *const anyopaque,
        /// T90a design §11's "bound chords keep working while Chromium holds
        /// focus" seam, wired by T394 (viewer app-keybind forwarding).
        add_AcceleratorKeyPressed: *const fn (*ICoreWebView2Controller, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_AcceleratorKeyPressed: *const fn (*ICoreWebView2Controller, EventRegistrationToken) callconv(.winapi) HRESULT,
        get_ParentWindow: *const anyopaque,
        put_ParentWindow: *const anyopaque,
        NotifyParentWindowPositionChanged: *const fn (*ICoreWebView2Controller) callconv(.winapi) HRESULT,
        Close: *const fn (*ICoreWebView2Controller) callconv(.winapi) HRESULT,
        get_CoreWebView2: *const fn (*ICoreWebView2Controller, *?*ICoreWebView2) callconv(.winapi) HRESULT,
    };

    pub fn addRef(self: *ICoreWebView2Controller) void {
        _ = self.vtable.AddRef(self);
    }

    pub fn release(self: *ICoreWebView2Controller) void {
        _ = self.vtable.Release(self);
    }

    pub fn setBounds(self: *ICoreWebView2Controller, r: RECT) bool {
        return !com.failed(self.vtable.put_Bounds(self, r));
    }

    pub fn bounds(self: *ICoreWebView2Controller) ?RECT {
        var out: RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        if (com.failed(self.vtable.get_Bounds(self, &out))) return null;
        return out;
    }

    pub fn setVisible(self: *ICoreWebView2Controller, visible: bool) bool {
        return !com.failed(self.vtable.put_IsVisible(self, if (visible) 1 else 0));
    }

    pub fn isVisible(self: *ICoreWebView2Controller) ?bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_IsVisible(self, &out))) return null;
        return out != 0;
    }

    pub fn moveFocus(self: *ICoreWebView2Controller, reason: MoveFocusReason) bool {
        return !com.failed(self.vtable.MoveFocus(self, reason));
    }

    /// Set the page-zoom factor (T161). 1.0 is 100%.
    pub fn setZoomFactor(self: *ICoreWebView2Controller, factor: f64) bool {
        return !com.failed(self.vtable.put_ZoomFactor(self, factor));
    }

    /// The current page-zoom factor, or null on failure.
    pub fn zoomFactor(self: *ICoreWebView2Controller) ?f64 {
        var out: f64 = 0;
        if (com.failed(self.vtable.get_ZoomFactor(self, &out))) return null;
        return out;
    }

    /// Register an `AcceleratorKeyPressed` handler (T394). The token is
    /// discarded for the same reason every other `add_*` here discards it:
    /// the handler lives exactly as long as the controller, and `Close`
    /// tears both down.
    pub fn addAcceleratorKeyPressed(self: *ICoreWebView2Controller, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_AcceleratorKeyPressed(self, handler, &token));
    }

    /// Register a `GotFocus` handler (T1809). Token discarded, same reason as
    /// `addAcceleratorKeyPressed`.
    pub fn addGotFocus(self: *ICoreWebView2Controller, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_GotFocus(self, handler, &token));
    }

    pub fn notifyParentWindowPositionChanged(self: *ICoreWebView2Controller) void {
        _ = self.vtable.NotifyParentWindowPositionChanged(self);
    }

    pub fn close(self: *ICoreWebView2Controller) void {
        _ = self.vtable.Close(self);
    }

    /// The web view this controller hosts. Caller owns the reference.
    pub fn coreWebView(self: *ICoreWebView2Controller) ?*ICoreWebView2 {
        var out: ?*ICoreWebView2 = null;
        if (com.failed(self.vtable.get_CoreWebView2(self, &out))) return null;
        return out;
    }

    /// The `ICoreWebView2Controller3` view of this controller, or null on a
    /// runtime that predates it. Caller owns the reference.
    pub fn queryV3(self: *ICoreWebView2Controller) ?*ICoreWebView2Controller3 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2Controller3, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }
};

/// `COREWEBVIEW2_COLOR`: alpha first, then red, green, blue - one byte each.
pub const Color = extern struct { a: u8, r: u8, g: u8, b: u8 };

/// Revision 3 of the controller: DPI. Its vtable is `ICoreWebView2Controller`'s
/// 26 slots, then revision 2's two background-color slots, then its own eight.
///
/// This is the interface that lets the host own scaling. Per-monitor-v2 is a
/// house rule (the window already tracks its own DPI and lays panes out in
/// physical pixels), so the pane pushes `RasterizationScale` itself with
/// `ShouldDetectMonitorScaleChanges` off — two sources of truth for scale is
/// how a pane ends up rendering at 1.25 inside bounds computed for 1.0.
pub const ICoreWebView2Controller3 = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2Controller3, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2Controller3) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2Controller3) callconv(.winapi) u32,
        /// Slots 3..25: `ICoreWebView2Controller`'s own methods. Reached
        /// through the base interface, never through this one.
        controller: [23]*const anyopaque,
        /// Slots 26..27: `ICoreWebView2Controller2`. The colour goes BY
        /// VALUE - a 4-byte struct, so in a register (T1885).
        get_DefaultBackgroundColor: *const fn (*ICoreWebView2Controller3, *Color) callconv(.winapi) HRESULT,
        put_DefaultBackgroundColor: *const fn (*ICoreWebView2Controller3, Color) callconv(.winapi) HRESULT,
        get_RasterizationScale: *const fn (*ICoreWebView2Controller3, *f64) callconv(.winapi) HRESULT,
        put_RasterizationScale: *const fn (*ICoreWebView2Controller3, f64) callconv(.winapi) HRESULT,
        get_ShouldDetectMonitorScaleChanges: *const fn (*ICoreWebView2Controller3, *BOOL) callconv(.winapi) HRESULT,
        put_ShouldDetectMonitorScaleChanges: *const fn (*ICoreWebView2Controller3, BOOL) callconv(.winapi) HRESULT,
        add_RasterizationScaleChanged: *const anyopaque,
        remove_RasterizationScaleChanged: *const anyopaque,
        get_BoundsMode: *const anyopaque,
        put_BoundsMode: *const anyopaque,
    };

    pub fn release(self: *ICoreWebView2Controller3) void {
        _ = self.vtable.Release(self);
    }

    /// What the runtime paints under the page (T1885). Alpha 0 is the only
    /// non-opaque value it accepts, and shows the host window beneath.
    pub fn setDefaultBackgroundColor(self: *ICoreWebView2Controller3, c: Color) bool {
        return !com.failed(self.vtable.put_DefaultBackgroundColor(self, c));
    }

    pub fn defaultBackgroundColor(self: *ICoreWebView2Controller3) ?Color {
        var out: Color = .{ .a = 0, .r = 0, .g = 0, .b = 0 };
        if (com.failed(self.vtable.get_DefaultBackgroundColor(self, &out))) return null;
        return out;
    }

    pub fn setRasterizationScale(self: *ICoreWebView2Controller3, scale: f64) bool {
        return !com.failed(self.vtable.put_RasterizationScale(self, scale));
    }

    pub fn rasterizationScale(self: *ICoreWebView2Controller3) ?f64 {
        var out: f64 = 0;
        if (com.failed(self.vtable.get_RasterizationScale(self, &out))) return null;
        return out;
    }

    pub fn setShouldDetectMonitorScaleChanges(self: *ICoreWebView2Controller3, value: bool) bool {
        return !com.failed(self.vtable.put_ShouldDetectMonitorScaleChanges(self, if (value) 1 else 0));
    }

    pub fn shouldDetectMonitorScaleChanges(self: *ICoreWebView2Controller3) ?bool {
        var out: BOOL = 0;
        if (com.failed(self.vtable.get_ShouldDetectMonitorScaleChanges(self, &out))) return null;
        return out != 0;
    }
};

// ------------------------------------------------------ ICoreWebView2Environment

/// The shared environment (T372 owns its creation; this is its declaration).
/// `CreateCoreWebView2Controller` is the one slot T373 added a signature to.
pub const ICoreWebView2Environment = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2Environment, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2Environment) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2Environment) callconv(.winapi) u32,
        /// `(HWND parentWindow, ICoreWebView2CreateCoreWebView2Controller-
        /// CompletedHandler *handler)`. The handler is one of OUR objects (a
        /// `com.Callback` instantiation), and COM only ever needs its address,
        /// so the parameter is typed as the opaque pointer it is — that keeps
        /// this module from having to know the handler's Zig type.
        CreateCoreWebView2Controller: *const fn (*ICoreWebView2Environment, HWND, *anyopaque) callconv(.winapi) HRESULT,
        /// `(IStream *content, int statusCode, LPCWSTR reasonPhrase,
        /// LPCWSTR headers, ICoreWebView2WebResourceResponse **response)`.
        CreateWebResourceResponse: *const fn (
            *ICoreWebView2Environment,
            ?*IStream,
            i32,
            [*:0]const u16,
            [*:0]const u16,
            *?*ICoreWebView2WebResourceResponse,
        ) callconv(.winapi) HRESULT,
        get_BrowserVersionString: *const fn (*ICoreWebView2Environment, *?[*:0]u16) callconv(.winapi) HRESULT,
        add_NewBrowserVersionAvailable: *const anyopaque,
        remove_NewBrowserVersionAvailable: *const anyopaque,
    };

    pub fn addRef(self: *ICoreWebView2Environment) void {
        _ = self.vtable.AddRef(self);
    }

    pub fn release(self: *ICoreWebView2Environment) void {
        _ = self.vtable.Release(self);
    }

    /// Build a response for an intercepted request. `headers` is a CRLF-joined
    /// block ("Content-Type: text/css"), which is the shape the runtime parses
    /// — not a single header and not a JSON object. Caller owns the result.
    pub fn createWebResourceResponse(
        self: *ICoreWebView2Environment,
        content: ?*IStream,
        status: i32,
        reason: [*:0]const u16,
        headers: [*:0]const u16,
    ) ?*ICoreWebView2WebResourceResponse {
        var out: ?*ICoreWebView2WebResourceResponse = null;
        if (com.failed(self.vtable.CreateWebResourceResponse(
            self,
            content,
            status,
            reason,
            headers,
            &out,
        ))) return null;
        return out;
    }

    /// Start creating a controller parented to `hwnd`. Success means
    /// "creation is under way"; `handler` finishes it.
    pub fn createController(
        self: *ICoreWebView2Environment,
        hwnd: HWND,
        handler: *anyopaque,
    ) HRESULT {
        return self.vtable.CreateCoreWebView2Controller(self, hwnd, handler);
    }

    /// The browser version this environment is actually running, as UTF-8.
    /// Caller owns the result.
    ///
    /// The cheapest possible proof that the environment is a live COM object
    /// and not a pointer that merely came back non-null: the string is
    /// produced by the browser process and has to match what the registry
    /// advertised. Freeing it needs `CoTaskMemFree`, which lives on the
    /// caller's side of the OS boundary — see `webview2.browserVersion`.
    pub fn browserVersionRaw(self: *ICoreWebView2Environment) ?[*:0]u16 {
        var raw: ?[*:0]u16 = null;
        if (com.failed(self.vtable.get_BrowserVersionString(self, &raw))) return null;
        return raw;
    }

    /// The `ICoreWebView2Environment3` view, or null on a runtime that
    /// predates composition hosting (T4077). Caller owns the reference.
    pub fn queryV3(self: *ICoreWebView2Environment) ?*ICoreWebView2Environment3 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2Environment3, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }
};

// ------------------------------------------------ composition hosting (T4077)
//
// A web view whose pixels go into a DirectComposition visual the host owns
// instead of a child window of its own, so the host can move it in the same
// commit as the rest of its composition tree (T4074's Design). Slot layouts
// from `WebView2.h` (1.0.3485.44).

// {80A22AE3-BE7C-4CE2-AFE1-5A50056CDEEB}
pub const IID_ICoreWebView2Environment3: GUID = .{
    .Data1 = 0x80A22AE3,
    .Data2 = 0xBE7C,
    .Data3 = 0x4CE2,
    .Data4 = .{ 0xAF, 0xE1, 0x5A, 0x50, 0x05, 0x6C, 0xDE, 0xEB },
};

// {02FAB84B-1428-4FB7-AD45-1B2E64736184}
pub const IID_CompositionControllerCompletedHandler: GUID = .{
    .Data1 = 0x02FAB84B,
    .Data2 = 0x1428,
    .Data3 = 0x4FB7,
    .Data4 = .{ 0xAD, 0x45, 0x1B, 0x2E, 0x64, 0x73, 0x61, 0x84 },
};

// {3DF9B733-B9AE-4A15-86B4-EB9EE9826469}
pub const IID_ICoreWebView2CompositionController: GUID = .{
    .Data1 = 0x3DF9B733,
    .Data2 = 0xB9AE,
    .Data3 = 0x4A15,
    .Data4 = .{ 0x86, 0xB4, 0xEB, 0x9E, 0xE9, 0x82, 0x64, 0x69 },
};

// {9DA43CCC-26E1-4DAD-B56C-D8961C94C571}
pub const IID_CursorChangedHandler: GUID = .{
    .Data1 = 0x9DA43CCC,
    .Data2 = 0x26E1,
    .Data3 = 0x4DAD,
    .Data4 = .{ 0xB5, 0x6C, 0xD8, 0x96, 0x1C, 0x94, 0xC5, 0x71 },
};

/// `COREWEBVIEW2_MOUSE_EVENT_KIND`. The values are the `WM_*` mouse message
/// numbers, so a forwarded message's kind is its own id.
pub const MouseEventKind = enum(i32) {
    move = 0x0200,
    left_down = 0x0201,
    left_up = 0x0202,
    left_double = 0x0203,
    right_down = 0x0204,
    right_up = 0x0205,
    right_double = 0x0206,
    middle_down = 0x0207,
    middle_up = 0x0208,
    middle_double = 0x0209,
    wheel = 0x020A,
    x_down = 0x020B,
    x_up = 0x020C,
    x_double = 0x020D,
    horizontal_wheel = 0x020E,
    leave = 0x02A3,

    /// The kind a window mouse message forwards as, or null for one that
    /// does not forward.
    pub fn fromMessage(msg: u32) ?MouseEventKind {
        return std.meta.intToEnum(MouseEventKind, @as(i32, @intCast(msg))) catch null;
    }
};

/// Win32 `POINT`, passed by value (8 bytes, in a register).
pub const POINT = extern struct { x: i32, y: i32 };

/// `ICoreWebView2Environment3`: the base environment's 8 slots, revision 2's
/// `CreateWebResourceRequest`, then the composition controller factory.
pub const ICoreWebView2Environment3 = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2Environment3, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2Environment3) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2Environment3) callconv(.winapi) u32,
        /// Slots 3..7: the base interface's, reached through it.
        environment: [5]*const anyopaque,
        CreateWebResourceRequest: *const anyopaque,
        /// `(HWND parentWindow, ...CompositionControllerCompletedHandler *)`.
        CreateCoreWebView2CompositionController: *const fn (*ICoreWebView2Environment3, HWND, *anyopaque) callconv(.winapi) HRESULT,
        CreateCoreWebView2PointerInfo: *const fn (*ICoreWebView2Environment3, *?*ICoreWebView2PointerInfo) callconv(.winapi) HRESULT,
    };

    pub fn addRef(self: *ICoreWebView2Environment3) void {
        _ = self.vtable.AddRef(self);
    }

    pub fn release(self: *ICoreWebView2Environment3) void {
        _ = self.vtable.Release(self);
    }

    /// A blank pointer record for `SendPointerInput` (T4079). Caller owns it.
    pub fn createPointerInfo(self: *ICoreWebView2Environment3) ?*ICoreWebView2PointerInfo {
        var out: ?*ICoreWebView2PointerInfo = null;
        if (com.failed(self.vtable.CreateCoreWebView2PointerInfo(self, &out))) return null;
        return out;
    }

    /// Start creating a composition-hosted controller parented to `hwnd`
    /// (input, focus and accessibility still go through that window).
    pub fn createCompositionController(self: *ICoreWebView2Environment3, hwnd: HWND, handler: *anyopaque) HRESULT {
        return self.vtable.CreateCoreWebView2CompositionController(self, hwnd, handler);
    }
};

/// The host side of a composition-hosted web view: where its visual hangs,
/// and the input the host forwards to it because no window of its own gets
/// any. Its bounds, visibility and focus are on the `ICoreWebView2Controller`
/// the same object answers for (`queryController`).
pub const ICoreWebView2CompositionController = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2CompositionController, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2CompositionController) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2CompositionController) callconv(.winapi) u32,
        get_RootVisualTarget: *const anyopaque,
        /// An `IDCompositionVisual` (or a WinRT `ContainerVisual`): the web
        /// view adds its own visual as a child of it.
        put_RootVisualTarget: *const fn (*ICoreWebView2CompositionController, ?*anyopaque) callconv(.winapi) HRESULT,
        /// `point` is relative to the web view's bounds origin.
        SendMouseInput: *const fn (*ICoreWebView2CompositionController, MouseEventKind, u32, u32, POINT) callconv(.winapi) HRESULT,
        /// `(COREWEBVIEW2_POINTER_EVENT_KIND, ICoreWebView2PointerInfo *)`.
        SendPointerInput: *const fn (*ICoreWebView2CompositionController, PointerEventKind, *ICoreWebView2PointerInfo) callconv(.winapi) HRESULT,
        get_Cursor: *const fn (*ICoreWebView2CompositionController, *?*anyopaque) callconv(.winapi) HRESULT,
        get_SystemCursorId: *const anyopaque,
        add_CursorChanged: *const fn (*ICoreWebView2CompositionController, *anyopaque, *EventRegistrationToken) callconv(.winapi) HRESULT,
        remove_CursorChanged: *const anyopaque,
    };

    pub fn addRef(self: *ICoreWebView2CompositionController) void {
        _ = self.vtable.AddRef(self);
    }

    pub fn release(self: *ICoreWebView2CompositionController) void {
        _ = self.vtable.Release(self);
    }

    pub fn setRootVisualTarget(self: *ICoreWebView2CompositionController, visual: ?*anyopaque) HRESULT {
        return self.vtable.put_RootVisualTarget(self, visual);
    }

    /// `keys` is the `MK_*` mask of the message (the runtime's virtual-key
    /// flags are the same bits); `data` the wheel delta or X button.
    pub fn sendMouseInput(self: *ICoreWebView2CompositionController, kind: MouseEventKind, keys: u32, data: u32, at: POINT) bool {
        return !com.failed(self.vtable.SendMouseInput(self, kind, keys, data, at));
    }

    /// Forward one touch or pen pointer message (T4079).
    pub fn sendPointerInput(self: *ICoreWebView2CompositionController, kind: PointerEventKind, info: *ICoreWebView2PointerInfo) bool {
        return !com.failed(self.vtable.SendPointerInput(self, kind, info));
    }

    /// The revision with drag and drop (T4079), or null on a runtime without
    /// it. Caller owns the reference.
    pub fn queryV3(self: *ICoreWebView2CompositionController) ?*ICoreWebView2CompositionController3 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2CompositionController3, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }

    /// The revision with the page's UI Automation provider (T4080), or null
    /// on a runtime without it. Caller owns the reference.
    pub fn queryV2(self: *ICoreWebView2CompositionController) ?*ICoreWebView2CompositionController2 {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2CompositionController2, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }

    /// The cursor the page wants under the mouse, or null.
    pub fn cursor(self: *ICoreWebView2CompositionController) ?*anyopaque {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.get_Cursor(self, &out))) return null;
        return out;
    }

    /// Register a `CursorChanged` handler; the token is discarded for the
    /// reason `ICoreWebView2Controller.addAcceleratorKeyPressed` gives.
    pub fn addCursorChanged(self: *ICoreWebView2CompositionController, handler: *anyopaque) bool {
        var token: EventRegistrationToken = .{};
        return !com.failed(self.vtable.add_CursorChanged(self, handler, &token));
    }

    /// The `ICoreWebView2Controller` view of the same object. Caller owns
    /// the reference.
    pub fn queryController(self: *ICoreWebView2CompositionController) ?*ICoreWebView2Controller {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, &IID_ICoreWebView2Controller, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }
};

// --------------------------------------- composition accessibility (T4080)
//
// A window-hosted web view answers UI Automation from its own child window. A
// composition-hosted one has none, so the host window answers
// `WM_GETOBJECT(UiaRootObjectId)` with the provider this revision hands out.
// Slot layout from `WebView2.h` (1.0.2903.40): the base interface's 11 slots,
// then `get_AutomationProvider`.

// {0B6A3D24-49CB-4806-BA20-B5E0734A7B26}
pub const IID_ICoreWebView2CompositionController2: GUID = .{
    .Data1 = 0x0B6A3D24,
    .Data2 = 0x49CB,
    .Data3 = 0x4806,
    .Data4 = .{ 0xBA, 0x20, 0xB5, 0xE0, 0x73, 0x4A, 0x7B, 0x26 },
};

/// A bare `IUnknown`: what `get_AutomationProvider` hands back, queried for
/// the UIA interface the host returns.
pub const IUnknown = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*IUnknown, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*IUnknown) callconv(.winapi) u32,
        Release: *const fn (*IUnknown) callconv(.winapi) u32,
    };

    pub fn query(self: *IUnknown, iid: *const GUID) ?*IUnknown {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.QueryInterface(self, iid, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }

    pub fn release(self: *IUnknown) void {
        _ = self.vtable.Release(self);
    }
};

pub const ICoreWebView2CompositionController2 = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2CompositionController2, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2CompositionController2) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2CompositionController2) callconv(.winapi) u32,
        /// Slots 3..10: `ICoreWebView2CompositionController`'s own.
        base: [8]*const anyopaque,
        /// `(IUnknown **)`: the page's UIA provider; the host queries it for
        /// `IRawElementProviderSimple`.
        get_AutomationProvider: *const fn (*ICoreWebView2CompositionController2, *?*anyopaque) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2CompositionController2) void {
        _ = self.vtable.Release(self);
    }

    /// The page's provider as an `IUnknown`, or null. Caller owns it.
    pub fn automationProvider(self: *ICoreWebView2CompositionController2) ?*IUnknown {
        var out: ?*anyopaque = null;
        if (com.failed(self.vtable.get_AutomationProvider(self, &out))) return null;
        return @ptrCast(@alignCast(out orelse return null));
    }
};

// ------------------------------------------------- composition input (T4079)
//
// The rest of what a window-hosted web view got from Windows on its own:
// touch and pen pointers, and OLE drag and drop. Slot layouts from
// `WebView2.h` (1.0.2903.40).

// {9570570E-4D76-4361-9EE1-F04D0DBDFB1E}
pub const IID_ICoreWebView2CompositionController3: GUID = .{
    .Data1 = 0x9570570E,
    .Data2 = 0x4D76,
    .Data3 = 0x4361,
    .Data4 = .{ 0x9E, 0xE1, 0xF0, 0x4D, 0x0D, 0xBD, 0xFB, 0x1E },
};

/// `COREWEBVIEW2_POINTER_EVENT_KIND`: the `WM_POINTER*` message numbers.
pub const PointerEventKind = enum(i32) {
    update = 0x0245,
    down = 0x0246,
    up = 0x0247,
    enter = 0x0249,
    leave = 0x024A,
    activate = 0x024B,

    pub fn fromMessage(msg: u32) ?PointerEventKind {
        return std.meta.intToEnum(PointerEventKind, @as(i32, @intCast(msg))) catch null;
    }
};

/// `ICoreWebView2CompositionController3`: the base interface's 11 slots,
/// revision 2's `get_AutomationProvider`, then the four drag and drop
/// forwards. Points are relative to the web view's bounds origin, like
/// `SendMouseInput`'s.
pub const ICoreWebView2CompositionController3 = extern struct {
    vtable: *const Vtbl,

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2CompositionController3, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2CompositionController3) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2CompositionController3) callconv(.winapi) u32,
        /// Slots 3..10: `ICoreWebView2CompositionController`'s own.
        base: [8]*const anyopaque,
        get_AutomationProvider: *const anyopaque,
        /// `(IDataObject *, DWORD keyState, POINT, DWORD *effect)`.
        DragEnter: *const fn (*ICoreWebView2CompositionController3, *anyopaque, u32, POINT, *u32) callconv(.winapi) HRESULT,
        DragLeave: *const fn (*ICoreWebView2CompositionController3) callconv(.winapi) HRESULT,
        DragOver: *const fn (*ICoreWebView2CompositionController3, u32, POINT, *u32) callconv(.winapi) HRESULT,
        Drop: *const fn (*ICoreWebView2CompositionController3, *anyopaque, u32, POINT, *u32) callconv(.winapi) HRESULT,
    };

    pub fn release(self: *ICoreWebView2CompositionController3) void {
        _ = self.vtable.Release(self);
    }

    pub fn dragEnter(self: *ICoreWebView2CompositionController3, data: *anyopaque, keys: u32, at: POINT, effect: *u32) HRESULT {
        return self.vtable.DragEnter(self, data, keys, at, effect);
    }

    pub fn dragOver(self: *ICoreWebView2CompositionController3, keys: u32, at: POINT, effect: *u32) HRESULT {
        return self.vtable.DragOver(self, keys, at, effect);
    }

    pub fn dragLeave(self: *ICoreWebView2CompositionController3) HRESULT {
        return self.vtable.DragLeave(self);
    }

    pub fn drop(self: *ICoreWebView2CompositionController3, data: *anyopaque, keys: u32, at: POINT, effect: *u32) HRESULT {
        return self.vtable.Drop(self, data, keys, at, effect);
    }
};

/// `ICoreWebView2PointerInfo`: a `POINTER_INFO` plus its pen or touch extra,
/// as `SendPointerInput` takes it. Only the setters are declared; the getter
/// before each is a placeholder that holds its slot.
pub const ICoreWebView2PointerInfo = extern struct {
    vtable: *const Vtbl,

    const Get = *const anyopaque;
    fn Put(comptime T: type) type {
        return *const fn (*ICoreWebView2PointerInfo, T) callconv(.winapi) HRESULT;
    }

    pub const Vtbl = extern struct {
        QueryInterface: *const fn (*ICoreWebView2PointerInfo, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*ICoreWebView2PointerInfo) callconv(.winapi) u32,
        Release: *const fn (*ICoreWebView2PointerInfo) callconv(.winapi) u32,
        get_PointerKind: Get,
        put_PointerKind: Put(u32),
        get_PointerId: Get,
        put_PointerId: Put(u32),
        get_FrameId: Get,
        put_FrameId: Put(u32),
        get_PointerFlags: Get,
        put_PointerFlags: Put(u32),
        get_PointerDeviceRect: Get,
        put_PointerDeviceRect: Put(RECT),
        get_DisplayRect: Get,
        put_DisplayRect: Put(RECT),
        get_PixelLocation: Get,
        put_PixelLocation: Put(POINT),
        get_HimetricLocation: Get,
        put_HimetricLocation: Put(POINT),
        get_PixelLocationRaw: Get,
        put_PixelLocationRaw: Put(POINT),
        get_HimetricLocationRaw: Get,
        put_HimetricLocationRaw: Put(POINT),
        get_Time: Get,
        put_Time: Put(u32),
        get_HistoryCount: Get,
        put_HistoryCount: Put(u32),
        get_InputData: Get,
        put_InputData: Put(i32),
        get_KeyStates: Get,
        put_KeyStates: Put(u32),
        get_PerformanceCount: Get,
        put_PerformanceCount: Put(u64),
        get_ButtonChangeKind: Get,
        put_ButtonChangeKind: Put(i32),
        get_PenFlags: Get,
        put_PenFlags: Put(u32),
        get_PenMask: Get,
        put_PenMask: Put(u32),
        get_PenPressure: Get,
        put_PenPressure: Put(u32),
        get_PenRotation: Get,
        put_PenRotation: Put(u32),
        get_PenTiltX: Get,
        put_PenTiltX: Put(i32),
        get_PenTiltY: Get,
        put_PenTiltY: Put(i32),
        get_TouchFlags: Get,
        put_TouchFlags: Put(u32),
        get_TouchMask: Get,
        put_TouchMask: Put(u32),
        get_TouchContact: Get,
        put_TouchContact: Put(RECT),
        get_TouchContactRaw: Get,
        put_TouchContactRaw: Put(RECT),
        get_TouchOrientation: Get,
        put_TouchOrientation: Put(u32),
        get_TouchPressure: Get,
        put_TouchPressure: Put(u32),
    };

    pub fn release(self: *ICoreWebView2PointerInfo) void {
        _ = self.vtable.Release(self);
    }
};

// ------------------------------------------------------------------- tests

const testing = std.testing;

test "vtable slot counts match the SDK's own layout" {
    // The only contract these declarations have is their LENGTH and the
    // position of the slots we call. A wrong count silently shifts every slot
    // after it, so it is asserted rather than trusted, per interface, in the
    // one place the numbers live.
    const ptr = @sizeOf(*const anyopaque);
    try testing.expectEqual(10 * ptr, @sizeOf(ICoreWebView2Profile.Vtbl));
    // 60 of ICoreWebView2's 61: everything through `add_WindowCloseRequested`
    // (T163). Declaring a PREFIX is the point — the runtime's vtable is longer
    // and the one slot past the last we name (`remove_WindowCloseRequested`) is
    // simply never indexed.
    try testing.expectEqual(60 * ptr, @sizeOf(ICoreWebView2.Vtbl));
    // The popup args, in full: T163 needs `put_NewWindow`, `GetDeferral` and
    // `get_WindowFeatures`, which sit at 4, 9 and 10 — so the whole interface is
    // declared rather than the 7-slot prefix the browser hand-off needed.
    try testing.expectEqual(11 * ptr, @sizeOf(ICoreWebView2NewWindowRequestedEventArgs.Vtbl));
    try testing.expectEqual(4 * ptr, @sizeOf(ICoreWebView2Deferral.Vtbl));
    try testing.expectEqual(13 * ptr, @sizeOf(ICoreWebView2WindowFeatures.Vtbl));
    try testing.expectEqual(6 * ptr, @sizeOf(ICoreWebView2WebMessageReceivedEventArgs.Vtbl));
    try testing.expectEqual(8 * ptr, @sizeOf(ICoreWebView2WebResourceRequestedEventArgs.Vtbl));
    try testing.expectEqual(10 * ptr, @sizeOf(ICoreWebView2WebResourceRequest.Vtbl));
    try testing.expectEqual(9 * ptr, @sizeOf(ICoreWebView2HttpRequestHeaders.Vtbl));
    try testing.expectEqual(10 * ptr, @sizeOf(ICoreWebView2WebResourceResponse.Vtbl));
    try testing.expectEqual(6 * ptr, @sizeOf(ICoreWebView2NavigationCompletedEventArgs.Vtbl));
    try testing.expectEqual(14 * ptr, @sizeOf(IStream.Vtbl));
    try testing.expectEqual(106 * ptr, @sizeOf(ICoreWebView2_13.Vtbl));
    try testing.expectEqual(26 * ptr, @sizeOf(ICoreWebView2Controller.Vtbl));
    try testing.expectEqual(36 * ptr, @sizeOf(ICoreWebView2Controller3.Vtbl));
    try testing.expectEqual(8 * ptr, @sizeOf(ICoreWebView2Environment.Vtbl));
}

test "T4077: the composition hosting slots sit where WebView2.h puts them" {
    const ptr = @sizeOf(*const anyopaque);
    try testing.expectEqual(11 * ptr, @sizeOf(ICoreWebView2Environment3.Vtbl));
    try testing.expectEqual(9 * ptr, @offsetOf(ICoreWebView2Environment3.Vtbl, "CreateCoreWebView2CompositionController"));
    try testing.expectEqual(11 * ptr, @sizeOf(ICoreWebView2CompositionController.Vtbl));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2CompositionController.Vtbl, "put_RootVisualTarget"));
    try testing.expectEqual(5 * ptr, @offsetOf(ICoreWebView2CompositionController.Vtbl, "SendMouseInput"));
    try testing.expectEqual(7 * ptr, @offsetOf(ICoreWebView2CompositionController.Vtbl, "get_Cursor"));
    try testing.expectEqual(9 * ptr, @offsetOf(ICoreWebView2CompositionController.Vtbl, "add_CursorChanged"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2Environment3, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2CompositionController, "vtable"));
    try testing.expectEqual(@as(usize, 8), @sizeOf(POINT));
    // The kinds are the WM_* numbers (header values).
    try testing.expectEqual(@as(i32, 512), @intFromEnum(MouseEventKind.move));
    try testing.expectEqual(@as(i32, 522), @intFromEnum(MouseEventKind.wheel));
    try testing.expectEqual(@as(i32, 526), @intFromEnum(MouseEventKind.horizontal_wheel));
    try testing.expectEqual(@as(i32, 675), @intFromEnum(MouseEventKind.leave));
    try testing.expectEqual(MouseEventKind.left_down, MouseEventKind.fromMessage(0x0201).?);
    try testing.expect(MouseEventKind.fromMessage(0x0020) == null);
}

test "T4080: the automation provider slot sits where WebView2.h puts it" {
    const ptr = @sizeOf(*const anyopaque);
    // Revision 2: the base interface's 11 slots, then get_AutomationProvider,
    // the same slot revision 3 inherits.
    try testing.expectEqual(12 * ptr, @sizeOf(ICoreWebView2CompositionController2.Vtbl));
    try testing.expectEqual(11 * ptr, @offsetOf(ICoreWebView2CompositionController2.Vtbl, "get_AutomationProvider"));
    try testing.expectEqual(
        @offsetOf(ICoreWebView2CompositionController3.Vtbl, "get_AutomationProvider"),
        @offsetOf(ICoreWebView2CompositionController2.Vtbl, "get_AutomationProvider"),
    );
    try testing.expectEqual(@sizeOf(ICoreWebView2CompositionController.Vtbl), @offsetOf(ICoreWebView2CompositionController2.Vtbl, "get_AutomationProvider"));
}

test "T4079: the pointer and drag and drop slots sit where WebView2.h puts them" {
    const ptr = @sizeOf(*const anyopaque);
    try testing.expectEqual(10 * ptr, @offsetOf(ICoreWebView2Environment3.Vtbl, "CreateCoreWebView2PointerInfo"));
    try testing.expectEqual(6 * ptr, @offsetOf(ICoreWebView2CompositionController.Vtbl, "SendPointerInput"));
    // Revision 3: 11 base slots, revision 2's one, then the four drag calls.
    try testing.expectEqual(16 * ptr, @sizeOf(ICoreWebView2CompositionController3.Vtbl));
    try testing.expectEqual(11 * ptr, @offsetOf(ICoreWebView2CompositionController3.Vtbl, "get_AutomationProvider"));
    try testing.expectEqual(12 * ptr, @offsetOf(ICoreWebView2CompositionController3.Vtbl, "DragEnter"));
    try testing.expectEqual(13 * ptr, @offsetOf(ICoreWebView2CompositionController3.Vtbl, "DragLeave"));
    try testing.expectEqual(14 * ptr, @offsetOf(ICoreWebView2CompositionController3.Vtbl, "DragOver"));
    try testing.expectEqual(15 * ptr, @offsetOf(ICoreWebView2CompositionController3.Vtbl, "Drop"));
    // PointerInfo: IUnknown, then 28 get/put pairs (PointerKind .. TouchPressure).
    try testing.expectEqual((3 + 56) * ptr, @sizeOf(ICoreWebView2PointerInfo.Vtbl));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2PointerInfo.Vtbl, "put_PointerKind"));
    try testing.expectEqual(16 * ptr, @offsetOf(ICoreWebView2PointerInfo.Vtbl, "put_PixelLocation"));
    try testing.expectEqual(32 * ptr, @offsetOf(ICoreWebView2PointerInfo.Vtbl, "put_PerformanceCount"));
    try testing.expectEqual(36 * ptr, @offsetOf(ICoreWebView2PointerInfo.Vtbl, "put_PenFlags"));
    try testing.expectEqual(48 * ptr, @offsetOf(ICoreWebView2PointerInfo.Vtbl, "put_TouchFlags"));
    try testing.expectEqual(58 * ptr, @offsetOf(ICoreWebView2PointerInfo.Vtbl, "put_TouchPressure"));
    // The kinds are the WM_POINTER* numbers (header values).
    try testing.expectEqual(@as(i32, 581), @intFromEnum(PointerEventKind.update));
    try testing.expectEqual(@as(i32, 582), @intFromEnum(PointerEventKind.down));
    try testing.expectEqual(@as(i32, 583), @intFromEnum(PointerEventKind.up));
    try testing.expectEqual(@as(i32, 585), @intFromEnum(PointerEventKind.enter));
    try testing.expectEqual(@as(i32, 586), @intFromEnum(PointerEventKind.leave));
    try testing.expectEqual(@as(i32, 587), @intFromEnum(PointerEventKind.activate));
    try testing.expect(PointerEventKind.fromMessage(0x0248) == null);
}

test "the slots we actually call sit where the header puts them" {
    const ptr = @sizeOf(*const anyopaque);

    // ICoreWebView2Controller: the four the pane drives every frame.
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "get_IsVisible"));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "put_IsVisible"));
    try testing.expectEqual(6 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "put_Bounds"));
    // T161: the zoom pair drives keyboard page zoom.
    try testing.expectEqual(7 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "get_ZoomFactor"));
    try testing.expectEqual(8 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "put_ZoomFactor"));
    try testing.expectEqual(12 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "MoveFocus"));
    try testing.expectEqual(19 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "add_AcceleratorKeyPressed"));
    try testing.expectEqual(20 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "remove_AcceleratorKeyPressed"));
    try testing.expectEqual(23 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "NotifyParentWindowPositionChanged"));
    try testing.expectEqual(24 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "Close"));
    try testing.expectEqual(25 * ptr, @offsetOf(ICoreWebView2Controller.Vtbl, "get_CoreWebView2"));

    // Controller2's background pair (T1885), then Controller3's DPI pair.
    try testing.expectEqual(27 * ptr, @offsetOf(ICoreWebView2Controller3.Vtbl, "put_DefaultBackgroundColor"));
    try testing.expectEqual(@as(usize, 4), @sizeOf(Color));
    // Controller3's DPI pair sits AFTER Controller's 26 and Controller2's 2.
    try testing.expectEqual(29 * ptr, @offsetOf(ICoreWebView2Controller3.Vtbl, "put_RasterizationScale"));
    try testing.expectEqual(31 * ptr, @offsetOf(ICoreWebView2Controller3.Vtbl, "put_ShouldDetectMonitorScaleChanges"));

    // T394: the accelerator args' slots in IDL order, and the unpacked
    // LPARAM struct's exact size (2×UINT32 + 4×BOOL) — a padding surprise
    // here would misread every field after the scan code.
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2AcceleratorKeyPressedEventArgs.Vtbl, "get_KeyEventKind"));
    try testing.expectEqual(6 * ptr, @offsetOf(ICoreWebView2AcceleratorKeyPressedEventArgs.Vtbl, "get_PhysicalKeyStatus"));
    try testing.expectEqual(8 * ptr, @offsetOf(ICoreWebView2AcceleratorKeyPressedEventArgs.Vtbl, "put_Handled"));
    try testing.expectEqual(@as(usize, 24), @sizeOf(PhysicalKeyStatus));

    // ICoreWebView2: the four slots we call. `Navigate` sits third among the
    // interface's own methods (after get_Settings/get_Source); the other three
    // sit behind opaque blocks whose LENGTHS exist to hold these numbers in
    // place. `add_NewWindowRequested` at 44 is the load-bearing one — it was
    // already asserted before the block was split into three, so it is the
    // check that says the split did not move anything.
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2.Vtbl, "get_Source"));
    try testing.expectEqual(5 * ptr, @offsetOf(ICoreWebView2.Vtbl, "Navigate"));
    // T392's interception point, one slot past `NavigateToString`. The slot
    // after it is `remove_NavigationStarting`, a token-taking remove —
    // subscribing there would hand the runtime a handler pointer as an i64.
    try testing.expectEqual(6 * ptr, @offsetOf(ICoreWebView2.Vtbl, "NavigateToString"));
    try testing.expectEqual(7 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_NavigationStarting"));
    // T159's events, carved out of what used to be the one 9-slot `pre_nav`
    // run. `add_HistoryChanged` at 13 has `remove_SourceChanged` (a
    // token-taking remove) one slot before it — subscribing there would hand
    // the runtime a handler pointer as if it were an i64 token.
    try testing.expectEqual(11 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_SourceChanged"));
    try testing.expectEqual(13 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_HistoryChanged"));
    try testing.expectEqual(15 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_NavigationCompleted"));
    // T3107: `remove_PermissionRequested` (a token-taking remove) sits at 24,
    // one slot before - the same off-by-one hazard as HistoryChanged above.
    try testing.expectEqual(25 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_ProcessFailed"));
    try testing.expectEqual(27 * ptr, @offsetOf(ICoreWebView2.Vtbl, "AddScriptToExecuteOnDocumentCreated"));
    try testing.expectEqual(29 * ptr, @offsetOf(ICoreWebView2.Vtbl, "ExecuteScript"));
    // T397's hero thumbnail source, between them. It used to be the one-slot
    // `capture` filler that held `Reload` at 31; naming it does not move
    // anything, and this assertion is what says so.
    try testing.expectEqual(30 * ptr, @offsetOf(ICoreWebView2.Vtbl, "CapturePreview"));
    // T390's two. `Reload` (31) is one slot past `CapturePreview`, and
    // `CallDevToolsProtocolMethod` (36) one past `remove_WebMessageReceived` —
    // both were inside opaque runs until now, so these two numbers are exactly
    // what the run-splitting had to preserve. Calling `Reload` at 36's index
    // would hand the runtime a method name and a JSON string as if they were
    // nothing, which is the kind of mistake that corrupts rather than fails.
    try testing.expectEqual(31 * ptr, @offsetOf(ICoreWebView2.Vtbl, "Reload"));
    try testing.expectEqual(32 * ptr, @offsetOf(ICoreWebView2.Vtbl, "PostWebMessageAsJson"));
    try testing.expectEqual(33 * ptr, @offsetOf(ICoreWebView2.Vtbl, "PostWebMessageAsString"));
    try testing.expectEqual(34 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_WebMessageReceived"));
    try testing.expectEqual(36 * ptr, @offsetOf(ICoreWebView2.Vtbl, "CallDevToolsProtocolMethod"));
    try testing.expectEqual(37 * ptr, @offsetOf(ICoreWebView2.Vtbl, "get_BrowserProcessId"));
    // T159's history quartet, out of the old 7-slot `post_devtools` run. The
    // getters take a BOOL out-param and the Go pair take nothing, so a
    // one-off here reads as a navigation that silently does not happen.
    try testing.expectEqual(38 * ptr, @offsetOf(ICoreWebView2.Vtbl, "get_CanGoBack"));
    try testing.expectEqual(39 * ptr, @offsetOf(ICoreWebView2.Vtbl, "get_CanGoForward"));
    try testing.expectEqual(40 * ptr, @offsetOf(ICoreWebView2.Vtbl, "GoBack"));
    try testing.expectEqual(41 * ptr, @offsetOf(ICoreWebView2.Vtbl, "GoForward"));
    try testing.expectEqual(44 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_NewWindowRequested"));
    // T383's pair, carved out of what used to be one 10-slot `window` run.
    // `get_DocumentTitle` (48) is a getter with an out-parameter, so calling it
    // at the wrong index writes a COM-heap pointer into whatever that slot's
    // real second argument is — silence, then a `CoTaskMemFree` on a value the
    // runtime never allocated.
    try testing.expectEqual(46 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_DocumentTitleChanged"));
    try testing.expectEqual(48 * ptr, @offsetOf(ICoreWebView2.Vtbl, "get_DocumentTitle"));
    try testing.expectEqual(55 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_WebResourceRequested"));
    try testing.expectEqual(57 * ptr, @offsetOf(ICoreWebView2.Vtbl, "AddWebResourceRequestedFilter"));
    // T163's `window.close()` hook, two slots past the filter. The slot between
    // them is `RemoveWebResourceRequestedFilter`, which takes a string and an
    // enum — subscribing there would hand the runtime a handler pointer as a
    // URI and an event token as a context flag.
    try testing.expectEqual(59 * ptr, @offsetOf(ICoreWebView2.Vtbl, "add_WindowCloseRequested"));

    // The resource-request trio: read the URI off the request, then hand back
    // a response built by the environment's factory (slot 4, right after the
    // controller factory).
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2WebResourceRequestedEventArgs.Vtbl, "get_Request"));
    try testing.expectEqual(5 * ptr, @offsetOf(ICoreWebView2WebResourceRequestedEventArgs.Vtbl, "put_Response"));
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2WebResourceRequest.Vtbl, "get_Uri"));
    // T1580: the headers getter is the request's last slot, and the two
    // header reads are the collection's first and third.
    try testing.expectEqual(9 * ptr, @offsetOf(ICoreWebView2WebResourceRequest.Vtbl, "get_Headers"));
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2HttpRequestHeaders.Vtbl, "GetHeader"));
    try testing.expectEqual(5 * ptr, @offsetOf(ICoreWebView2HttpRequestHeaders.Vtbl, "Contains"));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2Environment.Vtbl, "CreateWebResourceResponse"));

    // Navigation-completed: only "did it load" is read, and it is slot 3.
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2NavigationCompletedEventArgs.Vtbl, "get_IsSuccess"));

    // Navigation-starting (T392): the URI, the two provenance bits, and the
    // cancel that makes the event a policy. `put_Cancel` at 8 has `get_Cancel`
    // one slot before it — writing through the getter's slot would pass a BOOL
    // where the runtime expects a pointer to write through.
    try testing.expectEqual(
        10 * ptr,
        @sizeOf(ICoreWebView2NavigationStartingEventArgs.Vtbl),
    );
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2NavigationStartingEventArgs.Vtbl, "get_Uri"));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2NavigationStartingEventArgs.Vtbl, "get_IsUserInitiated"));
    try testing.expectEqual(5 * ptr, @offsetOf(ICoreWebView2NavigationStartingEventArgs.Vtbl, "get_IsRedirected"));
    try testing.expectEqual(8 * ptr, @offsetOf(ICoreWebView2NavigationStartingEventArgs.Vtbl, "put_Cancel"));
    // Args3: the kind getter is the last slot — base ten, Args2's two, then it.
    try testing.expectEqual(
        13 * ptr,
        @sizeOf(ICoreWebView2NavigationStartingEventArgs3.Vtbl),
    );
    try testing.expectEqual(12 * ptr, @offsetOf(ICoreWebView2NavigationStartingEventArgs3.Vtbl, "get_NavigationKind"));

    // IStream: `Write` is ISequentialStream's second method, `Seek` is
    // IStream's first. Getting these two the wrong way round would call Read
    // with write arguments.
    try testing.expectEqual(4 * ptr, @offsetOf(IStream.Vtbl, "Write"));
    try testing.expectEqual(5 * ptr, @offsetOf(IStream.Vtbl, "Seek"));

    // The new-window args: read the URI, then say we handled it — plus T163's
    // three. `put_NewWindow` (4) sits immediately before its own GETTER, which
    // takes an out-parameter, so a one-off there would have the runtime write a
    // pointer through the web view we passed. `GetDeferral` (9) and
    // `get_WindowFeatures` (10) are the last two slots of the interface.
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2NewWindowRequestedEventArgs.Vtbl, "get_Uri"));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2NewWindowRequestedEventArgs.Vtbl, "put_NewWindow"));
    try testing.expectEqual(6 * ptr, @offsetOf(ICoreWebView2NewWindowRequestedEventArgs.Vtbl, "put_Handled"));
    try testing.expectEqual(9 * ptr, @offsetOf(ICoreWebView2NewWindowRequestedEventArgs.Vtbl, "GetDeferral"));
    try testing.expectEqual(10 * ptr, @offsetOf(ICoreWebView2NewWindowRequestedEventArgs.Vtbl, "get_WindowFeatures"));

    // The deferral's one method, and the window features' three. `Height`
    // really does come before `Width` here (slots 7 and 8) — see the type's own
    // comment for why that pair is asserted rather than assumed.
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2Deferral.Vtbl, "Complete"));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2WindowFeatures.Vtbl, "get_HasSize"));
    try testing.expectEqual(7 * ptr, @offsetOf(ICoreWebView2WindowFeatures.Vtbl, "get_Height"));
    try testing.expectEqual(8 * ptr, @offsetOf(ICoreWebView2WindowFeatures.Vtbl, "get_Width"));

    // The web-message args: the source URI, then the JSON. Reading the JSON out
    // of slot 4 is the whole bridge; slot 5 (`TryGetWebMessageAsString`) fails
    // on an object payload and would look like "the page sent nothing".
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2WebMessageReceivedEventArgs.Vtbl, "get_Source"));
    try testing.expectEqual(4 * ptr, @offsetOf(ICoreWebView2WebMessageReceivedEventArgs.Vtbl, "get_WebMessageAsJson"));

    // The one slot in ICoreWebView2_13 that is not opaque is its last.
    try testing.expectEqual(105 * ptr, @offsetOf(ICoreWebView2_13.Vtbl, "get_Profile"));

    // T3035: suspend/resume are revision 3's first three; the memory target
    // pair is revision 19's whole addition (WebView2.h 1.0.2903.40).
    try testing.expectEqual(68 * ptr, @offsetOf(ICoreWebView2_3.Vtbl, "TrySuspend"));
    try testing.expectEqual(69 * ptr, @offsetOf(ICoreWebView2_3.Vtbl, "Resume"));
    try testing.expectEqual(70 * ptr, @offsetOf(ICoreWebView2_3.Vtbl, "get_IsSuspended"));
    // T3241: the virtual-host folder mapping pair closes revision 3.
    try testing.expectEqual(71 * ptr, @offsetOf(ICoreWebView2_3.Vtbl, "SetVirtualHostNameToFolderMapping"));
    try testing.expectEqual(72 * ptr, @offsetOf(ICoreWebView2_3.Vtbl, "ClearVirtualHostNameToFolderMapping"));
    try testing.expectEqual(73 * ptr, @sizeOf(ICoreWebView2_3.Vtbl));
    try testing.expectEqual(119 * ptr, @offsetOf(ICoreWebView2_19.Vtbl, "get_MemoryUsageTargetLevel"));
    try testing.expectEqual(120 * ptr, @offsetOf(ICoreWebView2_19.Vtbl, "put_MemoryUsageTargetLevel"));
    try testing.expectEqual(121 * ptr, @sizeOf(ICoreWebView2_19.Vtbl));
    // T4275: the favicon quartet is revision 15's whole addition.
    try testing.expectEqual(109 * ptr, @offsetOf(ICoreWebView2_15.Vtbl, "add_FaviconChanged"));
    try testing.expectEqual(110 * ptr, @offsetOf(ICoreWebView2_15.Vtbl, "remove_FaviconChanged"));
    try testing.expectEqual(111 * ptr, @offsetOf(ICoreWebView2_15.Vtbl, "get_FaviconUri"));
    try testing.expectEqual(112 * ptr, @offsetOf(ICoreWebView2_15.Vtbl, "GetFavicon"));
    try testing.expectEqual(113 * ptr, @sizeOf(ICoreWebView2_15.Vtbl));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2_3, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2_19, "vtable"));

    // And the environment's controller factory is slot 3, right after IUnknown.
    try testing.expectEqual(3 * ptr, @offsetOf(ICoreWebView2Environment.Vtbl, "CreateCoreWebView2Controller"));
}

test "every interface puts its vtable pointer first" {
    // COM dereferences this and nothing else about the layout, which is why
    // each of these is an `extern struct` rather than a plain one.
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2Profile, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2_13, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2Controller, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2Controller3, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2Environment, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2NewWindowRequestedEventArgs, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2Deferral, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2WindowFeatures, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2WebMessageReceivedEventArgs, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2WebResourceRequestedEventArgs, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2WebResourceRequest, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2HttpRequestHeaders, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2WebResourceResponse, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2NavigationCompletedEventArgs, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2NavigationStartingEventArgs, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(ICoreWebView2NavigationStartingEventArgs3, "vtable"));
    try testing.expectEqual(@as(usize, 0), @offsetOf(IStream, "vtable"));
}

test "EventRegistrationToken is the 64-bit value the add_* slots write" {
    // The runtime writes through this pointer. Eight bytes, and nothing else
    // in the struct to shift them.
    try testing.expectEqual(@as(usize, 8), @sizeOf(EventRegistrationToken));
    try testing.expectEqual(@as(usize, 0), @offsetOf(EventRegistrationToken, "value"));
}

test "RECT is layout-compatible with the OS one" {
    // `put_Bounds` takes it BY VALUE. If this drifts from win32.zig's RECT the
    // browser process reads a rectangle out of the wrong 16 bytes.
    try testing.expectEqual(@sizeOf(std.os.windows.RECT), @sizeOf(RECT));
    try testing.expectEqual(@as(usize, 0), @offsetOf(RECT, "left"));
    try testing.expectEqual(@sizeOf(i32), @offsetOf(RECT, "top"));
    try testing.expectEqual(2 * @sizeOf(i32), @offsetOf(RECT, "right"));
    try testing.expectEqual(3 * @sizeOf(i32), @offsetOf(RECT, "bottom"));
}

test "the enums carry the values the runtime expects" {
    try testing.expectEqual(@as(i32, 0), @intFromEnum(MoveFocusReason.programmatic));
    try testing.expectEqual(@as(i32, 0), @intFromEnum(PreferredColorScheme.auto));
    try testing.expectEqual(@as(i32, 1), @intFromEnum(PreferredColorScheme.light));
    try testing.expectEqual(@as(i32, 2), @intFromEnum(PreferredColorScheme.dark));
    // `all` is the value the pane's one filter is registered with; a nonzero
    // value here would filter the document out of its own interception.
    try testing.expectEqual(@as(i32, 0), @intFromEnum(WebResourceContext.all));
    try testing.expectEqual(@as(i32, 1), @intFromEnum(WebResourceContext.document));
    // `COREWEBVIEW2_NAVIGATION_KIND` (T392): routing keys on `new_document`,
    // so these three numbers are the difference between routing a link and
    // cancelling every reload.
    try testing.expectEqual(@as(i32, 0), @intFromEnum(NavigationKind.reload));
    try testing.expectEqual(@as(i32, 1), @intFromEnum(NavigationKind.back_or_forward));
    try testing.expectEqual(@as(i32, 2), @intFromEnum(NavigationKind.new_document));
}
