// Qlick Lab: dodging and burning at the enlarger. In place on the print's
// log10 exposure (mid grey at 0): each pixel's exposure raised to the map's
// grade power, then times its multiplier, both read bilinearly at its place
// in the frame from small maps of the whole frame.

struct Params {
    width: u32,
    height: u32,
    map_width: u32,
    map_height: u32,
    frame_width: u32,
    frame_height: u32,
    left: u32,
    top: u32,
    graded: u32,
    pad0: u32,
    pad1: u32,
    pad2: u32,
}

@group(0) @binding(0) var<uniform> params: Params;
@group(0) @binding(1) var<storage, read> gain: array<f32>;
@group(0) @binding(2) var<storage, read_write> log_raw: array<f32>;
@group(0) @binding(3) var<storage, read> contrast: array<f32>;

// Threads per workgroup; the host may lower it to what the GPU's
// compiled pipeline supports (see `WgpuBackend::workgroup_size`).
override WORKGROUP_SIZE: u32 = 1024u;

fn along(pixel: u32, frame: u32, cells: u32) -> vec3<f32> {
    let at = clamp((f32(pixel) + 0.5) / f32(frame) * f32(cells) - 0.5, 0.0, f32(cells - 1u));
    let low = floor(at);
    let high = min(low + 1.0, f32(cells - 1u));
    return vec3<f32>(low, high, at - low);
}

@compute @workgroup_size(WORKGROUP_SIZE)
fn main(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(num_workgroups) groups: vec3<u32>,
) {
    // 2D grid above 65535 workgroups (see `linear_dispatch_grid`).
    let idx = gid.y * groups.x * WORKGROUP_SIZE + gid.x;
    if idx >= params.width * params.height {
        return;
    }
    let x = along(params.left + idx % params.width, params.frame_width, params.map_width);
    let y = along(params.top + idx / params.width, params.frame_height, params.map_height);
    let w = params.map_width;
    let i00 = u32(y.x) * w + u32(x.x);
    let i10 = u32(y.x) * w + u32(x.y);
    let i01 = u32(y.y) * w + u32(x.x);
    let i11 = u32(y.y) * w + u32(x.y);
    let g = max(bilinear(gain[i00], gain[i10], gain[i01], gain[i11], x.z, y.z), 1e-6);
    let shift = log(g) / log(10.0);
    var power = 1.0;
    if params.graded != 0u {
        power = bilinear(contrast[i00], contrast[i10], contrast[i01], contrast[i11], x.z, y.z);
    }
    let base = idx * 3u;
    log_raw[base] = log_raw[base] * power + shift;
    log_raw[base + 1u] = log_raw[base + 1u] * power + shift;
    log_raw[base + 2u] = log_raw[base + 2u] * power + shift;
}

fn bilinear(a: f32, b: f32, c: f32, d: f32, fx: f32, fy: f32) -> f32 {
    let top = a + (b - a) * fx;
    let bottom = c + (d - c) * fx;
    return top + (bottom - top) * fy;
}
