//! The stocks' and the presets' thumbnails.

use super::*;

/// The source decoded with another RAW white balance, reduced to the largest
/// frame a thumbnail develops (`THUMBNAIL_FRAME_MAX`).
pub(super) struct WbSource {
    /// Effective (`RawWhiteBalance::effective`).
    pub(super) wb: spektrafilm_io::RawWhiteBalance,
    pub(super) colour: spektrafilm_io::InputColour,
    pub(super) image: ImageBuf,
    /// The auto-exposure metering frame of this decode.
    pub(super) metering: ImageBuf,
    /// Read reduced, at no more than `THUMBNAIL_FRAME_MAX`.
    pub(super) reduced: bool,
}

/// The longest frame developed for a cropped thumbnail.
pub(super) const THUMBNAIL_FRAME_MAX: u32 = 1280;

/// Qlick Lab: the bound for a frame asked larger than Negs's thumbnails (its loupe
/// and Comparaison, up to 4096). Unchanged for every size Negs itself asks.
pub(super) fn frame_max(long_side: u32) -> u32 {
    THUMBNAIL_FRAME_MAX.max(long_side)
}

/// White balances kept for preset thumbnails (few presets differ).
const THUMBNAIL_WB_SOURCES: usize = 4;

/// The frame developed for a thumbnail: large enough that the crop fills
/// `long_side`, within a bound (a tight crop then gets fewer pixels).
pub(super) fn thumbnail_dimensions((width, height): (u32, u32), long_side: u32, crop: Option<&Crop>) -> (u32, u32) {
    let (fraction_w, fraction_h) = crop.map_or((1.0, 1.0), |c| (c.width, c.height));
    let cropped_long = (width as f64 * fraction_w).max(height as f64 * fraction_h).max(1.0);
    let frame_long = (width.max(height) as f64 * long_side as f64 / cropped_long).min(frame_max(long_side) as f64);
    let scale = frame_long / width.max(height) as f64;
    if scale >= 1.0 {
        (width, height)
    } else {
        (((width as f64 * scale).round() as u32).max(1), ((height as f64 * scale).round() as u32).max(1))
    }
}

