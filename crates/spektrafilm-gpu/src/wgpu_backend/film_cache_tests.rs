use super::*;
use spektrafilm_math::spectral::TcLut;

fn leak<T>(v: T) -> &'static T {
    Box::leak(Box::new(v))
}

/// Every optional stage on, so each input has something to change.
fn params() -> crate::FilmChainParams<'static> {
    let rows = |n: usize, x: f64| -> &'static [[f64; 3]] { leak(vec![[x, x + 0.1, x + 0.2]; n]).as_slice() };
    let values = |n: usize, x: f64| -> &'static [f64] { leak((0..n).map(|i| x + i as f64).collect::<Vec<_>>()).as_slice() };
    let langmuir = crate::LangmuirGpuParams { k: [1.0, 2.0, 3.0], x_ref: [0.5; 3], saturating: [true, true, false] };
    crate::FilmChainParams {
        image: leak(ImageBuf::new(4, 2)),
        image_key: None,
        film_cache: None,
        front: crate::FrontPass::Hanatos2025 {
            tc_lut: leak(TcLut { size: 2, channels: 3, data: vec![0.25; 12] }),
            rgb_to_adapted_xyz: [[1.0, 0.1, 0.2], [0.3, 1.0, 0.4], [0.5, 0.6, 1.0]],
            guard: false,
        },
        film_log_exposure: values(5, -2.0),
        film_density_curves_normalized: rows(5, 0.1),
        film_channel_density: rows(81, 0.3),
        film_base_density: values(81, 0.05),
        print_illuminant: values(81, 1.0),
        print_sensitivity: rows(81, 0.2),
        print_normalization_factor: 1.5,
        print_log_exposure: values(5, -1.0),
        print_density_curves: rows(5, 0.4),
        print_channel_density: rows(81, 0.6),
        print_base_density: values(81, 0.02),
        preflash: [0.0; 3],
        viewing_illuminant: values(81, 2.0),
        scan_normalization: 100.0,
        scan_xyz_to_rgb: leak([[3.2, -1.5, -0.5], [-1.0, 1.9, 0.0], [0.05, -0.2, 1.05]]),
        bw_xyz_remap: None,
        scan_film: false,
        lab_scan: None,
        halation: Some(crate::HalationGpuParams {
            scatter_amount: 1.0,
            scatter_core_px: [1.0, 1.1, 1.2],
            scatter_tail_px: [2.0, 2.1, 2.2],
            scatter_tail_weight: [0.7, 0.6, 0.6],
            halation_amount: 1.0,
            halation_a_tot: [0.03, 0.01, 0.0],
            halation_first_sigma_px: [10.0, 11.0, 12.0],
            halation_n_bounces: 3,
            halation_bounce_decay: 0.5,
            halation_renormalize: true,
            source: Some([1.0, 1.0, 3.0]),
            mask: false,
        }),
        dir_couplers: Some(crate::DirCouplersGpuParams {
            couplers_matrix_scaled: [[0.3, 0.1, 0.0], [0.1, 0.3, 0.1], [0.0, 0.1, 0.3]],
            density_max: [2.0, 2.1, 2.2],
            is_positive: false,
            donor: Some(langmuir),
            receiver: None,
            diffusion_size_px: 5.0,
            diffusion_tail_px: 20.0,
            diffusion_tail_weight: 0.2,
            density_curves_0: rows(5, 0.15),
            log_exposure: values(5, -2.0),
        }),
        grain: Some(crate::GrainGpuParams {
            interp_x: vec![[0.0; 3], [1.0; 3]],
            positive: false,
            interp_inv_dx: vec![[1.0; 3], [0.0; 3]],
            curves_layers: vec![[0.5; 3]; 6],
            density_min_layers: vec![[0.0; 3]; 3],
            density_max_layers: vec![[1.0; 3]; 3],
            n_particles_per_pixel: vec![[100.0; 3]; 3],
            dye_cloud_sigma_px: vec![[0.5; 3]; 3],
            grain_uniformity: [0.98; 3],
            density_min: [0.03; 3],
            micro_structure: Some([0.1, 0.5]),
            blur_px: 0.6,
            mult_usm: None,
            base_seed: 7,
            monochrome: false,
            luminance_only: false,
        }),
        glare: Some(crate::GlareGpuParams { mu: -3.0, sigma: 0.5, blur_px: 0.5, base_seed: 42, rgb_offset: [0.01; 3] }),
        gamut: None,
        unsharp: Some(crate::UnsharpGpuParams { sigma_px: 0.7, amount: 0.7 }),
        camera_lens_blur_px: Some(1.5),
        scanner_lens_blur_px: None,
        highlight_boost: Some(crate::HighlightBoostGpuParams { boost_ev: 0.5, boost_range: 0.3, protect_ev: 1.0 }),
        diffusion: Some(crate::DiffusionGpuPlan {
            d: 2,
            small_w: 2,
            small_h: 1,
            p_s: 0.1,
            sigmas: vec![1.0, 2.0],
            coeffs: vec![[0.1; 3], [0.2; 3]],
            psf: crate::DiffusionPsf { radius: 4, components: [vec![(1.0, 0.5)], vec![(1.1, 0.5)], vec![(1.2, 0.5)]] },
        }),
        enlarger_diffusion: None,
        print_exposure_scale: 1.0,
        print_local: None,
        print_tone: None,
        output_cctf_encoding: true,
        output_encode_matrix: [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]],
        window: Some(crate::ChainWindow { x: 1, y: 2, frame_width: 9 }),
    }
}

