//! The photograph being worked on: how it is read, reduced, kept as a proxy and resized.

use super::*;

/// Qlick Lab: a region in fractions of a frame as that frame's pixels (x, y,
/// width, height): every pixel it touches, within the frame.
pub(super) fn frame_window([x, y, width, height]: [f64; 4], (frame_width, frame_height): (u32, u32)) -> [u32; 4] {
    let (w, h) = (f64::from(frame_width), f64::from(frame_height));
    let left = ((x * w).floor() as u32).min(frame_width.saturating_sub(1));
    let top = ((y * h).floor() as u32).min(frame_height.saturating_sub(1));
    let right = (((x + width) * w).ceil() as u32).clamp(left + 1, frame_width.max(left + 1));
    let bottom = (((y + height) * h).ceil() as u32).clamp(top + 1, frame_height.max(top + 1));
    [left, top, right - left, bottom - top]
}

/// The long side a reduced read needs for a thumbnail's frame
/// ([`thumbnail_dimensions`]) without knowing the photograph's size: the crop's
/// shorter fraction bounds how much larger than `long_side` the frame can be.
pub(super) fn reduced_read_side(long_side: u32, crop: Option<&Crop>) -> u32 {
    let fraction = crop.map_or(1.0, |c| c.width.min(c.height)).max(1e-6);
    ((long_side as f64 / fraction).ceil().min(frame_max(long_side) as f64) as u32).max(long_side)
}

/// `dimensions` within `image`: a reduced read can round a pixel under the
/// frame its full size calls for.
pub(super) fn within((width, height): (u32, u32), image: &ImageBuf) -> (u32, u32) {
    (width.min(image.width), height.min(image.height))
}

/// Qlick Lab: a larger Daylight read on a thread of its own, to take the source's place once it's in.
pub(super) struct PendingSource {
    pub(super) path: PathBuf,
    /// Daylight, or As Shot: the read it makes larger.
    pub(super) wb: spektrafilm_io::RawWhiteBalance,
    pub(super) generation: u64,
    pub(super) lens: spektrafilm_io::LensCorrection,
    pub(super) interpretation: spektrafilm_io::InputInterpretation,
    /// The long side asked for; 0 is the whole photograph.
    pub(super) limit: u32,
    pub(super) read: std::thread::JoinHandle<Result<(spektrafilm_io::LoadedImage, ImageBuf)>>,
}

impl PendingSource {
    /// Whether this read is `input`'s, at least `limit` large.
    pub(super) fn serves(&self, input: &Path, wb: spektrafilm_io::RawWhiteBalance, generation: u64, lens: spektrafilm_io::LensCorrection, limit: u32) -> bool {
        self.path == input && self.wb == wb && self.generation == generation && self.lens == lens && (self.limit == 0 || (limit != 0 && limit <= self.limit))
    }
}

/// The decoded input, and what it was decoded with: a RAW's white balance
/// and a non-RAW file's interpretation each need a new decode.
pub(super) struct Source {
    pub(super) path: PathBuf,
    /// The photograph's whole size; `image`'s unless the read was reduced.
    pub(super) full: (u32, u32),
    /// The long side a reduced read was asked for; None when it is whole.
    pub(super) reduced_to: Option<u32>,
    pub(super) wb: spektrafilm_io::RawWhiteBalance,
    pub(super) lens: spektrafilm_io::LensCorrection,
    pub(super) lens_correction_supported: bool,
    pub(super) interpretation: spektrafilm_io::InputInterpretation,
    pub(super) colour: spektrafilm_io::InputColour,
    pub(super) image: ImageBuf,
}

impl Source {
    pub(super) fn current(
        &self,
        path: &Path,
        wb: spektrafilm_io::RawWhiteBalance,
        lens: spektrafilm_io::LensCorrection,
        interpretation: &spektrafilm_io::InputInterpretation,
    ) -> bool {
        self.path == path
            && if spektrafilm_io::is_raw(path) {
                // Qlick Lab: a preset's unused temperature and tint read the same.
                self.wb.effective() == wb.effective() && self.lens == lens
            } else {
                &self.interpretation == interpretation
            }
    }

