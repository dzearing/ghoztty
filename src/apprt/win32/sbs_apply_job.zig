//! One side-by-side install, carried from the GUI thread to its worker and
//! back. Split from `app_update_apply.zig`, which starts and finishes it.

const std = @import("std");
const Allocator = std.mem.Allocator;

const held_file = @import("held_file.zig");
const msi_migrate = @import("msi_migrate.zig");
const portable_migrate = @import("portable_migrate.zig");
const update_apply = @import("update_apply.zig");
const update_sbs = @import("update_sbs.zig");

const log = std.log.scoped(.win32);

/// One side-by-side install, from the GUI thread to the worker and back.
pub const SbsApplyJob = struct {
    root: []u8,
    zip: []u8,
    version: []u8,
    origin: update_apply.Origin,
    /// Set for an MSI-installed copy (T4165): the product `msi_migrate`
    /// retires while it converts `root` to the side-by-side layout.
    product_code: ?[]u8 = null,
    /// Set for a portable copy (T3403): `portable_migrate` converts `root`.
    portable: bool = false,
    /// Set by the worker: null = installed and current.json flipped.
    err: ?anyerror = null,
    /// How long a step another program refuses is retried (T4704). The app keeps
    /// running while the worker waits, so it can outlast a slow scanner.
    wait: held_file.Wait = .{ .total_ms = 30_000 },
    /// Who was holding the files, when `err` is that refusal.
    holder: held_file.Holder = .{},

    pub fn destroy(self: *SbsApplyJob, alloc: Allocator) void {
        alloc.free(self.root);
        alloc.free(self.zip);
        alloc.free(self.version);
        if (self.product_code) |c| alloc.free(c);
        alloc.destroy(self);
    }

    /// The install itself: `update_sbs.apply` beside the running version, or
    /// for an MSI-installed copy the whole in-place migration.
    pub fn run(self: *SbsApplyJob, alloc: Allocator) !void {
        if (self.portable) return portable_migrate.runJob(alloc, self.root, self.zip, self.version, self.opts());
        const code = self.product_code orelse {
            const outcome = try update_sbs.applyWith(alloc, self.root, self.zip, self.version, self.opts());
            log.info("update: side-by-side apply {t} for win-v{s}", .{ outcome, self.version });
            return;
        };
        var arena_state = std.heap.ArenaAllocator.init(alloc);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const out = try msi_migrate.migrate(arena, .{ .start_menu = try msi_migrate.startMenuPrograms(arena) }, .{
            .root = self.root,
            .zip = self.zip,
            .version = self.version,
            .product_code = code,
            .opts = self.opts(),
        });
        log.warn("update: {s} migrated to the side-by-side layout at win-v{s} (msiexec={d}, {d} file(s) left for a later start)", .{
            self.root, self.version, out.msiexec_code, out.aside_left,
        });
    }

    fn opts(self: *SbsApplyJob) update_sbs.Options {
        return .{ .wait = self.wait, .holder = &self.holder };
    }

    /// Where the relaunch starts the new version. The root launcher, unless a
    /// migration retired the product but could not place the root (T4165):
    /// then the new version's own exe, whose first start finishes the
    /// placement (`msi_migrate.tidyRoot`).
    pub fn relaunchExe(self: *const SbsApplyJob, buf: []u8) ![]const u8 {
        if (self.err) |e| if (e == error.PlaceFailed)
            return update_sbs.payloadImagePath(buf, self.root, self.version, "ghoztty.exe");
        return update_sbs.launcherPath(buf, self.root);
    }

    /// Whether the new version is now the one to run, so the app should quit
    /// for it: the install landed, or a migration got past the point of no
    /// return (the product is gone) before failing.
    pub fn landed(self: *const SbsApplyJob) bool {
        const e = self.err orelse return true;
        return e == error.PlaceFailed;
    }
};
