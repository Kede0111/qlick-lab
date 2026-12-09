// Qlick Lab: dodging and burning at the enlarger. In place on the print's
// log10 exposure: each pixel's exposure times the map's multiplier at its
// place in the frame, read bilinearly from a small map of the whole frame.

struct Params {
    width: u32,
    height: u32,
    map_width: u32,
    map_height: u32,
    frame_width: u32,
    frame_height: u32,
    left: u32,
    top: u32,
}

@group(0) @binding(0) var<uniform> params: Params;
@group(0) @binding(1) var<storage, read> gain: array<f32>;
@group(0) @binding(2) var<storage, read_write> log_raw: array<f32>;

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
    let g00 = gain[u32(y.x) * w + u32(x.x)];
    let g10 = gain[u32(y.x) * w + u32(x.y)];
    let g01 = gain[u32(y.y) * w + u32(x.x)];
    let g11 = gain[u32(y.y) * w + u32(x.y)];
    let top = g00 + (g10 - g00) * x.z;
    let bottom = g01 + (g11 - g01) * x.z;
    let g = max(top + (bottom - top) * y.z, 1e-6);
    let shift = log(g) / log(10.0);
    let base = idx * 3u;
    log_raw[base] = log_raw[base] + shift;
    log_raw[base + 1u] = log_raw[base + 1u] + shift;
    log_raw[base + 2u] = log_raw[base + 2u] + shift;
}