    /// Large enough for a read limited to `max_long_side` (0 is whole).
    fn covers(&self, max_long_side: u32) -> bool {
        self.reduced_to.is_none_or(|read| max_long_side != 0 && max_long_side <= read)
    }
}

/// `preview_colour_space`'s answer for `input`: "srgb", "adobe_rgb", "other" or None.
pub(super) fn declared_preview_colour_space(input: &Path) -> Result<Option<&'static str>> {
    use spektrafilm_io::brightness::{Declared, preview_colour_space};
    let file = std::fs::read(input).with_context(|| format!("Couldn't read {}", input.display()))?;
    Ok(preview_colour_space(&file).map(|declared| match declared {
        Declared::Srgb => "srgb",
        Declared::AdobeRgb => "adobe_rgb",
        Declared::Other => "other",
    }))
}

/// References are small, upright, complete camera frames. Decode their ICC/
/// transfer metadata through the same colour-managed loader as other images;
/// the solver receives linear sRGB, never encoded PNG samples mistaken for light.
pub(super) fn placement_reference(path: &Path, source: &ImageBuf) -> Result<ImageBuf> {
    let metadata = std::fs::metadata(path).context("Reading camera-preview reference")?;
    ensure!(metadata.is_file() && metadata.len() <= 32 * 1024 * 1024,
        "The camera-preview reference must be a PNG smaller than 32 MB");
    let reader = image::ImageReader::open(path)?.with_guessed_format()?;
    ensure!(reader.format() == Some(image::ImageFormat::Png), "The camera-preview reference must be a PNG");
    let (width, height) = reader.into_dimensions()?;
    ensure!((2..=2048).contains(&width) && (2..=2048).contains(&height),
        "The camera-preview reference must be between 2 and 2048 pixels on each side");
    let reference = spektrafilm_io::load_image(path, spektrafilm_io::Formats::Any)?;
    let aspect = reference.width as f64 / reference.height as f64;
    let source_aspect = source.width as f64 / source.height as f64;
    ensure!((aspect / source_aspect - 1.0).abs() <= 0.02,
        "The camera-preview reference must show the whole photograph with matching orientation");
    ensure!(reference.data.iter().all(|v| v.is_finite()), "The camera-preview reference contains invalid pixels");
    Ok(reference)
}

/// The source at `dimensions`. A resampled copy is kept until the source or
/// the size changes, so ordinary edits don't resample the full image again.
pub(super) fn working_source<'a>(
    source: &'a ImageBuf,
    scaled: &'a mut Option<((u32, u32), ImageBuf)>,
    dimensions: (u32, u32),
    resample: fn(&ImageBuf, (u32, u32)) -> ImageBuf,
) -> &'a ImageBuf {
    if dimensions == (source.width, source.height) {
        *scaled = None;
        return source;
    }
    if scaled.as_ref().is_none_or(|(size, _)| *size != dimensions) {
        *scaled = None; // release the previous size before allocating
        *scaled = Some((dimensions, resample(source, dimensions)));
    }
    &scaled.as_ref().unwrap().1
}

impl Session {
    /// Qlick Lab: the larger read asked for by a frame that showed from a smaller source (`pending_source`), once
    /// it's in: it takes the source's place if the photograph is still the one open, read the same way.
    pub(super) fn take_refined(&mut self) {
        if !self.pending_source.as_ref().is_some_and(|pending| pending.read.is_finished()) {
            return;
        }
        let pending = self.pending_source.take().unwrap();
        let Ok(Ok((loaded, metering))) = pending.read.join() else {
            if std::env::var_os("QLICK_RENDER_LOG").is_some() {
                eprintln!("helper refine: the larger read failed");
            }
            return;
        };
        let smaller = self.source_generation == pending.generation
            && self.source.as_ref().is_some_and(|s| {
                s.current(&pending.path, pending.wb, pending.lens, &pending.interpretation)
                    && s.image.width.max(s.image.height) < loaded.image.width.max(loaded.image.height)
            });
        if !smaller {
            return;
        }
        if std::env::var_os("QLICK_RENDER_LOG").is_some() {
            eprintln!("helper refine: {}×{} takes the source's place", loaded.image.width, loaded.image.height);
        }
        let reduced = loaded.full_size != (loaded.image.width, loaded.image.height);
        self.install_read(
            pending.path,
            pending.wb,
            pending.generation,
            pending.lens,
            pending.interpretation,
            loaded.image,
            loaded.full_size,
            reduced.then_some(pending.limit),
            loaded.colour,
            loaded.lens_correction_supported,
            metering,
        );
    }

