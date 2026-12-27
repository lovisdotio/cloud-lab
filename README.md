# Cloud Lab

A real-time volumetric cloud renderer for WebGL 2. Fly through a seeded formation, move the light across its rim, or take a section through the density field.

[Open Cloud Lab](https://cloud-lab-lovis.vercel.app/) · [Fly through the sunset](https://cloud-lab-lovis.vercel.app/?experience=tide&cinema=1) · [Watch the film](https://cloud-lab-lovis.vercel.app/?film=1)

![Sunlight on an eroded cumulus rendered by Cloud Lab](preview.jpg)

**Eight cloud families × seven lighting rigs.** The form is independent of the light. Change from a silver backlight to moonlight without losing the seed, camera or phase of the wind.

**Clouds move even with a fixed camera.** Pass time in seconds to `renderer.draw` and tune [`wind`, `shear`, `lift` and `swirl`](engine/README.md#inputs) to shape the motion.

## Use the renderer

Copy [engine](engine/) into a static site. Serve the directory over HTTP and keep the GLSL and noise volume next to the JavaScript modules. No build step or runtime package dependencies.

```html
<canvas id="sky" width="1280" height="720"></canvas>
<script type="module">
  import { createCloudRenderer, scene, frame } from './engine/index.mjs'

  const canvas = document.querySelector('#sky')
  const renderer = await createCloudRenderer(canvas)
  const sky = scene({ cloud: 'cumulus', lighting: 'gold', seed: 18 })
  const camera = frame(sky.cloud, canvas.width / canvas.height)

  function draw(ms) {
    renderer.draw(sky, camera, ms / 1000)
    requestAnimationFrame(draw)
  }
  requestAnimationFrame(draw)
</script>
```

The renderer owns the canvas context. You own time and the camera. Call `renderer.dispose()` when finished. To use it as a sky in another renderer, pass a separate canvas as a texture. The output includes tone mapping.

## Explore

* [Renderer reference](engine/README.md) covers units, parameters, integration, resource ownership and limitations.
* [Flight example](examples/index.html) shows one way to put the camera inside the cloud. From the repository root run `python3 -m http.server 8765 --bind 127.0.0.1` and open http://127.0.0.1:8765/examples/ .
* [Orbit example](examples/orbit.html) turns and zooms around a cloud that keeps its shape, with [`renderer.glide`](engine/README.md#a-free-camera-around-a-still-cloud).
* [Motion presets](examples/experiences.mjs) pair six formations and lights with camera paths and airflow.
* Run `node --test tests/*.test.mjs` for the deterministic geometry and camera tests. Open [the WebGL stability test](tests/stability.html) via HTTP to check light variation across ten frames of a moving backlit wisp.

## Inside a frame

| Stage | What happens |
| --- | --- |
| Scaffold | Seeded ellipsoids form a 112 × 80 × 112 distance field. |
| Erosion | Family-specific functions and tileable 3D noise shape a 160 × 112 × 160 volume. |
| Visibility | A 96 × 72 × 96 cache stores optical depth, upper and lower visibility, and illuminated mass. |
| Ray march | Local extinction, forward scattering and diffuse light are integrated along the view ray. |
| Accumulation | The previous frame is reprojected through camera and cloud motion, then limited to nearby colours. |
| Finish | Air shafts, tone mapping, bloom and grain. |

Set `sky.pass = 2` and `sky.slice = 0.45` for a cutaway. Set `sky.pass = 4` and `sky.reveal = 0.5` to compare direct illumination with the final composite. Multiple scattering is approximated by successive orders and filtered light from neighbouring cells. Motion uses a time-varying coordinate field, with no fluid solver.

The density texture is warped by erosion and motion, so its values cannot bound the distance to the next cloud. The renderer keeps the same sampling intervals through clear air to avoid missing thin backlit filaments. Set `sky.pass = 5` to see the seed ellipsoids and `sky.pass = 6` for a voxel section.

### Research connections

* [Henyey and Greenstein, Diffuse radiation in the Galaxy (1941)](https://articles.adsabs.harvard.edu/pdf/1941ApJ....93...70H) describes the phase function used in `forwardPhase`. The shader mixes several lobes and absorbs the normalization factor into the light weights.
* [Bouthors et al., Interactive Multiple Anisotropic Scattering in Clouds (2008)](https://www-evasion.imag.fr/Publications/2008/BNMBC08/clouds.pdf) studies the contribution of different scattering orders. Cloud Lab approximates these contributions with a few attenuation terms and a 3D lighting cache.
* [Wrenninge, Art-Directable Multiple Volumetric Scattering (2015)](https://history.siggraph.org/wp-content/uploads/2022/10/2015-Talks-Wrenninge_Art-Directable-Multiple-Volumetric-Scattering.pdf) describes how scaled optical depths affect cloud contrast. See `scatter` in [trace.glsl](engine/trace.glsl) for this renderer's real-time approximation.

Cloud Lab is built by [Lovis Odin](https://github.com/lovisdotio) and released under the [MIT License](LICENSE).
