//! Embedded Svelte 5 + Tailwind CSS production bundle built on demand via `zig build ui`.
pub const index_html = @embedFile("ui/dist/index.html");
pub const app_js = @embedFile("ui/dist/app.js");
pub const app_css = @embedFile("ui/dist/app.css");