    /// Qlick Lab: a read made aside (Daylight, or As Shot) becomes the source, with its caches cleared as a new read
    /// clears them.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn install_read(
        &mut self,
        path: PathBuf,
        wb: spektrafilm_io::RawWhiteBalance,
        generation: u64,
        lens: spektrafilm_io::LensCorrection,
        interpretation: spektrafilm_io::InputInterpretation,
        image: ImageBuf,
        full: (u32, u32),
        reduced_to: Option<u32>,
        colour: spektrafilm_io::InputColour,
        lens_correction_supported: bool,
        metering: ImageBuf,
    ) {
        self.source = None;
        self.scaled = None;
        self.interactive = None;
        self.prepared_photo = Default::default();
        self.prepared_interactive = Default::default();
        self.balanced = None;
        self.prepared_balanced = Default::default();
        self.thumbnail_source = None;
        self.thumbnail_wb_sources = Vec::new();
        self.film_stops = None;
        self.source_loads += 1;
        if let Some(backend) = &self.backend {
            backend.release_film_cache();
        }
        self.source = Some(Source { path, full, reduced_to, wb, lens, lens_correction_supported, interpretation, colour, image });
        self.metering = Some(metering);
        self.source_generation = generation;
    }

    /// Qlick Lab: the photograph as read, for spotting: the source there is,
    /// if it's this photograph; else read reduced.
    pub(super) fn spotting_source(&mut self, input: &Path, source_generation: u64, params: &RuntimeParams) -> Result<&ImageBuf> {
        let lens = params.io.lens_correction;
        let interpretation = params.io.input_interpretation.clone();
        self.adopt_proxy(input, source_generation, params.io.raw_white_balance, lens, &interpretation);
        let mine = self.source_generation == source_generation
            && self.source.as_ref().is_some_and(|s| s.path == input && s.lens == lens);
        if !mine {
            self.load_source(input, source_generation, params.io.raw_white_balance, lens, interpretation, 3000)?;
        }
        Ok(&self.source.as_ref().context("The photograph couldn't be read")?.image)
    }

    /// Qlick Lab: a photograph whose proxy is on disk takes it as its source at once, with its As Shot fit: no RAW
    /// is read for anything up to `PROXY_LONG` pixels. As Shot (`wb`) takes its As Shot read, the decoder's own
    /// balance as the export has it; any other balance its Daylight read, which a matrix takes to it. Done when the
    /// photograph opens (a new generation), and when its balance goes to or from As Shot. True if it did.
    pub(super) fn adopt_proxy(
        &mut self,
        input: &Path,
        generation: u64,
        wb: spektrafilm_io::RawWhiteBalance,
        lens: spektrafilm_io::LensCorrection,
        interpretation: &spektrafilm_io::InputInterpretation,
    ) -> bool {
        let as_shot = wb.effective().mode == spektrafilm_io::RawWhiteBalanceMode::AsShot;
        if self.source_generation == generation
            && self.source.as_ref().is_some_and(|s| {
                s.path == input && s.lens == lens && (s.wb.effective().mode == spektrafilm_io::RawWhiteBalanceMode::AsShot) == as_shot
            })
        {
            return false;
        }
        let Some(file) = proxy_file(input, lens) else { return false };
        let started = std::time::Instant::now();
        let Ok(proxy) = read_proxy(&file, as_shot) else { return false };
        let read_wb = if as_shot {
            spektrafilm_io::RawWhiteBalance::default()
        } else {
            spektrafilm_io::RawWhiteBalance { mode: spektrafilm_io::RawWhiteBalanceMode::Daylight, ..Default::default() }
        };
        // Its last use, so the app removes the least recently used first.
        if let Ok(handle) = std::fs::File::options().write(true).open(&file) {
            let _ = handle.set_modified(std::time::SystemTime::now());
        }
        self.pending_balance = None;
        let metering = spektrafilm_core::stages::filming::metering_preview(&proxy.image);
        let reduced = proxy.full != (proxy.image.width, proxy.image.height);
        let long = proxy.image.width.max(proxy.image.height);
        self.as_shot_fit = Some(AsShotFit {
            path: input.to_path_buf(), generation, lens, matrix: as_shot_balance_matrix(proxy.as_shot).unwrap_or(proxy.matrix), as_shot: proxy.as_shot, auto: proxy.auto,
        });
        self.install_read(
            input.to_path_buf(),
            read_wb,
            generation,
            lens,
            interpretation.clone(),
            proxy.image,
            proxy.full,
            reduced.then_some(long),
            proxy.colour,
            proxy.lens_supported,
            metering,
        );
        if std::env::var_os("QLICK_RENDER_LOG").is_some() {
            eprintln!("helper proxy: {} ({}) read in {:.0} ms", input.display(), if as_shot { "as shot" } else { "daylight" },
                started.elapsed().as_secs_f64() * 1000.0);
        }
        true
    }

    pub(super) fn load_source(
        &mut self,
        input: &Path,
        source_generation: u64,
        wb: spektrafilm_io::RawWhiteBalance,
        lens: spektrafilm_io::LensCorrection,
        interpretation: spektrafilm_io::InputInterpretation,
        max_long_side: u32,
    ) -> Result<()> {
        let reload = self.source_generation != source_generation
            || self.source.as_ref().is_none_or(|source| {
                !source.current(input, wb, lens, &interpretation) || !source.covers(max_long_side)
            });
        if reload {
            // Qlick Lab: a Daylight read under way for this photograph is what a balanced frame wants: wait for it
            // rather than read the RAW twice at once. As Shot reads the RAW with its own balance.
            if wb.effective().mode != spektrafilm_io::RawWhiteBalanceMode::AsShot
                && self.pending_balance.as_ref().is_some_and(|p| p.path == input && p.generation == source_generation)
            {
                self.take_balance(true, true);
                let still = self.source_generation != source_generation
                    || self.source.as_ref().is_none_or(|source| {
                        !source.current(input, wb, lens, &interpretation) || !source.covers(max_long_side)
                    });
                if !still {
                    return Ok(());
                }
            }
            // Release the last source's caches before decoding the next.
            self.source = None;
            self.scaled = None;
            self.interactive = None;
            self.prepared_photo = Default::default();
            self.prepared_interactive = Default::default();
            self.balanced = None;
            self.prepared_balanced = Default::default();
            self.metering = None;
            self.thumbnail_source = None;
            self.thumbnail_wb_sources = Vec::new();
            self.film_stops = None;
            self.source_loads += 1;
            if let Some(backend) = &self.backend {
                backend.release_film_cache();
            }
            let loaded = spektrafilm_io::load_image_colour_limited(
                input,
                spektrafilm_io::Formats::Any,
                wb,
                lens,
                &interpretation,
                max_long_side,
            )?;
            let reduced = loaded.full_size != (loaded.image.width, loaded.image.height);
            self.source = Some(Source {
                path: input.to_path_buf(),
                full: loaded.full_size,
                reduced_to: reduced.then_some(max_long_side),
                wb,
                lens,
                lens_correction_supported: loaded.lens_correction_supported,
                interpretation,
                colour: loaded.colour,
                image: loaded.image,
            });
            self.source_generation = source_generation;
        }
        Ok(())
    }
}
