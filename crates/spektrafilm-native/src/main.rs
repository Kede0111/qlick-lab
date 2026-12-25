//! Private, serial JSON-lines protocol for the native macOS client.
//! stdout is protocol-only; diagnostics go to stderr. EOF releases all caches.
use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use serde_json::{Value, json};
use spektrafilm_core::{
    image_size,
    params::RuntimeParams,
    pipeline::Pipeline,
    post::{PostParams, PostProcess},
    presets,
    preview::*,
    profile,
};
use spektrafilm_gpu::ComputeBackend;
use spektrafilm_io::{
    border::{BorderOptions, BorderStyle, add_border, extend_for_instagram},
    crop::Crop,
    encoding::Encoding,
    resize::{self, Fit},
};
use spektrafilm_core::stages::scanning::convert_output;
use spektrafilm_math::{colorspace::RgbColourspace, image::ImageBuf};
use std::{
    io::{BufRead, Write},
    path::{Path, PathBuf},
    time::Instant,
};

mod balance;
mod commands;
mod pipelines;
mod protocol;
mod proxy;
mod source;
#[cfg(test)]
mod tests;
mod thumbnail;
use balance::*;
use commands::*;
use protocol::*;
use source::*;
use thumbnail::*;
use proxy::{PROXY_LONG, drop_other_proxy, proxy_file, read_proxy, write_proxy};

#[derive(Default)]
struct Session {
    source_generation: u64,
    backend: Option<Box<dyn ComputeBackend>>,
    source: Option<Source>,
    /// The source resized to the working/preview dimensions, so edits that
    /// don't change the size skip a full-resolution resample.
    scaled: Option<((u32, u32), ImageBuf)>,
    /// The same for interactive renders, kept beside `scaled` so a drag
    /// after a full-size render doesn't resample the source again.
    interactive: Option<((u32, u32), ImageBuf)>,
    /// Prep's output for the photograph-size and the interactive frame (see
    /// `Pipeline::with_prepared_frame`): each slot only ever sees its frame's
    /// one resample of `source` per size, and is replaced with the source.
    prepared_photo: spektrafilm_core::prep::PreparedFrame,
    prepared_interactive: spektrafilm_core::prep::PreparedFrame,
    /// Qlick Lab: the interactive frame of a Daylight read, taken to the
    /// asked white balance by its matrix (`balance_matrix`), so a canvas-size
    /// render follows the temperature and tint without reading the RAW again.
    balanced: Option<(BalanceKey, ImageBuf)>,
    prepared_balanced: spektrafilm_core::prep::PreparedFrame,
    /// Qlick Lab: As Shot as a matrix from a Daylight read (`PrepareBalance`).
    as_shot_fit: Option<AsShotFit>,
    /// Qlick Lab: that Daylight read, under way on a thread of its own while renders go on.
    pending_balance: Option<PendingBalance>,
    /// Qlick Lab: a larger Daylight read than the source (a proxy, or a reduced read the canvas has outgrown),
    /// under way on a thread of its own while frames go on from what there is.
    pending_source: Option<PendingSource>,
    /// The source's auto-exposure metering frame. Every render of the source,
    /// at any preview or working size, meters it, as the exporter does, so
    /// the preview's exposure is the export's.
    metering: Option<ImageBuf>,
    /// Calibrated pipelines for every command that renders (ticket 29).
    pipelines: pipelines::Pipelines,
    output: Option<Rendered>,
    /// The source reduced for stock and preset thumbnails.
    thumbnail_source: Option<((u32, u32), ImageBuf)>,
    /// Reduced sources for preset thumbnails whose RAW white balance isn't
    /// the main source's, most recent last.
    thumbnail_wb_sources: Vec<WbSource>,
    /// The metering frame's film exposure in stops for the tone graph's
    /// histogram, keyed by the source and the render pipeline.
    film_stops: Option<(String, Vec<[f32; 3]>)>,
    /// Counts the sources decoded: with a slot and a size it names a working
    /// frame's pixels for the backend's film-side cache (ticket 41).
    source_loads: u64,
    /// Qlick Lab: the whole frame's guide for strokes that keep to edges, for the parts of it the canvas shows,
    /// by the frame's size and its pixels' name.
    edge_guide: Option<(((u32, u32), u64), std::sync::Arc<spektrafilm_core::dodge_burn::EdgeGuide>)>,
}

fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .init();
    let args: Vec<_> = std::env::args_os().collect();
    if args.len() != 3 || args[1] != "--data-dir" {
        bail!("Usage: spektrafilm-native --data-dir PATH");
    }
    let data = PathBuf::from(&args[2]);
    let mut session = Session::default();
    let mut stdout = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let line = line?;
        let id = serde_json::from_str::<Value>(&line)
            .ok()
            .and_then(|v| v["id"].as_u64())
            .unwrap_or(0);
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<Value> {
            session.handle(parse_request(&line)?, &data)
        }))
        .unwrap_or_else(|_| {
            // A panicked GPU/decoder may have invalidated its cached state.
            session = Session::default();
            Err(anyhow::anyhow!(
                "The image engine failed. Try a different image or settings."
            ))
        });
        let response = match result {
            Ok(result) => json!({"id": id, "result": result}),
            Err(error) => json!({"id": id, "error": format!("{error:#}")}),
        };
        serde_json::to_writer(&mut stdout, &response)?;
        writeln!(stdout)?;
        stdout.flush()?;
    }
    Ok(())
}