type Edit = fn(&mut crate::FilmChainParams<'static>);

#[test]
fn film_side_signature_changes_with_every_film_input_and_nothing_after() {
    let signature = |p: &crate::FilmChainParams<'_>| film_side_signature(p, b"frame 1", 0);
    let base = signature(&params());
    assert_eq!(base, signature(&params()), "the signature is deterministic");
    assert_ne!(base, film_side_signature(&params(), b"frame 2", 0), "the image's name");

    let film: &[(&str, Edit)] = &[
        ("image size", |p| p.image = leak(ImageBuf::new(2, 4))),
        ("tc LUT", |p| p.front = crate::FrontPass::Hanatos2025 {
            tc_lut: leak(TcLut { size: 2, channels: 3, data: vec![0.25000001; 12] }),
            rgb_to_adapted_xyz: [[1.0, 0.1, 0.2], [0.3, 1.0, 0.4], [0.5, 0.6, 1.0]],
            guard: false,
        }),
        ("exposure (front matrix)", |p| p.front = crate::FrontPass::Hanatos2025 {
            tc_lut: leak(TcLut { size: 2, channels: 3, data: vec![0.25; 12] }),
            rgb_to_adapted_xyz: [[1.0, 0.1, 0.2], [0.3, 1.0, 0.4], [0.5, 0.6, 1.0000001]],
            guard: false,
        }),
        ("spectral guard", |p| p.front = crate::FrontPass::Hanatos2025 {
            tc_lut: leak(TcLut { size: 2, channels: 3, data: vec![0.25; 12] }),
            rgb_to_adapted_xyz: [[1.0, 0.1, 0.2], [0.3, 1.0, 0.4], [0.5, 0.6, 1.0]],
            guard: true,
        }),
        ("film log exposure", |p| p.film_log_exposure = leak(vec![-2.0, -1.0, 0.0, 1.0, 2.5]).as_slice()),
        ("film curves", |p| p.film_density_curves_normalized = leak(vec![[0.1, 0.2, 0.3]; 6]).as_slice()),
        ("highlight boost off", |p| p.highlight_boost = None),
        ("highlight boost", |p| p.highlight_boost.as_mut().unwrap().protect_ev = 1.5),
        ("camera diffusion off", |p| p.diffusion = None),
        ("camera diffusion", |p| p.diffusion.as_mut().unwrap().psf.components[2][0].1 = 0.6),
        ("camera diffusion factor", |p| p.diffusion.as_mut().unwrap().d = 3),
        ("camera lens blur off", |p| p.camera_lens_blur_px = None),
        ("camera lens blur", |p| p.camera_lens_blur_px = Some(1.6)),
        ("halation off", |p| p.halation = None),
        ("scatter", |p| p.halation.as_mut().unwrap().scatter_amount = 0.9),
        ("scatter tail", |p| p.halation.as_mut().unwrap().scatter_tail_px[2] = 2.3),
        ("halation strength", |p| p.halation.as_mut().unwrap().halation_a_tot[0] = 0.04),
        ("halation sigma", |p| p.halation.as_mut().unwrap().halation_first_sigma_px[1] = 11.5),
        ("halation bounces", |p| p.halation.as_mut().unwrap().halation_n_bounces = 4),
        ("halation renormalize", |p| p.halation.as_mut().unwrap().halation_renormalize = false),
        ("halation mask", |p| p.halation.as_mut().unwrap().mask = true),
        ("DIR off", |p| p.dir_couplers = None),
        ("DIR matrix", |p| p.dir_couplers.as_mut().unwrap().couplers_matrix_scaled[1][0] = 0.2),
        ("DIR donor", |p| p.dir_couplers.as_mut().unwrap().donor = None),
        ("DIR receiver", |p| p.dir_couplers.as_mut().unwrap().receiver = Some(crate::LangmuirGpuParams { k: [1.0; 3], x_ref: [1.0; 3], saturating: [true; 3] })),
        ("DIR diffusion", |p| p.dir_couplers.as_mut().unwrap().diffusion_size_px = 6.0),
        ("DIR curves", |p| p.dir_couplers.as_mut().unwrap().density_curves_0 = leak(vec![[0.15, 0.25, 0.36]; 5]).as_slice()),
        ("grain off", |p| p.grain = None),
        ("grain seed", |p| p.grain.as_mut().unwrap().base_seed = 8),
        ("grain particles", |p| p.grain.as_mut().unwrap().n_particles_per_pixel[1][2] = 101.0),
        ("grain blur", |p| p.grain.as_mut().unwrap().blur_px = 0.7),
        ("grain micro-structure", |p| p.grain.as_mut().unwrap().micro_structure = None),
        ("grain unsharp", |p| p.grain.as_mut().unwrap().mult_usm = Some([1.0, 0.2])),
        ("grain monochrome", |p| p.grain.as_mut().unwrap().monochrome = true),
        ("grain luminance", |p| p.grain.as_mut().unwrap().luminance_only = true),
        ("grain uniformity", |p| p.grain.as_mut().unwrap().grain_uniformity[0] = 0.97),
        ("grain layers", |p| p.grain.as_mut().unwrap().curves_layers.push([0.5; 3])),
    ];
    for (what, edit) in film {
        let mut p = params();
        edit(&mut p);
        assert_ne!(signature(&p), base, "{what} must change the film side's signature");
    }

    let after: &[(&str, Edit)] = &[
        ("upload key", |p| p.image_key = Some(3)),
        ("film spectral densities (print input)", |p| p.film_channel_density = leak(vec![[0.4; 3]; 81]).as_slice()),
        ("film base (print input)", |p| p.film_base_density = leak(vec![0.06; 81]).as_slice()),
        ("enlarger filters", |p| p.print_illuminant = leak(vec![1.5; 81]).as_slice()),
        ("paper", |p| p.print_sensitivity = leak(vec![[0.3; 3]; 81]).as_slice()),
        ("print exposure", |p| p.print_normalization_factor = 1.6),
        ("print exposure scale", |p| p.print_exposure_scale = 1.2),
        ("print curves", |p| p.print_density_curves = leak(vec![[0.5; 3]; 5]).as_slice()),
        ("dodge and burn", |p| {
            p.print_local = Some(crate::PrintLocalGpu {
                gain: leak(vec![1.0f32, 2.0, 1.0, 0.5]).as_slice(),
                contrast: leak(vec![1.0f32, 1.5, 1.0, 0.8]).as_slice(),
                map_width: 2,
                map_height: 2,
                frame_width: 4,
                frame_height: 2,
                left: 0,
                top: 0,
            })
        }),
        ("print tone", |p| p.print_tone = Some(crate::PrintToneGpu { start: 0.1, end: 2.0, offsets: leak(vec![0.0, 0.1, 0.0]).as_slice() })),
        ("paper densities", |p| p.print_channel_density = leak(vec![[0.7; 3]; 81]).as_slice()),
        ("preflash", |p| p.preflash = [0.01; 3]),
        ("viewing light", |p| p.viewing_illuminant = leak(vec![3.0; 81]).as_slice()),
        ("scan normalization", |p| p.scan_normalization = 101.0),
        ("output space", |p| p.scan_xyz_to_rgb = leak([[3.0, -1.5, -0.5], [-1.0, 1.9, 0.0], [0.05, -0.2, 1.05]])),
        ("B&W remap", |p| p.bw_xyz_remap = Some((1.1, 0.0))),
        ("scan the film", |p| p.scan_film = true),
        ("glare off", |p| p.glare = None),
        ("glare seed", |p| p.glare.as_mut().unwrap().base_seed = 43),
        ("unsharp", |p| p.unsharp = None),
        ("scanner lens blur", |p| p.scanner_lens_blur_px = Some(0.5)),
        ("enlarger diffusion", |p| p.enlarger_diffusion = p.diffusion.clone()),
        ("output encoding", |p| p.output_cctf_encoding = false),
        ("output matrix", |p| p.output_encode_matrix[0][0] = 1.00001),
    ];
    for (what, edit) in after {
        let mut p = params();
        edit(&mut p);
        assert_eq!(signature(&p), base, "{what} must not change the film side's signature");
    }

    // The diffusion grid budget matters only with camera diffusion on.
    assert_ne!(film_side_signature(&params(), b"frame 1", 1 << 20), base, "diffusion grid budget");
    let mut p = params();
    p.diffusion = None;
    assert_eq!(film_side_signature(&p, b"frame 1", 1 << 20), film_side_signature(&p, b"frame 1", 0));
}
