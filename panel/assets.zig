//! Embedded frontend UI assets and static equipment/name catalogs for `bf1-panel`.
pub const index_html = @embedFile("static/index.html");
pub const styles_css = @embedFile("static/styles.css");
pub const app_js = @embedFile("static/app.js");
pub const class_equipment_json = @embedFile("data/class_equipment.json");
pub const multiplayer_names_txt = @embedFile("data/multiplayer_names.txt");
