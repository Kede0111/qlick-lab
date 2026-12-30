//! What the app asks: one request a line, `{"id": …, "command": "<name>", …fields}`.

use super::*;

#[derive(Deserialize)]
pub(super) struct Request {
    pub(super) id: u64,
    #[serde(flatten)]
    pub(super) command: Command,
}

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    /// The enlarger M/Y filter shifts that print a mid-grey neutral with
    /// these settings (upstream's print balance); image-independent.
    BalancePrint {
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
    },
    Catalog,
    ExportLut {
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
        size: u32,
        output: PathBuf,
    },
    /// Unprocessed, identically framed source for the Windows original view.
    /// This does not replace the retained film render used by Save.
    /// A preset file's text (Python spektrafilm's GUI state) as the stocks
    /// and params to apply over `params`, which keeps what a preset doesn't
    /// carry (see `spektrafilm_core::presets::KEPT`). Without `params`, over
    /// the defaults: enough to check a file.
    PresetImport {
        text: String,
        #[serde(default)]
        params: Option<Box<RuntimeParams>>,
    },
    /// The settings as a preset file's text.
    PresetExport {
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
    },
    /// Qlick Lab: Auto Straighten. The angle (degrees, clockwise on screen) that levels a photograph, read from
    /// `input`, a file of `width` × `height` bytes of grey (what the canvas shows, rows from the top), written by
    /// the app (`spektrafilm_io::straighten`). `{"degrees": null}` when nothing can be trusted.
    Level {
        input: PathBuf,
        width: usize,
        height: usize,
    },
    /// Qlick Lab: Film Edges. The photograph inside the film's borders of a scan, read from `input`, a file of
    /// `width` × `height` RGB bytes (rows from the top, unrotated), written by the app (`spektrafilm_io::film_edges`):
    /// `x`, `y`, `width`, `height` and `angle` as a crop has them. `{"frame": null}` when it shows none to be sure of.
    FilmEdges {
        input: PathBuf,
        width: usize,
        height: usize,
    },
    /// The colour space a RAW's camera preview says it's in, for the Mac's
    /// Match camera brightness reference (`spektrafilm_io::brightness::
    /// preview_colour_space`): "srgb", "adobe_rgb", "other" or null.
    PreviewColourSpace {
        input: PathBuf,
    },
    /// Qlick Lab: reads a RAW again with the Daylight balance, reduced, and fits
    /// the As Shot balance to it as a matrix, so every canvas-size frame after
    /// takes its white balance from a matrix, As Shot included: no slider ever
    /// waits for the RAW to be read again. Answers As Shot's and Auto's
    /// temperature and tint in the engine's own terms, for the sliders.
    PrepareBalance {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        params: Box<RuntimeParams>,
        read_long_side: u32,
    },
    /// Qlick Lab: makes the photograph's proxy (`proxy_file`) if it hasn't one:
    /// a reduced Daylight read and its As Shot fit, which every frame up to
    /// `PROXY_LONG` pixels develops from instead of the RAW.
    MakeProxy {
        input: PathBuf,
        params: Box<RuntimeParams>,
    },
    /// Qlick Lab: the white balance eyedropper: the temperature and tint that make
    /// the photograph neutral at (`x`, `y`), fractions of its width and height
    /// from the top left, uncropped and unturned.
    PickBalance {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        params: Box<RuntimeParams>,
        x: f64,
        y: f64,
    },
    /// Qlick Lab: a lab's scan's black and white points (`reprint`). At (`x`,
    /// `y`), as `PickBalance`'s, the tone there; without, both read on the
    /// whole picture. Answers `{"black": [r, g, b], "white": [r, g, b]}`, as
    /// `reprint.black_point` and `reprint.white_point` hold them.
    ScanPoints {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        params: Box<RuntimeParams>,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
    },
    /// Qlick Lab: where a spot at (`x`, `y`) of `radius` is best mended from
    /// (spotting, `spektrafilm_core::spotting`), on the photograph as read;
    /// `end` makes it a line. Answers `{"source": [x, y]}`, fractions of the
    /// frame as the spot's.
    FindSpotSource {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        params: Box<RuntimeParams>,
        x: f64,
        y: f64,
        radius: f64,
        #[serde(default)]
        end: Option<[f64; 2]>,
        /// 0 for the best source, 1, 2… for the next ones.
        #[serde(default)]
        variant: usize,
    },
    /// Qlick Lab: the source of a heal stroke, as the offset from it in fractions of the
    /// frame: `{"offset": [dx, dy]}`. `variant` 0 for the best, 1, 2… for the next ones.
    FindHealSource {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        params: Box<RuntimeParams>,
        points: Vec<[f64; 2]>,
        radius: f64,
        #[serde(default)]
        variant: usize,
    },
    /// Qlick Lab: what the dodge and burn masks cover, to be seen over the
    /// photograph: one byte a cell, 0 to 255, written to `output`;
    /// `{"width": w, "height": h}`. `selected` alone, or all those in use.
    MaskCoverage {
        masks: Vec<spektrafilm_core::dodge_burn::Mask>,
        #[serde(default)]
        selected: Option<usize>,
        /// The photograph, for masks that keep to its edges.
        #[serde(default)]
        input: Option<PathBuf>,
        #[serde(default)]
        source_generation: u64,
        #[serde(default)]
        params: Option<RuntimeParams>,
        width: u32,
        height: u32,
        output: PathBuf,
    },
    /// Fit the graded exposure to an embedded camera-preview reference without
    /// replacing the current render or changing the decoded source.
    PlaceExposure {
        input: PathBuf,
        source_generation: u64,
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
        reference_path: PathBuf,
    },
    Render {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
        limit_preview: bool,
        preview_path: PathBuf,
        /// While a slider moves: render at this fraction of the photograph's
        /// size (the canvas resolution), a preview that is never saved.
        #[serde(default)]
        interactive_scale: Option<f32>,
        /// The crop, sent with an Image Size target only: the target describes
        /// the cropped photograph, so its extent sets the working size. The
        /// render itself is never cropped.
        #[serde(default)]
        crop: Option<Crop>,
        /// Qlick Lab: with `interactive_scale`, the long side the frame needs,
        /// so a RAW read for the first time is read only that large.
        #[serde(default)]
        read_long_side: Option<u32>,
        /// Qlick Lab: with a frame at the photograph's size, the part of it the
        /// canvas shows: x, y, width and height as fractions of the frame,
        /// uncropped and unturned. Only that part is developed and written,
        /// the same as that part of the whole frame's render; the answer's
        /// `region` says which pixels of the frame they are. Without it in
        /// the answer the whole frame was developed (params that read the
        /// whole frame), as without it in the request.
        #[serde(default)]
        region: Option<[f64; 4]>,
        /// Qlick Lab: read the print meter on this render's metering frame
        /// (Auto in Tone on the print) and answer with it in `print_meter`.
        #[serde(default)]
        print_meter: bool,
    },
    /// A small render of the current source with another film/paper or a
    /// preset, for the stock and preset previews. Independent of the main render: it never replaces the
    /// retained output (Save) nor the cached main pipeline.
    Thumbnail {
        input: PathBuf,
        #[serde(default)]
        source_generation: u64,
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
        /// The thumbnail's long edge in pixels.
        long_side: u32,
        preview_path: PathBuf,
        /// The photograph's crop. The whole frame is developed, as for the
        /// main preview, then cut, so grain and halation keep their scale.
        #[serde(default)]
        crop: Option<Crop>,
        /// A preset file's text, applied over `params` as `preset_import`
        /// applies it; its film and paper replace `film` and `paper`.
        #[serde(default)]
        preset: Option<String>,
        /// Read a RAW only as large as this thumbnail needs, where the decoder
        /// can, instead of the whole sensor: far quicker, with the same colours.
        /// The source it leaves is decoded again for anything larger.
        #[serde(default)]
        reduced_decode: bool,
        /// Only decode, as this thumbnail would, and leave what its develop
        /// leaves for a `place_exposure` after: no develop, no preview.
        #[serde(default)]
        decode_only: bool,
        /// Also read `preview_colour_space`'s answer for `input`, while it
        /// decodes, as "preview_colour_space".
        #[serde(default)]
        preview_colour_space: bool,
    },
    /// Frees the thumbnails' caches (the previews were turned off).
    ReleaseThumbnails,
    /// Frees the GPU's kept film sides (ticket 41): the editor closed or
    /// memory is short. Safe at any time; the next render just misses.
    ReleaseFilmCache,
    /// The tone graph's curve: `count` greys through film → print → scan
    /// (`spektrafilm_core::tone_curve`). Image-independent.
    ToneCurve {
        film: String,
        paper: String,
        params: Box<RuntimeParams>,
        #[serde(default)]
        count: Option<usize>,
    },
    Save {
        render_id: u64,
        output: PathBuf,
        #[serde(default)]
        save_options: spektrafilm_io::save::SaveOptions,
        /// Match the displayed preview and CLI: adjust before interpolating a
        /// straightened crop. Older clients retain their existing save order.
        #[serde(default)]
        crop_after_post: bool,
        #[serde(default)]
        border: Option<BorderStyle>,
        #[serde(default)]
        border_options: BorderOptions,
        /// Extend the border to Instagram's 3:4.
        #[serde(default)]
        instagram: bool,
        #[serde(default)]
        crop: Option<Crop>,
        /// Clockwise quarter turns. The preview is never rotated, so turning
        /// the photograph doesn't need a new render.
        #[serde(default)]
        rotate_cw: i32,
        /// Resample the saved file to this edge, after the border.
        #[serde(default)]
        fit: Option<Fit>,
    },
}

/// A request line. Params from before `io.input_interpretation` keep the
/// meaning of their input fields; see `infer_input_interpretation`.
pub(super) fn parse_request(line: &str) -> Result<Request> {
    let mut value: Value = serde_json::from_str(line)?;
    if let Some(params) = value.get_mut("params") {
        spektrafilm_core::params::infer_input_interpretation(params);
    }
    Ok(serde_json::from_value(value)?)
}
