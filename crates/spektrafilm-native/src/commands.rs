//! Each command, answered.

use super::*;

/// EditorModel.readPreview rejects larger preview buffers.
pub(super) const DISPLAY_MAX_DIM: usize = 8192;

/// The last render. `image` is the scan before the post adjustments, so a
/// post-only edit reuses it; `key` is everything else the render depended on.
pub(super) struct Rendered {
    pub(super) id: u64,
    pub(super) key: Value,
    /// The response to the render, reused when only the post adjustments change.
    pub(super) response: Value,
    pub(super) source: PathBuf,
    pub(super) film: String,
    /// The render's output space and encoding: the preview space. Post, the
    /// border and resizing work in it; a save to another space converts.
    pub(super) encoding: Encoding,
    pub(super) post: PostParams,
    pub(super) image: ImageBuf,
}

pub(super) fn catalog(data: &Path) -> Result<Value> {
    let mut stocks = Vec::new();
    for entry in std::fs::read_dir(data.join("profiles"))? {
        let path = entry?.path();
        if path.extension().and_then(|x| x.to_str()) != Some("json") {
            continue;
        }
        stocks.push(path.file_stem().unwrap().to_string_lossy().into_owned());
    }
    let mut catalog = spektrafilm_core::catalog::catalog(data, stocks)?;
    // Qlick Lab: the Frontier scan, chosen as a paper is.
    if let Some(profiles) = catalog["profiles"].as_array_mut() {
        profiles.push(spektrafilm_core::lab_scan::catalog_entry());
    }
    ensure!(
        !catalog["profiles"].as_array().is_some_and(Vec::is_empty),
        "No profiles found in {}",
        data.display()
    );
    catalog["protocol"] = json!(1);
    catalog["capabilities"] = json!({"save_options": true, "crop_after_post": true, "color_space": true, "presets": true, "input_interpretation": true, "preview_color_space": true, "tone_curve": true, "place_exposure": true, "brightness_reference": true});
    // What a preset leaves as it is: a preset's thumbnail changes only with these.
    catalog["preset_kept"] = json!(presets::KEPT.iter().chain(&presets::EXPOSURE_KEPT).chain(&presets::WHITE_BALANCE_KEPT).collect::<Vec<_>>());
    Ok(catalog)
}

/// Writes the preview for the app as raw RGBA, avoiding PNG compression on
/// every slider edit. Save keeps the float output, independent of this proxy.
/// The bytes are in `DisplaySpace::of(encoding)`.
pub(super) fn write_display(
    image: &ImageBuf,
    encoding: Encoding,
    post: &PostParams,
    path: &Path,
) -> Result<(usize, usize)> {
    let post = (!post.is_identity()).then(|| PostProcess::new(post, encoding.encoded, encoding.space.name));
    let (width, height, bytes) =
        display_rgba_with_post(image, DISPLAY_MAX_DIM, encoding, post.as_ref());
    std::fs::write(path, bytes).context("Writing preview buffer")?;
    Ok((width, height))
}

/// The mean of the small square round a point of the photograph, fractions of its frame.
fn patch_mean(image: &ImageBuf, x: f64, y: f64) -> [f64; 3] {
    let (w, h) = (image.width as i64, image.height as i64);
    let (cx, cy) = (((x * w as f64) as i64).clamp(0, w - 1), ((y * h as f64) as i64).clamp(0, h - 1));
    let radius = ((w.max(h) as f64) * 0.004).round().max(2.0) as i64;
    let mut sum = [0.0f64; 3];
    let mut count = 0.0;
    for py in (cy - radius).max(0)..=(cy + radius).min(h - 1) {
        for px in (cx - radius).max(0)..=(cx + radius).min(w - 1) {
            let i = ((py * w + px) * 3) as usize;
            for c in 0..3 {
                sum[c] += image.data[i + c] as f64;
            }
            count += 1.0;
        }
    }
    sum.map(|v| v / count)
}

/// The middle tone of a small patch about (`x`, `y`), channel by channel: grain and a neighbouring white aside.
fn patch_median(image: &ImageBuf, x: f64, y: f64) -> [f64; 3] {
    let (w, h) = (image.width as i64, image.height as i64);
    let (cx, cy) = (((x * w as f64) as i64).clamp(0, w - 1), ((y * h as f64) as i64).clamp(0, h - 1));
    let radius = ((w.max(h) as f64) * 0.0013).round().max(2.0) as i64;
    std::array::from_fn(|c| {
        let mut tones: Vec<f64> = ((cy - radius).max(0)..=(cy + radius).min(h - 1))
            .flat_map(|py| ((cx - radius).max(0)..=(cx + radius).min(w - 1)).map(move |px| ((py * w + px) * 3) as usize + c))
            .map(|i| image.data[i] as f64)
            .collect();
        tones.sort_by(f64::total_cmp);
        tones[tones.len() / 2]
    })
}

/// A calibrated pipeline for `film` printed on `paper` (or scanned).
pub(super) fn build_pipeline(data: &Path, film: &str, paper: &str, params: &RuntimeParams) -> Result<Pipeline> {
    let mut params = params.clone();
    spektrafilm_core::reprint::lock(&mut params);
    spektrafilm_core::lab_scan::choose(paper, &mut params);
    let film_profile = profile::load_profile_by_name(data, film)?;
    let print_profile = profile::load_profile_by_name(data, if params.io.scan_film { film } else { paper })?;
    Pipeline::new_with_spectral(film_profile, print_profile, params, data).map_err(anyhow::Error::msg)
}

