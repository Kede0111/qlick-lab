//! The buffers: those kept between renders, the pool the image-sized ones come back from, and the small ones of one frame.

use super::*;

/// Where a buffer is let go. Natively a buffer is freed when dropped, so this
/// does nothing; it marks the places a browser build once freed buffers
/// early (the lab builds for macOS only).
pub(super) fn release(buffer: &wgpu::Buffer) {
    let _ = buffer;
}

/// The resident chain's full-image buffers, kept from one render to the next
/// of the same size in browsers, for the last two sizes: a slider's
/// interactive frames and the settled frame after it. There a new buffer
/// costs a few ms (the browser clears it) and a new readback buffer more,
/// which at preview sizes is a good part of a frame. Native renders make
/// them per render, so no full images stay on the GPU between renders
/// (the upstream note memory-scratch-reuse.md (docs/README.md)).
#[derive(Clone, Default)]
pub(super) struct ImagePool(pub(super) std::sync::Arc<std::sync::Mutex<Vec<ImageSet>>>);

/// At most this much stays pooled: preview frames on a large display, not an
/// export.
pub(super) const MAX_POOLED_BYTES: u64 = 512 << 20;

/// Sets up to this size (a stock preview's, the brightness match's ≤ 256 px
/// trials) are pooled beside the frames'.
const SMALL_POOLED_PIXELS: u64 = 512 * 512;

impl ImagePool {
    /// The pooled buffers for an image of `size`, which a render in flight
    /// doesn't hold, since it took them.
    pub(super) fn take(&self, size: (u32, u32), minimum_bytes: u64) -> ImageSet {
        static GENERATIONS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let mut sets = self.0.lock().unwrap();
        let free = match sets.iter().position(|set| set.size == size) {
            Some(i) => sets.remove(i).used,
            None => Vec::new(),
        };
        // Reuse this size's partial set even when the complete render would
        // exceed the pool budget. Only other sizes go before a large render.
        if minimum_bytes > MAX_POOLED_BYTES {
            for set in sets.drain(..) {
                for (_, buffer) in set.used.iter().chain(&set.free) {
                    release(buffer);
                }
            }
        }
        let generation = GENERATIONS.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
        ImageSet { size, generation, free, used: Vec::new() }
    }

    /// Lets every pooled buffer go (the tests' reset).
    #[cfg(test)]
    pub(super) fn clear(&self) {
        for set in self.0.lock().unwrap().drain(..) {
            for (_, buffer) in set.used.iter().chain(&set.free) {
                release(buffer);
            }
        }
    }

    /// The scan (`img_b`) of render `generation`, of `size`, while the pool
    /// still holds that render's buffers unchanged: no later render has
    /// taken them, and they weren't let go. Only the tests read it: the
    /// browser build that drew pooled scans again is gone.
    #[cfg(test)]
    pub(super) fn scan(&self, generation: u64, size: (u32, u32)) -> Option<wgpu::Buffer> {
        let sets = self.0.lock().unwrap();
        let set = sets.iter().find(|set| set.generation == generation && set.size == size)?;
        set.used.iter().find(|(label, _)| label == "img_b").map(|(_, buffer)| buffer.clone())
    }

    pub(super) fn put(&self, mut set: ImageSet) {
        if !cfg!(target_arch = "wasm32") {
            return;
        }
        // What this render didn't reuse, and the sets that no longer fit,
        // are freed now (see `release`).
        let unused = std::mem::take(&mut set.free);
        let mut sets = self.0.lock().unwrap();
        sets.insert(0, set);
        // The last two frame sizes (a slider's and the settled one) and, on
        // the side, the last few small ones: the stock previews' and the
        // brightness match's renders then don't push out a frame's.
        let (mut frames, mut small) = (0, 0);
        let (kept, evicted): (Vec<_>, Vec<_>) = std::mem::take(&mut *sets).into_iter().partition(|set| {
            let (count, most) = if u64::from(set.size.0) * u64::from(set.size.1) <= SMALL_POOLED_PIXELS {
                (&mut small, 3)
            } else {
                (&mut frames, 2)
            };
            *count += 1;
            *count <= most
        });
        *sets = kept;
        Self::trim(&mut sets, MAX_POOLED_BYTES);
        for (_, buffer) in unused.iter().chain(evicted.iter().flat_map(|set| &set.used)) {
            release(buffer);
        }
    }

