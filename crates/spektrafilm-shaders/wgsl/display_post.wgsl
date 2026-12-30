// Post adjustments in the display pass: `PostProcess::apply_rgb`
// (crates/spektrafilm-core/src/post.rs) with the same tables and the same
// f32 arithmetic, so a presented frame matches the CPU's adjusted scan.
// Appended to the display shaders, which declare `post` (a `Post`) and
// `post_tables` (decode for each channel, encode for each, then tone, `POST_LUT` values each)
// at their own bindings.

const POST_LUT: u32 = 4096u;

struct Post {
    on: u32,
    encoded: u32,
    saturation: f32,
    _pad: u32,
    luma: vec4<f32>,
}

// `lookup` in post.rs: linear interpolation in table `t` (0 to 2
// decode, 3 to 5 encode, 6 tone), sampled on [0, 1].
fn post_lookup(t: u32, x: f32) -> f32 {
    let at = clamp(x, 0.0, 1.0) * f32(POST_LUT - 1u);
    let i = min(u32(at), POST_LUT - 2u);
    let f = at - f32(i);
    let a = post_tables[t * POST_LUT + i];
    let b = post_tables[t * POST_LUT + i + 1u];
    return a + (b - a) * f;
}

// `LIFT_KNEE` and `chroma_gain` in post.rs: a pixel's colour scales with its
// luminance, except a lightened one near black, whose added light is neutral.
const POST_LIFT_KNEE: f32 = 0.05;

fn post_chroma_gain(y: f32, y2: f32) -> f32 {
    let ratio = y2 / y;
    if ratio <= 1.0 {
        return ratio;
    }
    return 1.0 + (ratio - 1.0) * min(y / POST_LIFT_KNEE, 1.0);
}

// A scan pixel, NaN-free and clipped to [0, 1], adjusted; in the scan's
// encoding, clipped too.
fn post_rgb(rgb: vec3<f32>) -> vec3<f32> {
    if post.on == 0u {
        return rgb;
    }
    var c = rgb;
    if post.encoded == 1u {
        c = vec3<f32>(post_lookup(0u, c.r), post_lookup(1u, c.g), post_lookup(2u, c.b));
    }
    let y = post.luma.r * c.r + post.luma.g * c.g + post.luma.b * c.b;
    let y2 = post_lookup(6u, sqrt(max(y, 0.0)));
    if y <= 1e-9 {
        c = vec3<f32>(y2);
    } else {
        c = y2 + (c - y) * post_chroma_gain(y, y2);
        // Above white, give up saturation rather than luminance or hue.
        let top = max(c.r, max(c.g, c.b));
        if top > 1.0 {
            let k = (1.0 - y2) / (top - y2);
            c = y2 + (c - y2) * k;
        }
    }
    var f = 1.0 + post.saturation;
    if f > 1.0 {
        // Stop at the gamut boundary, keeping the hue.
        for (var i = 0u; i < 3u; i++) {
            let d = c[i] - y2;
            if d > 0.0 {
                f = min(f, (1.0 - y2) / d);
            } else if d < 0.0 {
                f = min(f, y2 / -d);
            }
        }
    }
    c = clamp(y2 + (c - y2) * f, vec3<f32>(0.0), vec3<f32>(1.0));
    if post.encoded == 1u {
        c = vec3<f32>(post_lookup(3u, sqrt(c.r)), post_lookup(4u, sqrt(c.g)), post_lookup(5u, sqrt(c.b)));
    }
    return c;
}
