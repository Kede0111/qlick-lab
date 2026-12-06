// Qlick Lab: the print's Brightness, Shadows and Highlights, in place on the
// print density: one offset, read from a table by the mean of the three dye
// densities, added to all three, so the hue holds. The table spans mean
// densities `start` (paper white) to `end` (paper black); outside it, none.

struct Params {
    n_pixels: u32,
    count: u32,
    start: f32,
    end: f32,
}

@group(0) @binding(0) var<uniform> params: Params;
@group(0) @binding(1) var<storage, read> offsets: array<f32>;
@group(0) @binding(2) var<storage, read_write> density: array<f32>;

// Threads per workgroup; the host may lower it to what the GPU's
// compiled pipeline supports (see `WgpuBackend::workgroup_size`).
override WORKGROUP_SIZE: u32 = 1024u;

@compute @workgroup_size(WORKGROUP_SIZE)
fn main(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(num_workgroups) groups: vec3<u32>,
) {
    // 2D grid above 65535 workgroups (see `linear_dispatch_grid`).
    let idx = gid.y * groups.x * WORKGROUP_SIZE + gid.x;
    if idx >= params.n_pixels {
        return;
    }
    let base = idx * 3u;
    let mean = (density[base] + density[base + 1u] + density[base + 2u]) / 3.0;
    if !(mean > params.start && mean < params.end) || params.count < 2u {
        return;
    }
    let at = (mean - params.start) / (params.end - params.start) * f32(params.count - 1u);
    let i = min(u32(floor(at)), params.count - 2u);
    let frac = at - f32(i);
    let offset = offsets[i] + (offsets[i + 1u] - offsets[i]) * frac;
    density[base] = density[base] + offset;
    density[base + 1u] = density[base + 1u] + offset;
    density[base + 2u] = density[base + 2u] + offset;
}