    /// Keep partial sets, newest first, within the SAME byte budget. A 12 MP
    /// frame's four RGB buffers alone exceed 512 MiB: evicting the entire set
    /// made every zoom edit allocate all four again before Safari reclaimed
    /// the old ones. Keep the buffers that fit (including img_b for Post).
    pub(super) fn trim(sets: &mut Vec<ImageSet>, mut bytes: u64) {
        for set in sets.iter_mut() {
            set.used.retain(|(_, buffer)| {
                if buffer.size() <= bytes {
                    bytes -= buffer.size();
                    true
                } else {
                    release(buffer);
                    false
                }
            });
        }
        sets.retain(|set| !set.used.is_empty());
    }
}

/// One render's full-image buffers, from the [`ImagePool`].
pub(super) struct ImageSet {
    pub(super) size: (u32, u32),
    /// Which render took it, counting up.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(super) generation: u64,
    pub(super) free: Vec<(String, wgpu::Buffer)>,
    pub(super) used: Vec<(String, wgpu::Buffer)>,
}

impl ImageSet {
    /// The last render's buffer `label`, or a new one.
    pub(super) fn buffer(&mut self, device: &wgpu::Device, label: &str, size: u64, usage: wgpu::BufferUsages) -> wgpu::Buffer {
        let pooled = self.free.iter().position(|(l, _)| l == label).map(|i| self.free.swap_remove(i).1);
        let buffer = match pooled {
            Some(buffer) if buffer.size() == size && buffer.usage() == usage => buffer,
            old => {
                // E.g. an FFT grid whose radius changed: free the old grid
                // before allocating its replacement, not at render completion.
                if let Some(old) = old { release(&old); }
                device.create_buffer(&wgpu::BufferDescriptor { label: Some(label), size, usage, mapped_at_creation: false })
            }
        };
        self.used.push((label.to_owned(), buffer.clone()));
        buffer
    }
}

impl WgpuBackend {
    /// The input with `key` on the GPU, uploaded from `data` if it isn't
    /// there. The last two keys stay: a slider's interactive frames and the
    /// settled frame after it.
    pub(super) fn resident_input<'a>(&self, key: u64, bytes: u64, data: impl FnOnce() -> Cow<'a, [f32]>) -> wgpu::Buffer {
        let mut inputs = self.resident_inputs.lock().unwrap();
        if let Some(i) = inputs.iter().position(|(k, b)| *k == key && b.size() == bytes) {
            let entry = inputs.remove(i);
            inputs.insert(0, entry);
        } else {
            // Storage too: the canvas shows the input as the original.
            let buffer = self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("resident_input"),
                size: bytes,
                usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.queue.write_buffer(&buffer, 0, bytemuck::cast_slice(&data()));
            inputs.insert(0, (key, buffer));
            let kept = inputs.len().min(2);
            for (_, old) in inputs.drain(kept..) {
                release(&old);
            }
        }
        inputs[0].1.clone()
    }

    /// `tc_lut` on the GPU in f32, uploaded again only when it changes: a
    /// slider that keeps the film keeps its LUT.
    pub(super) fn tc_lut_buffer(&self, tc_lut: &spektrafilm_math::spectral::TcLut) -> wgpu::Buffer {
        let mut cached = self.tc_lut_cache.lock().unwrap();
        if let Some((data, buffer)) = cached.as_ref()
            && *data == tc_lut.data
        {
            return buffer.clone();
        }
        let tc_lut_f32: Vec<f32> = tc_lut.data.iter().map(|&v| v as f32).collect();
        let buffer = self.new_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("tc_lut"),
            contents: bytemuck::cast_slice(&tc_lut_f32),
            usage: wgpu::BufferUsages::STORAGE,
        });
        if let Some((_, old)) = cached.replace((tc_lut.data.clone(), buffer.clone())) {
            release(&old);
        }
        buffer
    }

    /// A buffer holding `desc.contents` for the chain being encoded only
    /// (see `transient`).
    pub(super) fn create_buffer_init(&self, desc: &wgpu::util::BufferInitDescriptor<'_>) -> wgpu::Buffer {
        self.transient(self.new_buffer_init(desc))
    }

    /// `buffer`, which the chain being encoded made for itself, freed once
    /// the chain is submitted (`release_transient`; see `release`).
    pub(super) fn transient(&self, buffer: wgpu::Buffer) -> wgpu::Buffer {
        buffer
    }

    pub(super) fn release_transient(&self) {
    }

    /// A buffer holding `desc.contents`. In browsers, a buffer mapped at
    /// creation costs a shared-memory allocation, about 0.3 ms each in
    /// Chrome, and a render makes dozens of small ones; writing through the
    /// queue costs a few µs.
    fn new_buffer_init(&self, desc: &wgpu::util::BufferInitDescriptor<'_>) -> wgpu::Buffer {
        {
            use wgpu::util::DeviceExt;
            self.device.create_buffer_init(desc)
        }
    }
}
