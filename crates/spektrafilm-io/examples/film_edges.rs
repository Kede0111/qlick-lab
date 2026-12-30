//! What `film_edges` finds in pictures already reduced to its reading size, one JSON line each.
//!
//! `cargo run --release -p spektrafilm-io --example film_edges -- scan.png …`

use rayon::prelude::*;
use spektrafilm_io::film_edges;

fn main() -> anyhow::Result<()> {
    let files: Vec<String> = std::env::args().skip(1).collect();
    let lines: Vec<String> = files
        .par_iter()
        .map(|file| {
            let picture = image::open(file)?.to_rgb8();
            let (w, h) = (picture.width() as usize, picture.height() as usize);
            let started = std::time::Instant::now();
            let found = film_edges::find(picture.as_raw(), w, h, 0.0025);
            let ms = started.elapsed().as_secs_f64() * 1000.0;
            Ok(match found {
                Some(f) => serde_json::json!({
                    "file": file, "ms": ms, "size": [w, h], "rect": [f.x, f.y, f.width, f.height], "angle": f.angle,
                    "sides": f.sides.map(|e| serde_json::json!([e.kind.name(), e.depth, e.slope.to_degrees(), e.vote])),
                }),
                None => serde_json::json!({ "file": file, "ms": ms, "rect": null }),
            }
            .to_string())
        })
        .collect::<anyhow::Result<_>>()?;
    println!("{}", lines.join("\n"));
    Ok(())
}