impl Session {
    pub(super) fn thumbnail(
        &mut self,
        input: PathBuf,
        source_generation: u64,
        mut film: String,
        mut paper: String,
        mut params: Box<RuntimeParams>,
        long_side: u32,
        preview_path: PathBuf,
        crop: Option<Crop>,
        preset: Option<String>,
        reduced_decode: bool,
        decode_only: bool,
        colour_space: bool,
        data: &Path,
    ) -> Result<Value> {
        let started = Instant::now();
        // Qlick Lab: up to 4096 (Negs stops at 1024). Its loupe and its
        // Comparaison develop a photograph at the size it's looked at, with
        // this same command, so they show what the thumbnail and the export do.
        ensure!((16..=4096).contains(&long_side), "Invalid thumbnail size");
        let preset_applied = preset.is_some();
        if let Some(text) = preset {
            let preset = presets::import(&text, data).map_err(anyhow::Error::msg)?;
            params = Box::new(presets::apply(&preset.params, &params));
            (film, paper) = (preset.film, preset.paper);
        }
        // Qlick Lab: a lab's finished scan takes nothing of the film's.
        spektrafilm_core::reprint::lock(&mut params);
        // Qlick Lab: Film light balances for this thumbnail's film.
        spektrafilm_core::film_light::resolve_by_name(&mut params, data, &film)?;
        spektrafilm_core::lab_scan::settle_keys(&mut params, data, &film, &paper)?;
        if let Some(crop) = &crop {
            crop.validate()?;
        }
        ensure!(
            RgbColourspace::find(&params.io.output_color_space).is_some(),
            "Unknown output colour space: {}",
            params.io.output_color_space
        );
        params.io.raw_white_balance.validate()?;
        params.settings.serial_grain = false;
        let post = std::mem::take(&mut params.post);
        let interpretation = params.io.input_interpretation.clone();
        interpretation.validate()?;
        let (wb, lens) = (params.io.raw_white_balance, params.io.lens_correction);
        // Qlick Lab: the photograph's proxy, if it has one, rather than its RAW (a whole read excepted). A preset's
        // balance never changes the read the canvas keeps.
        if reduced_decode || decode_only {
            let kept = self.source.as_ref().filter(|s| self.source_generation == source_generation && s.path == input && s.lens == lens);
            let read = if preset_applied { kept.map_or(wb, |s| s.wb) } else { wb };
            self.adopt_proxy(&input, source_generation, read, lens, &interpretation);
        }
        // A preset whose RAW white balance isn't the photograph's needs a
        // decode of its own. It gets a reduced copy here, so the main render
        // keeps its decoded source. (A preset keeps the lens correction and
        // the interpretation, so only the white balance can differ.)
        // Qlick Lab: not while the source is a Daylight read: a matrix takes it to the preset's balance.
        let daylight_read = self.source_generation == source_generation
            && self.source.as_ref().is_some_and(|s| {
                s.path == input && s.lens == lens && s.wb.effective().mode == spektrafilm_io::RawWhiteBalanceMode::Daylight
            });
        // As Shot is the decoder's own balance, never a matrix away from Daylight.
        let matrix_reaches = spektrafilm_io::daylight_adjustment(wb.effective()).is_some();
        let own_decode = preset_applied
            && spektrafilm_io::is_raw(&input)
            && self.source_generation == source_generation
            && !(daylight_read && matrix_reaches)
            && self.source.as_ref().is_some_and(|s| s.path == input && s.wb.effective() != wb.effective());
        ensure!(!decode_only || !preset_applied, "A preset's thumbnail can't be decoded alone");
        // Qlick Lab: while the source is a Daylight read kept for the canvas's
        // frames, this takes its white balance from the same matrix instead of
        // reading the RAW again with it (and the canvas reading it back after).
        let daylight = spektrafilm_io::RawWhiteBalance { mode: spektrafilm_io::RawWhiteBalanceMode::Daylight, ..Default::default() };
        let mut balance = (!own_decode
            && spektrafilm_io::is_raw(&input)
            && self.source_generation == source_generation
            && self.source.as_ref().is_some_and(|s| s.current(&input, daylight, lens, &interpretation) && !s.current(&input, wb, lens, &interpretation)))
            .then(|| spektrafilm_io::daylight_adjustment(wb.effective()))
            .flatten();
        let read_wb = if balance.is_some() { daylight } else { wb };
        // The camera preview's colour space beside the decode, which takes
        // far longer: the match needs both.
        let declared = std::thread::scope(|scope| -> Result<Option<Option<&'static str>>> {
            let declared = colour_space.then(|| scope.spawn(|| declared_preview_colour_space(&input)));
            if !own_decode {
                let limit = if reduced_decode { reduced_read_side(long_side, crop.as_ref()) } else { 0 };
                self.load_source(&input, source_generation, read_wb, lens, interpretation.clone(), limit)?;
            }
            declared.map(|thread| thread.join().map_err(|_| anyhow::anyhow!("Reading the preview's colour space failed"))?).transpose()
        })?;
        let decoded = started.elapsed();
        let Source { full, reduced_to, .. } = self.source.as_ref().unwrap();
        let (full, mut reduced) = (*full, reduced_to.is_some());
        // The thumbnail is the whole frame; Image Size describes the export.
        image_size::clear(&mut params);
        let dimensions = thumbnail_dimensions(full, long_side, crop.as_ref());
        let (working, metering) = if own_decode {
            // Qlick Lab: As Shot read as it is; any other balance a Daylight read and its matrix, one read for them all.
            let own_matrix = spektrafilm_io::daylight_adjustment(wb.effective());
            let wb = if own_matrix.is_some() { daylight } else { wb };
            let found = self.thumbnail_wb_sources.iter().position(|s| s.wb == wb.effective() && s.reduced == reduced_decode);
            let index = match found {
                Some(index) => index,
                None => {
                    let limit = if reduced_decode { THUMBNAIL_FRAME_MAX } else { 0 };
                    let loaded = spektrafilm_io::load_image_colour_limited(
                        &input, spektrafilm_io::Formats::Any, wb, lens, &interpretation, limit,
                    )?;
                    let metering = spektrafilm_core::stages::filming::metering_preview(&loaded.image);
                    // The largest frame any thumbnail develops, so a new crop
                    // reduces this copy instead of decoding again.
                    let largest = within(thumbnail_dimensions(full, THUMBNAIL_FRAME_MAX, None), &loaded.image);
                    let image = if largest == (loaded.image.width, loaded.image.height) {
                        loaded.image
                    } else {
                        downsample_area(&loaded.image, largest)
                    };
                    if self.thumbnail_wb_sources.len() >= THUMBNAIL_WB_SOURCES {
                        self.thumbnail_wb_sources.remove(0);
                    }
                    self.thumbnail_wb_sources.push(WbSource {
                        wb: wb.effective(), colour: loaded.colour, image, metering, reduced: reduced_decode,
                    });
                    self.thumbnail_wb_sources.len() - 1
                }
            };
            let entry = self.thumbnail_wb_sources.remove(index);
            params.io.apply_input_colour(&entry.colour);
            reduced = entry.reduced;
            let dimensions = within(dimensions, &entry.image);
            let working = if dimensions == (entry.image.width, entry.image.height) {
                entry.image.clone()
            } else {
                downsample_area(&entry.image, dimensions)
            };
            let mut working = working;
            let mut metering = Some(entry.metering.clone());
            self.thumbnail_wb_sources.push(entry);
            if let Some(matrix) = own_matrix.filter(|_| !metering.as_ref().is_some_and(is_grey)) {
                apply_matrix(&mut working, matrix);
                if let Some(frame) = metering.as_mut() {
                    apply_matrix(frame, matrix);
                }
            }
            (working, metering)
        } else {
            let Source { image: source, colour, .. } = self.source.as_ref().unwrap();
            params.io.apply_input_colour(colour);
            if (params.camera.auto_exposure || balance.is_some()) && self.metering.is_none() {
                self.metering = Some(spektrafilm_core::stages::filming::metering_preview(source));
            }
            if balance.is_some() && self.metering.as_ref().is_some_and(is_grey) {
                balance = None;
            }
            // A decode alone develops nothing, so it has no frame to shrink.
            let mut working = if decode_only {
                ImageBuf::from_data(1, 1, vec![Default::default(); 3])
            } else {
                let dimensions = within(dimensions, source);
                working_source(source, &mut self.thumbnail_source, dimensions, downsample_area).clone()
            };
            let mut metering = self.metering.clone().filter(|_| params.camera.auto_exposure || balance.is_some());
            if let Some(matrix) = balance {
                apply_matrix(&mut working, matrix);
                if let Some(frame) = metering.as_mut() {
                    apply_matrix(frame, matrix);
                }
            }
            (working, metering)
        };
        let resampled = started.elapsed();
        let key = preview_pipeline_cache_key(&film, &paper, &params);
        let (calibrated, cached) =
            self.pipelines.get_or_build(&key, false, || build_pipeline(data, &film, &paper, &params))?;
        let mut pipeline = calibrated.clone().with_params((*params).clone());
        if let Some(metering) = metering {
            pipeline = pipeline.with_metering_preview(metering);
        }
        let built = started.elapsed();
        let ms = |d: std::time::Duration| d.as_secs_f64() * 1000.0;
        if decode_only {
            return Ok(json!({
                "source_width": full.0, "source_height": full.1, "reduced_decode": reduced,
                "raw": spektrafilm_io::is_raw(&input),
                "preview_colour_space": declared.flatten(), "elapsed_ms": ms(started.elapsed()), "cached_pipeline": cached,
            }));
        }
        let backend = self.backend.get_or_insert_with(spektrafilm_gpu::select_backend);
        let (output, used_backend) = pipeline.process_with_backend(working, backend.as_ref());
        let cropped = crop.map(|crop| crop.apply(&output));
        let output = cropped.as_ref().unwrap_or(&output);
        let processed = started.elapsed();
        let encoding = Encoding::new(&params.io.output_color_space, params.io.output_cctf_encoding);
        let (width, height) = write_display(output, encoding, &post, &preview_path)?;
        let mut result = json!({
            "width": width, "height": height, "backend": used_backend,
            "display_color_space": DisplaySpace::of(encoding).name(),
            // The photograph's whole size, for a camera brightness match and the
            // layout, even from a reduced read.
            "source_width": full.0, "source_height": full.1, "reduced_decode": reduced,
            "elapsed_ms": ms(started.elapsed()), "cached_pipeline": cached,
            "timing_ms": {"decode": ms(decoded), "resample": ms(resampled - decoded),
                "pipeline": ms(built - resampled), "process": ms(processed - built),
                "write": ms(started.elapsed() - processed)},
        });
        if let Some(declared) = declared {
            result["preview_colour_space"] = json!(declared);
        }
        Ok(result)
    }
}
