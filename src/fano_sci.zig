//! Public Zig Package Root for the Fano Native Scientific Visualization Library.
//! Downstream Zig consumers (e.g. the Fano terminal emulator) import ONLY `@import("fano_sci")`
//! with zero C++ header leakage (Blend2D / Eigen remain strictly private behind this boundary).
pub const scene = @import("graphics/scene.zig");
pub const color = @import("graphics/color.zig");
pub const colormap = @import("graphics/colormap.zig");
pub const scales = @import("graphics/scales.zig");
pub const fonts = @import("graphics/fonts.zig");
pub const exporter = @import("graphics/export.zig");
pub const pdf = @import("graphics/pdf.zig");
pub const terminal_proto = @import("graphics/terminal_proto.zig");
pub const terminal_geom = @import("graphics/terminal_geom.zig");
pub const terminal_size = @import("graphics/terminal_size.zig");
pub const session = @import("graphics/session.zig");
pub const semantic_meta = @import("graphics/semantic_meta.zig");

pub const csv = @import("input/csv.zig");
pub const stats = @import("science/stats.zig");
pub const matrix_input = @import("matrix_input.zig");
pub const matrix_science = @import("matrix_science.zig");
pub const matrix_backend = @import("matrix_backend.zig");
pub const figure = @import("graphics/figure.zig");
pub const layout = @import("graphics/layout.zig");

pub const image_science = @import("graphics/image_science.zig");
pub const image_layout = @import("graphics/image_layout.zig");
pub const telemetry_science = @import("graphics/telemetry_science.zig");
pub const telemetry_layout = @import("graphics/telemetry_layout.zig");
pub const fields_science = @import("graphics/fields_science.zig");
pub const fields_layout = @import("graphics/fields_layout.zig");
pub const stats_science = @import("graphics/stats_science.zig");
pub const stats_layout = @import("graphics/stats_layout.zig");

pub const Session = session.Session;
pub const TerminalProtocol = terminal_proto;
pub const Limits = scene.Limits;
pub const Value = scene.Value;

pub const exportPdf = pdf.exportPdf;
pub const exportSvg = exporter.svgModeFonts;
pub const exportPng = exporter.png;
pub const discoverFontDir = fonts.discoverDir;
pub const validateFontDir = fonts.validateDir;
