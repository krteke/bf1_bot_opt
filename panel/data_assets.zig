//! Embedded static equipment and default bot-name catalogs for `bf1-panel` and unit tests.
//! Decoupled from compiled frontend UI assets so `zig build test` never requires `pnpm`.
pub const class_equipment_json = @embedFile("data/class_equipment.json");
pub const multiplayer_names_txt = @embedFile("data/multiplayer_names.txt");
