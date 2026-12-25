//! Host-side pure-logic unit test aggregator rooted at `proxy/src/`.
//! Runs on native Linux (`zig build test`) without linking Windows libraries.

test {
    _ = @import("linux/xca.zig");
    _ = @import("gameplay/loadout.zig");
    _ = @import("gameplay/sight.zig");
    _ = @import("gameplay/behemoth.zig");
    _ = @import("gameplay/tuning/reflect.zig");
    _ = @import("gameplay/tuning/shadow.zig");
    _ = @import("gameplay/tuning/config.zig");
    _ = @import("gameplay/tuning/maps.zig");
    _ = @import("gameplay/tuning/export_json.zig");
}