impl Session {
    pub(super) fn handle(&mut self, request: Request, data: &Path) -> Result<Value> {
        self.take_balance(false, false);
        self.take_refined();
        match request.command {
            Command::Catalog => catalog(data),
            Command::BalancePrint { film, paper, params } => {
                let started = Instant::now();
                let (m, y) = spektrafilm_core::print_balance::solve_neutral_filter_shifts(
                    profile::load_profile_by_name(data, &film)?,
                    profile::load_profile_by_name(data, &paper)?,
                    &params,
                    data,
                    spektrafilm_core::print_balance::MIDGRAY,
                )
                .map_err(anyhow::Error::msg)?;
                Ok(json!({"m_filter_shift": m, "y_filter_shift": y,
                          "elapsed_ms": started.elapsed().as_secs_f64() * 1000.0}))
            }
            Command::ExportLut { film, paper, params, size, output } => {
                let started = Instant::now();
                let cube = spektrafilm_core::lut_export::cube(data, &film, &paper, *params, size)
                    .map_err(anyhow::Error::msg)?;
                std::fs::write(&output, cube)?;
                Ok(json!({"size": size, "elapsed_ms": started.elapsed().as_secs_f64() * 1000.0}))
            }
            Command::PresetImport { text, params } => {
                let preset = presets::import(&text, data).map_err(anyhow::Error::msg)?;
                let params = presets::apply(&preset.params, &params.unwrap_or_default());
                Ok(json!({"film": preset.film, "paper": preset.paper, "params": params}))
            }
            Command::PresetExport { film, paper, params } => {
                let text = presets::export(&film, &paper, &params, data).map_err(anyhow::Error::msg)?;
                Ok(json!({"text": text}))
            }
            Command::Thumbnail {
                input, source_generation, film, paper, params, long_side, preview_path, crop, preset, reduced_decode, decode_only,
                preview_colour_space,
            } => self.thumbnail(
                input, source_generation, film, paper, params, long_side, preview_path, crop, preset, reduced_decode, decode_only,
                preview_colour_space, data,
            ),
            Command::ToneCurve { film, paper, params, count } => {
                let started = Instant::now();
                let params = spektrafilm_core::tone_curve::tone_params(&params);
                let key = preview_pipeline_cache_key(&film, &paper, &params);
                let (calibrated, cached) =
                    self.pipelines.get_or_build(&key, false, || build_pipeline(data, &film, &paper, &params))?;
                let pipeline = calibrated.clone().with_params(params);
                let built = started.elapsed();
                let curve = spektrafilm_core::tone_curve::tone_curve(&pipeline, count.unwrap_or(256));
                let ms = |d: std::time::Duration| d.as_secs_f64() * 1000.0;
                Ok(json!({
                    "stops": spektrafilm_core::tone_curve::STOPS,
                    "film": curve.film, "paper": curve.paper, "rgb": curve.rgb,
                    "cached_pipeline": cached,
                    "timing_ms": {"pipeline": ms(built), "curve": ms(started.elapsed() - built)},
                    "elapsed_ms": ms(started.elapsed()),
                }))
            }
            Command::ReleaseThumbnails => {
                self.thumbnail_source = None;
                self.pipelines.release_unpinned();
                self.thumbnail_wb_sources = Vec::new();
                Ok(json!({}))
            }
            Command::ReleaseFilmCache => {
                let bytes = self.backend.as_ref().map_or(0, |backend| backend.release_film_cache());
                Ok(json!({"released_bytes": bytes}))
            }
            Command::Level { input, width, height } => {
                let bytes = std::fs::read(&input)?;
                let gray = spektrafilm_io::straighten::Gray::from_bytes(width, height, &bytes)
                    .ok_or_else(|| anyhow::anyhow!("The picture to level is {} bytes, not {width} × {height}", bytes.len()))?;
                Ok(match spektrafilm_io::straighten::level(&gray) {
                    Some((degrees, cue)) => json!({ "degrees": degrees, "cue": cue.name() }),
                    None => json!({ "degrees": null }),
                })
            }
            Command::FilmEdges { input, width, height } => {
                let bytes = std::fs::read(&input)?;
                ensure!(Some(bytes.len()) == width.checked_mul(height).and_then(|n| n.checked_mul(3)),
                    "The scan to crop is {} bytes, not {width} × {height}", bytes.len());
                Ok(json!({ "frame": spektrafilm_io::film_edges::find(&bytes, width, height, 0.0).map(|f| json!({
                    "x": f.x, "y": f.y, "width": f.width, "height": f.height, "angle": f.angle,
                    "sides": f.sides.map(|s| s.kind.name()),
                })) }))
            }
            Command::PreviewColourSpace { input } => Ok(json!({ "colour_space": declared_preview_colour_space(&input)? })),
            Command::PrepareBalance { input, source_generation, params, read_long_side } => {
                ensure!(spektrafilm_io::is_raw(&input), "Only a RAW has a white balance to prepare");
                let lens = params.io.lens_correction;
                let interpretation = params.io.input_interpretation.clone();
                self.adopt_proxy(&input, source_generation, params.io.raw_white_balance, lens, &interpretation);
                if let Some(fit) = self.as_shot_fit.as_ref().filter(|f| f.path == input && f.generation == source_generation && f.lens == lens) {
                    return Ok(json!({"as_shot": [fit.as_shot.0, fit.as_shot.1], "auto": fit.auto.map(|(t, g)| json!([t, g])), "ready": true}));
                }
                if self.pending_balance.as_ref().is_some_and(|p| p.path == input && p.generation == source_generation && p.lens == lens) {
                    return Ok(json!({"ready": false}));
                }
                // As Shot's metering frame: the source's, which must be the As Shot read.
                let as_shot_wb = spektrafilm_io::RawWhiteBalance::default();
                let keeps = self.source_generation == source_generation
                    && self.source.as_ref().is_some_and(|s| s.current(&input, as_shot_wb, lens, &interpretation));
                ensure!(keeps, "The photograph isn't read As Shot");
                let source = &self.source.as_ref().unwrap().image;
                let as_shot_metering = self.metering.get_or_insert_with(|| spektrafilm_core::stages::filming::metering_preview(source)).clone();
                let limit = if read_long_side == 0 { 0 } else { ((read_long_side as f64 / 512.0).ceil() * 512.0 + 512.0).max(2048.0) as u32 };
                let (path, thread_interpretation) = (input.clone(), interpretation.clone());
                let read = std::thread::Builder::new().name("daylight-read".into()).spawn(move || {
                    let daylight = spektrafilm_io::RawWhiteBalance { mode: spektrafilm_io::RawWhiteBalanceMode::Daylight, ..Default::default() };
                    let loaded = spektrafilm_io::load_image_colour_limited(
                        &path, spektrafilm_io::Formats::Any, daylight, lens, &thread_interpretation, limit,
                    )?;
                    let metering = spektrafilm_core::stages::filming::metering_preview(&loaded.image);
                    Ok((loaded, metering))
                })?;
                self.pending_balance = Some(PendingBalance {
                    path: input, generation: source_generation, lens, interpretation, limit, as_shot_metering, read,
                });
                Ok(json!({"ready": false}))
            }
            Command::MakeProxy { input, params } => {
                let started = std::time::Instant::now();
                let lens = params.io.lens_correction;
                let interpretation = params.io.input_interpretation.clone();
                let Some(file) = proxy_file(&input, lens) else { return Ok(json!({"made": false})) };
                if file.exists() {
                    return Ok(json!({"made": false, "exists": true}));
                }
                // The As Shot read first, kept with its metering frame, then the Daylight one, which the decoder
                // develops from the sensor data it has just read for the first.
                let as_shot = spektrafilm_io::load_image_colour_limited(
                    &input, spektrafilm_io::Formats::Any, spektrafilm_io::RawWhiteBalance::default(), lens, &interpretation, PROXY_LONG,
                )?;
                let as_shot_metering = spektrafilm_core::stages::filming::metering_preview(&as_shot.image);
                let daylight = spektrafilm_io::RawWhiteBalance { mode: spektrafilm_io::RawWhiteBalanceMode::Daylight, ..Default::default() };
                let loaded = spektrafilm_io::load_image_colour_limited(&input, spektrafilm_io::Formats::Any, daylight, lens, &interpretation, PROXY_LONG)?;
                let read_ms = started.elapsed().as_secs_f64() * 1000.0;
                let daylight_metering = spektrafilm_core::stages::filming::metering_preview(&loaded.image);
                let as_shot_read = as_shot;
                let (matrix, as_shot, auto) = fit_balance(&daylight_metering, &as_shot_metering)
                    .context("The photograph has too few usable pixels to fit its white balance")?;
                write_proxy(&file, &loaded.image, loaded.full_size, &loaded.colour, loaded.lens_correction_supported, matrix, as_shot, auto,
                            Some(&as_shot_read.image))?;
                drop_other_proxy(&input, lens.enabled);
                Ok(json!({"made": true, "elapsed_ms": started.elapsed().as_secs_f64() * 1000.0, "read_ms": read_ms,
                    "bytes": std::fs::metadata(&file).map(|m| m.len()).unwrap_or(0)}))
            }
            Command::PickBalance { input, source_generation, params, x, y } if params.reprint.active() => {
                ensure!((0.0..=1.0).contains(&x) && (0.0..=1.0).contains(&y), "Pick a point on the photograph");
                self.spotting_source(&input, source_generation, &params)?;
                let source = self.source.as_ref().context("The photograph couldn't be read")?;
                let mut io = params.io.clone();
                io.apply_input_colour(&source.colour);
                let space = RgbColourspace::input(&io.input_color_space);
                let mean = patch_mean(&source.image, x, y)
                    .map(|v| if io.input_cctf_decoding { space.cctf.decode(v) } else { v });
                let (warmth, tint) = spektrafilm_core::reprint::neutral_filters(mean, &io.input_color_space, &params.reprint)
                    .context("That point is white or black: pick a grey with detail")?;
                Ok(json!({"warmth": warmth, "tint": tint}))
            }
            Command::ScanPoints { input, source_generation, params, x, y } => {
                ensure!(params.reprint.active(), "Only a lab's scan has its points read");
                self.spotting_source(&input, source_generation, &params)?;
                let source = self.source.as_ref().context("The photograph couldn't be read")?;
                let mut io = params.io.clone();
                io.apply_input_colour(&source.colour);
                let space = RgbColourspace::input(&io.input_color_space);
                let linear = |v: [f64; 3]| if io.input_cctf_decoding { v.map(|v| space.cctf.decode(v)) } else { v };
                let (black, white) = match (x, y) {
                    (Some(x), Some(y)) => {
                        ensure!((0.0..=1.0).contains(&x) && (0.0..=1.0).contains(&y), "Pick a point on the photograph");
                        // The film's edge is a few pixels wide: a small patch, its middle tone.
                        let at = patch_median(&source.image, x, y);
                        let v = spektrafilm_core::reprint::encoded_srgb(linear(at), &io.input_color_space).map(|v| v.clamp(0.0, 1.0));
                        (v, v.map(|v| 1.0 - v))
                    }
                    _ => spektrafilm_core::reprint::auto_points(&source.image, linear, &io.input_color_space)
                        .context("The photograph is too small to read its points")?,
                };
                Ok(json!({"black": black, "white": white}))
            }
            Command::PickBalance { input, source_generation, params, x, y } => {
                ensure!(spektrafilm_io::is_raw(&input), "Only a RAW's white balance can be picked");
                ensure!((0.0..=1.0).contains(&x) && (0.0..=1.0).contains(&y), "Pick a point on the photograph");
                let lens = params.io.lens_correction;
                let interpretation = params.io.input_interpretation.clone();
                let wb = params.io.raw_white_balance;
                self.adopt_proxy(&input, source_generation, wb, lens, &interpretation);
                // The source as it is, if it's this photograph; else read it, reduced, with the asked balance.
                let mine = self.source_generation == source_generation
                    && self.source.as_ref().is_some_and(|s| s.path == input && s.lens == lens);
                if !mine {
                    self.load_source(&input, source_generation, wb, lens, interpretation, 2560)?;
                }
                let source = self.source.as_ref().unwrap();
                // What takes a Daylight read to this source's pixels.
                let read_matrix = match source.wb.effective().mode {
                    spektrafilm_io::RawWhiteBalanceMode::AsShot => self
                        .as_shot_matrix(&input, source_generation, lens)
                        .context("The photograph's As Shot balance isn't known yet; try again in a moment")?,
                    _ => spektrafilm_io::daylight_adjustment(source.wb.effective()).context("No balance for this read")?,
                };
                let inverse = invert3(read_matrix).context("This balance can't be undone")?;
                let image = &source.image;
                let mean = patch_mean(image, x, y);
                let daylight: Vec<f64> = (0..3).map(|r| inverse[r][0] * mean[0] + inverse[r][1] * mean[1] + inverse[r][2] * mean[2]).collect();
                ensure!(daylight.iter().all(|&v| v > 1e-5), "That point is too dark to balance on: pick a light grey or a white");
                let peak = image.data.iter().fold(0.0f64, |m, &v| m.max(v as f64));
                ensure!(mean.iter().all(|&v| v < peak * 0.98), "That point is clipped: pick a grey or a white with detail");
                let (temperature, tint) = search_balance(|m| {
                    let out: Vec<f64> = (0..3).map(|r| (m[r][0] * daylight[0] + m[r][1] * daylight[1] + m[r][2] * daylight[2]).max(1e-9)).collect();
                    (out[0] / out[1]).ln().powi(2) + (out[2] / out[1]).ln().powi(2)
                })
                .context("No white balance makes that point neutral")?;
                Ok(json!({"temperature": temperature, "tint": tint}))
            }
            Command::FindSpotSource { input, source_generation, params, x, y, radius, end, variant } => {
                ensure!(x.is_finite() && y.is_finite() && radius.is_finite() && radius > 0.0, "Choose a place on the photograph");
                let image = self.spotting_source(&input, source_generation, &params)?;
                let source = spektrafilm_core::spotting::find_source(image, x, y, radius, end, variant);
                Ok(json!({"source": source}))
            }
            Command::FindHealSource { input, source_generation, params, points, radius, variant } => {
                let heal = spektrafilm_core::heal::Heal { points, radius, source_offset: None };
                ensure!(heal.valid(), "Paint over a place on the photograph");
                let image = self.spotting_source(&input, source_generation, &params)?;
                let offset = spektrafilm_core::heal::find_source(image, &heal, variant);
                Ok(json!({"offset": offset}))
            }
            Command::MaskCoverage { masks, selected, input, source_generation, params, width, height, output } => {
                ensure!(width > 0 && height > 0, "Invalid frame");
                let follows = masks.iter().any(|m| m.keep_to_edges);
                let guide = match (follows, input, params) {
                    (true, Some(input), Some(params)) => self
                        .spotting_source(&input, source_generation, &params)
                        .ok()
                        .and_then(spektrafilm_core::dodge_burn::EdgeGuide::of),
                    _ => None,
                };
                let (w, h, cover) = spektrafilm_core::dodge_burn::coverage_guided(&masks, selected, width, height, 768, guide.as_ref());
                let bytes: Vec<u8> = cover.iter().map(|c| (c.clamp(0.0, 1.0) * 255.0).round() as u8).collect();
                std::fs::write(&output, bytes).with_context(|| format!("writing {}", output.display()))?;
                Ok(json!({"width": w, "height": h}))
            }
            Command::PlaceExposure { input, source_generation, film, paper, mut params, reference_path } => {
                spektrafilm_core::film_light::resolve_by_name(&mut params, data, &film)?;
                let started = Instant::now();
                params.prep.validate().map_err(anyhow::Error::msg)?;
                params.io.raw_white_balance.validate()?;
                params.io.input_interpretation.validate()?;
                ensure!(params.io.upscale_factor.is_finite()
                    && (0.1..=1.0).contains(&params.io.upscale_factor), "Invalid working resolution");
                ensure!(RgbColourspace::find(&params.io.output_color_space).is_some(),
                    "Unknown output colour space: {}", params.io.output_color_space);
                self.adopt_proxy(&input, source_generation, params.io.raw_white_balance, params.io.lens_correction,
                                 &params.io.input_interpretation);
                let wb = params.io.raw_white_balance.effective();
                // Qlick Lab: a Daylight read (a proxy) is taken to the asked balance by its matrix; As Shot is its own read.
                let matrix = self.source.as_ref().filter(|s| {
                    s.wb.effective().mode == spektrafilm_io::RawWhiteBalanceMode::Daylight
                        && !s.current(&input, params.io.raw_white_balance, params.io.lens_correction, &params.io.input_interpretation)
                }).and_then(|_| spektrafilm_io::daylight_adjustment(wb));
                let source = self.source.as_ref().context("Open a photograph and wait for its preview before placing exposure")?;
                ensure!(self.source_generation == source_generation
                    && (matrix.is_some() || source.current(&input, params.io.raw_white_balance, params.io.lens_correction,
                                      &params.io.input_interpretation)),
                    "The photograph or RAW settings changed; wait for its current preview and try again");
                let balanced = matrix.map(|matrix| {
                    let mut image = source.image.clone();
                    apply_matrix(&mut image, matrix);
                    let metering = spektrafilm_core::stages::filming::metering_preview(&image);
                    (image, metering)
                });
                let source_image = balanced.as_ref().map_or(&source.image, |(image, _)| image);
                let reference = placement_reference(&reference_path, source_image)?;
                params.io.apply_input_colour(&source.colour);
                ensure!(RgbColourspace::find(&params.io.input_color_space).is_some(),
                    "Unknown input colour space: {}", params.io.input_color_space);
                image_size::clear(&mut params);
                let key = preview_pipeline_cache_key(&film, &paper, &params);
                // Borrow the calibrated look when possible, but keep all
                // placement work local. Save must still see the last preview.
                let mut pipeline = match self.pipelines.peek(&key) {
                    Some(pipeline) => pipeline.clone().with_params((*params).clone()),
                    None => build_pipeline(data, &film, &paper, &params)?,
                };
                if let Some(metering) = balanced.as_ref().map(|(_, metering)| metering).or(self.metering.as_ref()) {
                    pipeline = pipeline.with_metering_preview(metering.clone());
                }
                let backend = self.backend.get_or_insert_with(spektrafilm_gpu::select_backend);
                let placement = spektrafilm_core::exposure_placement::place_exposure(
                    &pipeline, source_image, &reference, backend.as_ref(),
                ).map_err(anyhow::Error::msg)?;
                let mut result = serde_json::to_value(placement)?;
                result["elapsed_ms"] = json!(started.elapsed().as_secs_f64() * 1000.0);
                Ok(result)
            }
            Command::Save {
                render_id,
                output,
                save_options,
                crop_after_post,
                border,
                border_options,
                instagram,
                crop,
                rotate_cw,
                fit,
            } => {
                let Rendered {
                    id,
                    source,
                    film,
                    encoding,
                    post,
                    image,
                    ..
                } = self.output.as_mut().context("No preview to save")?;
                let (encoding, encoded) = (*encoding, encoding.encoded);
                ensure!(
                    *id == render_id,
                    "The preview changed; wait for the current render and try again"
                );
                ensure!(
                    source != &output,
                    "Choose a different output path to preserve the source"
                );
                if let Some(crop) = &crop {
                    crop.validate()?;
                }
                save_options.check(&output)?;
                let metadata = spektrafilm_io::read_metadata(source);
                // The render is the unclipped scan; Post, crop, border and resize
                // work on it as the file will hold it. Clipping in place keeps
                // memory flat, and the display clips the same way.
                spektrafilm_core::pipeline::clip_to_display(image, encoded);
                let image = &*image;
                let adjusted_before = (crop_after_post && !post.is_identity())
                    .then(|| PostProcess::new(post, encoded, encoding.space.name).applied(image));
                let image = adjusted_before.as_ref().unwrap_or(image);
                // Crop in the unrotated orientation, then rotate, then add the border.
                let cropped = crop.map(|crop| crop.apply(image));
                let image = cropped.as_ref().unwrap_or(image);
                let adjusted = (!crop_after_post && !post.is_identity())
                    .then(|| PostProcess::new(post, encoded, encoding.space.name).applied(image));
                let image = adjusted.as_ref().unwrap_or(image);
                let rotated =
                    (rotate_cw.rem_euclid(4) != 0).then(|| image.clone().rotated_cw(rotate_cw));
                let image = rotated.as_ref().unwrap_or(image);
                let bordered = match border {
                    Some(style) => {
                        let bordered =
                            add_border(image, style, &border_options, film, encoding, data)?;
                        Some(if instagram {
                            extend_for_instagram(&bordered, style, &border_options, encoding)
                        } else {
                            bordered
                        })
                    }
                    None => None,
                };
                let image = bordered.as_ref().unwrap_or(image);
                let resized = fit.and_then(|fit| resize::fit(image, fit, encoding));
                let image = resized.as_ref().unwrap_or(image);
                // Saved in the preview's space, the file holds the render's
                // values. Another space gets the preview's colours, clipped to
                // the smaller of the two gamuts (relative colorimetric).
                let space = RgbColourspace::find(&save_options.color_space)
                    .with_context(|| format!("Unknown colour space: {}", save_options.color_space))?;
                let converted = (space.name != encoding.space.name).then(|| {
                    let mut converted = image.clone();
                    convert_output(&mut converted, encoding.space.name, space.name, encoded);
                    converted
                });
                let image = converted.as_ref().unwrap_or(image);
                let save_options = spektrafilm_io::save::SaveOptions { linear: !encoded, ..save_options };
                spektrafilm_io::save::save_image_with_options(image, &output, metadata.as_ref(), &save_options)?;
                Ok(json!({"saved": output}))
            }
            Command::Render {
                input,
                source_generation,
                film,
                paper,
                mut params,
                limit_preview,
                preview_path,
                interactive_scale,
                crop,
                read_long_side,
                region,
                print_meter: meter_asked,
            } => {
                let started = Instant::now();
                ensure!(
                    region.is_none_or(|r| r.iter().all(|v| v.is_finite() && (0.0..=1.0).contains(v)) && r[2] > 0.0 && r[3] > 0.0),
                    "Invalid region"
                );
                ensure!(
                    params.io.upscale_factor.is_finite()
                        && (0.1..=1.0).contains(&params.io.upscale_factor),
                    "Invalid working resolution"
                );
                ensure!(
                    interactive_scale.is_none_or(|s| s.is_finite() && s > 0.0),
                    "Invalid interactive scale"
                );
                // The preview space: the app sends the export's colour space,
                // so the preview judges the export's gamut.
                ensure!(
                    RgbColourspace::find(&params.io.output_color_space).is_some(),
                    "Unknown output colour space: {}",
                    params.io.output_color_space
                );
                // Qlick Lab: a lab's finished scan takes nothing of the film's.
                spektrafilm_core::reprint::lock(&mut params);
                // Qlick Lab: Film light balances for this film.
                spektrafilm_core::film_light::resolve_by_name(&mut params, data, &film)?;
                spektrafilm_core::lab_scan::settle_keys(&mut params, data, &film, &paper)?;
                params.io.raw_white_balance.validate()?;
                params.settings.serial_grain = false;
                params.prep.validate().map_err(anyhow::Error::msg)?;
                // Applied to the display and on save, so the pipeline runs without them.
                let post = std::mem::take(&mut params.post);
                let wb = params.io.raw_white_balance;
                let lens = params.io.lens_correction;
                let interpretation = params.io.input_interpretation.clone();
                interpretation.validate()?;
                self.adopt_proxy(&input, source_generation, wb, lens, &interpretation);
                // Qlick Lab: a canvas-size frame of a RAW that has to be read again (its
                // white balance changed) is read reduced, which takes a fraction of the
                // whole read; the whole photograph is read again when it's asked for.
                let read_limit = match (interactive_scale.filter(|&s| s < 1.0), self.source.as_ref()) {
                    (Some(scale), Some(known))
                        if self.source_generation == source_generation
                            && known.path == input
                            && spektrafilm_io::is_raw(&input) =>
                    {
                        let long = known.full.0.max(known.full.1) as f64;
                        let wanted = ((long * scale as f64 / 512.0).ceil() * 512.0 + 512.0).max(2048.0);
                        if wanted >= long * 0.75 { 0 } else { wanted as u32 }
                    }
                    // Not read yet: as large as the app says the frame needs.
                    (Some(_), _) if spektrafilm_io::is_raw(&input) => read_long_side
                        .map(|side| ((side as f64 / 512.0).ceil() * 512.0 + 512.0).max(2048.0) as u32)
                        .unwrap_or(0),
                    _ => 0,
                };
                // Qlick Lab: a canvas-size frame of a RAW takes its white balance from
                // a Daylight read and the balance's matrix, as the decoder does itself
                // after developing at D65, unless the source is read with it already.
                let exact = self.source_generation == source_generation
                    && self.source.as_ref().is_some_and(|s| s.current(&input, wb, lens, &interpretation));
                // Any preview frame, zoomed in or not: the export alone decodes the RAW with its balance. As Shot is the
                // decoder's own balance, read as such (from the proxy's As Shot read when it can), as the export has it:
                // no matrix from a Daylight read comes to the same colours.
                let mut balance = (!exact && spektrafilm_io::is_raw(&input))
                    .then(|| spektrafilm_io::daylight_adjustment(wb.effective()))
                    .flatten();
                let asked_wb = wb;
                let wb = if balance.is_some() {
                    spektrafilm_io::RawWhiteBalance { mode: spektrafilm_io::RawWhiteBalanceMode::Daylight, ..Default::default() }
                } else {
                    wb
                };
                // Qlick Lab: a limited preview (12 MP at most) of a RAW whose size is known is read no larger than it
                // shows, not whole to be reduced after: a 60 MP photograph then takes a third of the time and of
                // the memory. The whole photograph is read when the limit is lifted, and for the export.
                let read_limit = match self.source.as_ref() {
                    Some(known)
                        if interactive_scale.is_none_or(|s| s >= 1.0)
                            && limit_preview
                            && self.source_generation == source_generation
                            && known.path == input
                            && spektrafilm_io::is_raw(&input) =>
                    {
                        let long = f64::from(known.full.0.max(known.full.1));
                        image_size::resolve(&params, known.full, crop.as_ref()).map_or(0, |size| {
                            let shown = preview_cap(size.working, true);
                            let shown = f64::from(shown.0.max(shown.1));
                            if shown < long * 0.75 { shown as u32 + 16 } else { 0 }
                        })
                    }
                    _ => read_limit,
                };
                // Qlick Lab: a reduced read that has the frame's pixels already (a proxy under a canvas no larger)
                // isn't read again for the margin a new read would take. One that hasn't them (a proxy under a
                // large canvas, a zoom) shows this frame from what it has, at once, while the larger read comes on
                // a thread of its own and takes its place for the frames after: the app asks again while the
                // answer says `refining`. A Daylight read, which a matrix takes to any balance, or an As Shot one.
                let mut refine = None;
                let read_limit = match (interactive_scale.filter(|&s| s < 1.0), self.source.as_ref()) {
                    (Some(scale), Some(known))
                        if self.source_generation == source_generation && known.current(&input, wb, lens, &interpretation) =>
                    {
                        match known.reduced_to {
                            Some(read) => {
                                let needed = known.full.0.max(known.full.1) as f64 * scale as f64;
                                let have = f64::from(known.image.width.max(known.image.height));
                                if needed <= have {
                                    read
                                } else if matches!(
                                    wb.effective().mode,
                                    spektrafilm_io::RawWhiteBalanceMode::Daylight | spektrafilm_io::RawWhiteBalanceMode::AsShot
                                ) {
                                    // Within a tenth, the frame is as sharp as the canvas can tell.
                                    if needed > have * 1.1 {
                                        refine = Some(read_limit);
                                    }
                                    read
                                } else {
                                    read_limit
                                }
                            }
                            None => read_limit,
                        }
                    }
                    _ => read_limit,
                };
                if let Some(limit) = refine {
                    let read_wb = wb.effective();
                    if !self.pending_source.as_ref().is_some_and(|pending| pending.serves(&input, read_wb, source_generation, lens, limit)) {
                        let (path, thread_interpretation) = (input.clone(), interpretation.clone());
                        let read = std::thread::Builder::new().name("larger-read".into()).spawn(move || {
                            let loaded = spektrafilm_io::load_image_colour_limited(
                                &path, spektrafilm_io::Formats::Any, read_wb, lens, &thread_interpretation, limit,
                            )?;
                            let metering = spektrafilm_core::stages::filming::metering_preview(&loaded.image);
                            Ok((loaded, metering))
                        })?;
                        self.pending_source = Some(PendingSource {
                            path: input.clone(), wb: read_wb, generation: source_generation, lens, interpretation: interpretation.clone(), limit, read,
                        });
                    }
                } else if self.pending_source.as_ref().is_some_and(|pending| pending.path != input || pending.generation != source_generation) {
                    // Another photograph's: its read ends by itself, and is dropped.
                    self.pending_source = None;
                }
                let refining = self.pending_source.as_ref().is_some_and(|pending| pending.path == input && pending.generation == source_generation);
                self.load_source(&input, source_generation, wb, lens, interpretation, read_limit)?;
                let t_load = started.elapsed();
                let Source { image: source, colour: input_colour, lens_correction_supported, full, .. } =
                    self.source.as_ref().unwrap();
                let full = *full;
                // RAW and decoded files are the engine's linear sRGB; manual
                // pass-through keeps the params' input fields, as 0.8 did.
                params.io.apply_input_colour(input_colour);
                if (params.camera.auto_exposure || balance.is_some() || meter_asked) && self.metering.is_none() {
                    self.metering = Some(spektrafilm_core::stages::filming::metering_preview(source));
                }
                if balance.is_some() && self.metering.as_ref().is_some_and(is_grey) {
                    balance = None;
                }
                // The metering frame as balanced: what a read with this balance meters.
                let balanced_metering = balance.and_then(|matrix| {
                    self.metering.as_ref().map(|frame| {
                        let mut frame = frame.clone();
                        apply_matrix(&mut frame, matrix);
                        frame
                    })
                });
                let (source_width, source_height) = full;
                // The uncapped frame an export develops, and the photograph the
                // crop cuts from it; an invalid or too-large request fails here,
                // before anything is allocated at that size.
                let size = image_size::resolve(&params, (source_width, source_height), crop.as_ref())?;
                image_size::clear(&mut params);
                // The photograph's preview, at most 12 MP if limited; an
                // interactive render is a smaller frame of it that never
                // enlarges the source.
                let photo_dimensions = preview_cap(size.working, limit_preview);
                let dimensions = match interactive_scale.filter(|&s| s < 1.0) {
                    Some(s) => within(interactive_dimensions(photo_dimensions, s, (source_width, source_height)), source),
                    None => photo_dimensions,
                };
                // The resolved size, not the crop: panning a crop, or any crop
                // with the same working size, reuses the render.
                let render_key = json!({
                    "input": input, "source_generation": source_generation, "film": film,
                    "paper": paper, "params": params, "limit_preview": limit_preview,
                    "interactive_scale": interactive_scale, "working": size.working,
                    "region": region.filter(|_| interactive_scale.is_none_or(|s| s >= 1.0)).map(|r| frame_window(r, photo_dimensions)),
                    // Qlick Lab: a source that took another's place (a larger read) develops again.
                    "source_loads": self.source_loads,
                    // Show mask is never written out with the params, so it is keyed here: toggled, it develops again.
                    "halation_mask": params.film_render.halation.show_mask,
                });
                let reused = self.output.take().filter(|last| last.key == render_key);
                if let Some(last) = reused {
                    write_display(&last.image, last.encoding, &post, &preview_path)?;
                    let mut response = last.response.clone();
                    // Edge rounding moves the crop's pixels with its position.
                    response["photo_crop_width"] = json!(size.photo.0);
                    response["photo_crop_height"] = json!(size.photo.1);
                    response["elapsed_ms"] = json!(started.elapsed().as_secs_f64() * 1000.0);
                    response["refining"] = json!(refining);
                    // Qlick Lab: Auto asks for the meter on the very frame already developed, so this is where it
                    // is read; never the answer the last render gave.
                    response["print_meter"] = Value::Null;
                    if meter_asked {
                        let key = preview_pipeline_cache_key(&film, &paper, &params);
                        let (calibrated, _) = self.pipelines.get_or_build(&key, true, || build_pipeline(data, &film, &paper, &params))?;
                        let pipeline = calibrated.clone().with_params((*params).clone());
                        let metering = balanced_metering.as_ref().or(self.metering.as_ref());
                        response["print_meter"] = json!(metering.and_then(|m| pipeline.print_meter(m)));
                    }
                    self.output = Some(Rendered {
                        id: request.id,
                        post,
                        ..last
                    });
                    return Ok(response);
                }
                let key = preview_pipeline_cache_key(&film, &paper, &params);
                let t_before_pipeline = started.elapsed();
                let before_build = started.elapsed();
                let (calibrated, cached_pipeline) =
                    self.pipelines.get_or_build(&key, true, || build_pipeline(data, &film, &paper, &params))?;
                let mut pipeline = calibrated.clone().with_params((*params).clone());
                let pipeline_ms = (started.elapsed() - before_build).as_secs_f64() * 1000.0;
                if let Some(metering) = balanced_metering.as_ref().or(self.metering.as_ref()) {
                    pipeline = pipeline.with_metering_preview(metering.clone());
                }
                // The tone graph's histogram: the photograph's film exposure,
                // from the metering frame (the whole frame, before spatial effects).
                // Prep's exposure is a uniform gain, so it shifts the stops like
                // the camera's; its other controls reshape them, so then the
                // frame goes through Prep and is counted as exposed.
                let histogram = {
                    let metering = match &balanced_metering {
                        Some(frame) => frame,
                        None => &*self
                            .metering
                            .get_or_insert_with(|| spektrafilm_core::stages::filming::metering_preview(source)),
                    };
                    let ae = if params.camera.auto_exposure { pipeline.metering_film_raw(metering).1 } else { params.io.as_shot_base_ev() };
                    let reshaped = params.prep.reshapes();
                    let mut stops_key = format!("{}|{source_generation}|{}", input.display(), key);
                    if balance.is_some() {
                        stops_key += &format!("|wb{}|{}", asked_wb.effective().temperature, asked_wb.effective().tint);
                    }
                    if reshaped {
                        stops_key += &format!("|{:?}|{ae}|{}", params.prep, params.camera.exposure_compensation_ev);
                    }
                    if self.film_stops.as_ref().is_none_or(|(old, _)| old != &stops_key) {
                        let raw = if reshaped {
                            pipeline.metering_film_raw_prepared(metering, ae).map_err(anyhow::Error::msg)?
                        } else {
                            pipeline.metering_film_raw(metering).0
                        };
                        self.film_stops = Some((stops_key, spektrafilm_core::tone_curve::raw_stops(&raw)));
                    }
                    let ev = if reshaped { 0.0 } else { ae + params.camera.exposure_compensation_ev as f64 + params.prep.exposure_ev as f64 };
                    let counts = spektrafilm_core::tone_curve::film_histogram(&self.film_stops.as_ref().unwrap().1, ev, 128);
                    json!({"stops": spektrafilm_core::tone_curve::STOPS, "ev": ev, "counts": counts})
                };
                // Qlick Lab: the print meter, when Auto in Tone on the print asks for it, on the whole frame's
                // metering frame (at whatever size the canvas shows the frame: the meter reads a coarse grid).
                let print_meter = meter_asked
                    .then(|| balanced_metering.as_ref().or(self.metering.as_ref()).and_then(|m| pipeline.print_meter(m)))
                    .flatten();
                let whole_frame = dimensions == photo_dimensions;
                let backend = self
                    .backend
                    .get_or_insert_with(spektrafilm_gpu::select_backend);
                // Qlick Lab: the part of the frame the canvas shows, developed with the margin its blurs read.
                use spektrafilm_core::pipeline::Window;
                let asked = region
                    .filter(|_| whole_frame && pipeline.windows(backend.as_ref()))
                    .map(|r| frame_window(r, dimensions))
                    .and_then(|[x, y, width, height]| {
                        let window = Window { x, y, width, height };
                        let grown = window.grown(pipeline.window_margin(dimensions.0, dimensions.1), dimensions);
                        // Nearly the whole frame: develop it, and keep it.
                        let (part, frame) = (u64::from(grown.width) * u64::from(grown.height), u64::from(dimensions.0) * u64::from(dimensions.1));
                        (part * 4 <= frame * 3).then_some((window, grown))
                    });
                let kept = |developed: ImageBuf, window: Window, grown: Window| {
                    let inner = Window { x: window.x - grown.x, y: window.y - grown.y, ..window };
                    (inner.cut(&developed), window)
                };
                // Prep's base is the whole frame's, so it works on the frame before the cut; without it the
                // part is cut first, and the frame is neither copied for its balance nor sent whole.
                let prep_whole = (!params.prep.is_identity() && !params.prep.is_exposure_only()) || !params.spotting.is_identity();
                let mut part = None;
                if let Some((window, grown)) = asked.filter(|_| !prep_whole) {
                    let base = working_source(source, &mut self.scaled, dimensions, rescale_preview_input_fast);
                    let mut cut = grown.cut(base);
                    let pixels = match balance {
                        Some(matrix) => {
                            apply_matrix(&mut cut, matrix);
                            let effective = asked_wb.effective();
                            balance_name(&(dimensions, effective.temperature.to_bits() ^ effective.mode as u64, effective.tint.to_bits(), self.source_loads))
                        }
                        None => self.source_loads,
                    };
                    // Strokes that keep to edges follow the whole frame's, as the whole frame's develop does.
                    let guide = if params.dodge_burn.follows_edges() {
                        let key = (dimensions, pixels);
                        if self.edge_guide.as_ref().is_none_or(|(kept, _)| *kept != key) {
                            self.edge_guide = spektrafilm_core::dodge_burn::EdgeGuide::of_balanced(base, balance)
                                .map(|guide| (key, std::sync::Arc::new(guide)));
                        }
                        self.edge_guide.as_ref().map(|(_, guide)| guide.clone())
                    } else {
                        None
                    };
                    // A slot of its own: the screen's frame under it keeps its film side too.
                    part = pipeline
                        .clone()
                        .with_film_cache(3, pixels)
                        .with_cut_window(grown, dimensions)
                        .with_edge_guide(guide)
                        .process_resident_borrowed(&cut, backend.as_ref())
                        .map(|developed| kept(developed, window, grown));
                }
                let working = if part.is_some() {
                    None
                } else {
                    Some(if whole_frame && balance.is_none() {
                    pipeline = pipeline.with_prepared_frame(self.prepared_photo.clone()).with_film_cache(0, self.source_loads);
                    working_source(
                        source,
                        &mut self.scaled,
                        dimensions,
                        rescale_preview_input_fast,
                    )
                } else {
                    let base = if whole_frame {
                        working_source(source, &mut self.scaled, dimensions, rescale_preview_input_fast)
                    } else {
                        working_source(source, &mut self.interactive, dimensions, downsample_area)
                    };
                    if let Some(matrix) = balance {
                        let effective = asked_wb.effective();
                        let mode = effective.mode as u64;
                        let balance_key: BalanceKey =
                            (dimensions, effective.temperature.to_bits() ^ mode, effective.tint.to_bits(), self.source_loads);
                        if self.balanced.as_ref().is_none_or(|(kept, _)| *kept != balance_key) {
                            self.balanced = None;
                            self.prepared_balanced.clear();
                            let mut image = base.clone();
                            apply_matrix(&mut image, matrix);
                            self.balanced = Some((balance_key, image));
                        }
                        // A name of its own for the film-side cache: these pixels change with the balance.
                        let name = balance_name(&balance_key);
                        pipeline = pipeline.with_prepared_frame(self.prepared_balanced.clone()).with_film_cache(2, name);
                        &self.balanced.as_ref().unwrap().1
                    } else {
                        pipeline = pipeline.with_prepared_frame(self.prepared_interactive.clone()).with_film_cache(1, self.source_loads);
                        base
                    }
                })
                };
                let t_working = started.elapsed();
                if let (None, Some((window, grown)), Some(working)) = (&part, asked, working) {
                    part = pipeline
                        .clone()
                        .with_window(Some(grown))
                        .process_resident_borrowed(working, backend.as_ref())
                        .map(|developed| kept(developed, window, grown));
                }
                let window = part.as_ref().map(|(_, window)| *window);
                let (output, used_backend) = match (part, working) {
                    (Some((output, _)), _) => (output, backend.name()),
                    (None, Some(working)) if pipeline.params.io.scan_film && pipeline.film.is_positive() => {
                        pipeline.process_with_backend(working.clone(), backend.as_ref())
                    }
                    (None, Some(working)) => pipeline
                        .process_resident_borrowed(working, backend.as_ref())
                        .map(|output| (output, backend.name()))
                        .unwrap_or_else(|| pipeline.process_with_backend(working.clone(), backend.as_ref())),
                    (None, None) => unreachable!("a frame without a part has its working image"),
                };
                let encoding = Encoding::new(&params.io.output_color_space, params.io.output_cctf_encoding);
                let (width, height) = write_display(&output, encoding, &post, &preview_path)?;
                if std::env::var_os("QLICK_RENDER_LOG").is_some() {
                    eprintln!(
                        "helper render: load={:.0} metering={:.0} pipeline={:.0} histogram+working={:.0} process+write={:.0} total={:.0} read_limit={} balance={} dims={:?}",
                        t_load.as_secs_f64() * 1000.0,
                        (t_before_pipeline - t_load).as_secs_f64() * 1000.0,
                        pipeline_ms,
                        (t_working - t_before_pipeline).as_secs_f64() * 1000.0 - pipeline_ms,
                        (started.elapsed() - t_working).as_secs_f64() * 1000.0,
                        started.elapsed().as_secs_f64() * 1000.0,
                        read_limit,
                        balance.is_some(),
                        dimensions
                    );
                }
                // At the uncapped working size the output is byte-identical to
                // a Fast (GPU) export, so the app can save it instead of
                // rendering again. The display proxy's limit doesn't matter:
                // Save uses this float output.
                // Qlick Lab: nor when its white balance is a matrix's: the export decodes it exactly.
                let export_resolution = (output.width, output.height) == size.working && balance.is_none() && window.is_none();
                let response = json!({
                    "width": width, "height": height, "output_width": output.width, "output_height": output.height,
                    "photo_width": photo_dimensions.0, "photo_height": photo_dimensions.1,
                    "working_width": size.working.0, "working_height": size.working.1,
                    "photo_crop_width": size.photo.0, "photo_crop_height": size.photo.1,
                    "source_width": source_width, "source_height": source_height,
                    "export_resolution": export_resolution,
                    "raw": spektrafilm_io::is_raw(&input), "backend": used_backend,
                    "input_colour": input_colour,
                    "lens_correction_supported": lens_correction_supported,
                    "output_color_space": encoding.space.name,
                    "display_color_space": DisplaySpace::of(encoding).name(),
                    "elapsed_ms": started.elapsed().as_secs_f64() * 1000.0,
                    "film_histogram": histogram,
                    "print_meter": print_meter,
                    "cached_pipeline": cached_pipeline, "pipeline_ms": pipeline_ms,
                    "refining": refining,
                });
                let mut response = response;
                if let Some(window) = window {
                    response["region"] = json!([window.x, window.y, window.width, window.height]);
                }
                if let Some(fit) = self.as_shot_fit.as_ref().filter(|f| f.path == input && f.generation == source_generation) {
                    response["as_shot_balance"] = json!([fit.as_shot.0, fit.as_shot.1]);
                    response["auto_balance"] = fit.auto.map_or(Value::Null, |(t, g)| json!([t, g]));
                }
                self.output = Some(Rendered {
                    id: request.id,
                    key: render_key,
                    response: response.clone(),
                    source: input,
                    film,
                    encoding,
                    post,
                    image: output,
                });
                Ok(response)
            }
        }
    }
}
