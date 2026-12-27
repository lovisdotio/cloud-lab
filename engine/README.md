# Cloud Lab renderer

Copy the entire `engine` folder next to your entry module and serve both over HTTP. The runtime uses WebGL 2 and native ES modules. It loads the GLSL and the noise tile relative to `index.mjs`. No installation, external requests or framework are required.

## Minimal integration

```html
<canvas id="view" width="1280" height="720"></canvas>
<script type="module">
  import {createCloudRenderer, scene, frame} from './engine/index.mjs';

  const canvas = document.querySelector('#view');
  const clouds = await createCloudRenderer(canvas);
  const state = scene({cloud: 'cumulus', lighting: 'gold', seed: 18});
  const camera = frame(state.cloud, canvas.width / canvas.height);

  function animate(ms) {
    clouds.draw(state, camera, ms / 1000);
    requestAnimationFrame(animate);
  }
  requestAnimationFrame(animate);
</script>
```

The engine owns the WebGL state of its canvas. For integration into a separate 3D renderer, use an independent canvas or OffscreenCanvas and upload its image as a background texture. The returned image is opaque, display-referred RGB. It already includes the sky, haze, tone mapping and lens pass. Avoid a second tone map. The renderer never installs event listeners or starts its own clock.

## Inputs

`clouds` and `lighting` export separate catalogs. Use the keys below when calling `scene`.

| Cloud | Form |
| --- | --- |
| cumulus | Rising cells separated by entrained air |
| cumulonimbus | Deep updrafts and a sheared anvil |
| cirrus | Thin ice streamers and falling fibres |
| lenticular | Curved, stacked wave lenses |
| mammatus | Pouches beneath a broad canopy |
| stratocumulus | Broken rows of shallow cells |
| supercell | Rotating shelves and a lower wall cloud |
| sea | Rolling deck with emergent towers |

Light keys are `alpine`, `silver`, `dawn`, `gold`, `ember`, `storm` and `moon`. For a new light with its own angles, create a fresh scene or assign the new bearing and elevation along with the key.

```js
import {lighting} from './engine/index.mjs';
const {bearing, elevation} = lighting.silver;
Object.assign(state, {lighting: 'silver', bearing, elevation});
```

| Property | Studio range | Meaning |
| --- | --- | --- |
| seed | 0 … 4294967295 | Unsigned 32-bit seed |
| density | 0.15 … 2.5 | Extinction multiplier |
| erosion | 0.25 … 2.2 | Edge breakup and porosity |
| wind | 0 … 24 | Time multiplier. Zero freezes the volume. |
| shear | −2 … 2 | Signed horizontal transport, stronger at the top |
| lift | 0 … 2 | Convection amplitude |
| swirl | 0 … 2 | Rotation and small eddies |
| pass | 0 … 6 | Composite, distance field, density, sun visibility, direct light, primitives, voxels |
| assembly | 0 … 1 | Fraction of the assembly animation for pass 5 |
| slice | 0 … 1 | Section coordinate along Z in density and voxel views, Y in field view |
| reveal | 0 … 1 | Screen fraction occupied by the diagnostic view |
| bearing | −180 … 180 | Azimuth in degrees from +Z towards +X |
| elevation | −35 … 89 | Light elevation in degrees |
| scattering | 0.12 … 2 | Multiple scattering and diffuse fill |
| rays | 0 … 3 | Volumetric and fine shaft intensity |
| haze | 0 … 2.5 | Atmospheric depth |
| exposure | −2.5 … 2.5 | Stops |
| stored | true or false | Keep the shape and its light in volumes and ignore the wind. `glide` turns it on. |
| simulate | true or false | Simulate the light of a stored cloud. False keeps the estimate that moving clouds use. |
| relief | 0 … 1 | Darken the creases of simulated shade. 0 is the plain simulation. |

Use `frame(cloud, aspect)` for the authored view, or `orbit(target, distance, yaw, pitch, fov)` for a custom camera. A camera is a plain object with `position: [x,y,z]` in kilometres, `yaw`, `pitch` and optional `roll` in radians, and `fov` in vertical degrees. Y is up. The camera looks along +Z at zero rotation. Each cloud exposes its centre of interest in `clouds[id].focus`.

## Render calls

* `renderer.draw(state, camera, seconds, {quality: 1, accumulate: true, history: 0.88, scale: 0.67})` returns the canvas. Quality 0 favours motion, 1 favours live detail and 2 favours stills. Qualities 1 and 2 halve the steps that cross a dense edge and trace eroded shadows over the first 800 m towards the sun. History follows the camera and the motion of the volume, so keep `accumulate` on while either moves. Appearance edits clear it, and so do camera moves in the inspection views. Pass `accumulate: false` on a time jump or a camera cut. `scale` is the fraction of the width and height that is traced, from 0.25 to 1. History rebuilds the full resolution. It defaults to 0.67 at qualities 0 and 1 and to 1 at quality 2, and a restarted history begins with a complete frame. Lower it before lowering quality: quality 1 at 0.5 is cleaner than quality 0 at 1 for a similar cost or less. It can change on any frame. Inspection views and devices without float render targets always trace every pixel.
* `renderer.glide(state, camera, seconds, {every: 16})` draws a cloud that keeps its shape, for a camera that orbits, turns and zooms freely. See below.
* `renderer.still(state, camera, seconds, 8)` resets history and integrates eight jittered passes at the canvas dimensions. For a 4K frame, set width to 3840 and height to 2160 before calling it.
* `renderer.dispose()` releases the engine's GPU resources. Recreate it after context loss.

## A free camera around a still cloud

Call `renderer.glide(state, camera, seconds)` once per displayed frame, with seconds from any steady clock. It uses that clock to predict the camera. The wind is ignored.

The first call stores the eroded shape and simulates its light: random paths from every cell of the cloud, from the sun and the sky, through droplets that scatter mostly forwards. That pauses for a moment and then refines for about a second. Changing the cloud, density, erosion or the angles of the light starts it again, so use `draw` while the sun moves. A change of colour or exposure does not.

After that a frame mostly moves finished pictures to where the camera is. `every` is the largest number of frames one picture is prepared over. The renderer shortens it when the view changes quickly, and draws a frame whole when the camera goes where no picture reaches. A resting camera gets one finished still, and then calls return without any work.

* It needs a few hundred megabytes of graphics memory, about 640 for a cumulus. If there is too little, the cloud keeps the estimated light, or is traced as usual.
* Cirrus is stored but keeps the estimated light. The two decks, inspection views and devices without float render targets fall back to `draw`.
* Set `stored: true` to get the same cloud from `draw` and `still`.
* `relief` is a choice of look. Droplets absorb almost nothing, so real shade is flatter than most people expect.

## Time and inspection

Before each frame, except over the two decks, one short pass finds how far every block of 8 × 8 pixels can go before it meets cloud, so rays cross the clear air without sampling it. Qualities 0 and 1 also take longer steps behind dense cloud and stop once two percent of the light is left. Stills keep the short steps. Devices without float render targets skip the first pass and give the same picture.

A scene has no implicit clock. The renderer samples a deformation of the density and lighting coordinates, with secondary erosion moving at three scales. For interactive speed control, keep `wind: 1` and integrate a simulation clock with `seconds += dt * speed`. For a movie, pass `frameIndex / fps` and call `renderer.still(state, camera, seconds, 3)` once per frame.

Set `pass: 2, slice: 0.44` for a section through the eroded volume. Warm colours mark the intersection, blue shows mass beyond it. Pass 1 contours the coarse distance field. The grid is drawn in world space. Pass 3 maps cached optical thickness to colour. Pass 4 removes the multiple-scattering and fill terms. Set `reveal: 0.5` to compare the selected pass on the left with the complete image on the right.

### Inspect the data

Pass 5 renders parametric rings from the exact ellipsoid centres and radii emitted by the seed recipe. The assembly control separates the centres and scales the rings before settling them at their original values. Pass 1 shows the smooth union sampled on the coarse grid. Pass 6 projects samples from the 160 × 112 × 160 density texture. These three views show the construction space before advection. Pass 2 adds motion and fine erosion, with an optional cutaway. In pass 3, lines run along the direction of the sun and are attenuated using the optical depth cache.

After drawing, `renderer.profile()` reads one 256-sample line from the GPU. The returned `lobes` array holds groups of seven floats (centre XYZ, radii XYZ and blend width). Each group of four bytes in `values` encodes distance, density, light transmittance and illuminated mass. Divide bytes by 255, then convert the first channel to kilometres with `(x − 0.5) × 1.68`. The sample axis is X for the construction views and the incident light direction for the shading views. Samples describe the stored fields, before camera-dependent detail. Copy the array if you need to retain it. GPU readback can stall drawing, so the studio only requests a profile when the inspector is open.

## How the light is built

The CPU builds an ellipsoidal distance field per seed. A GPU pass carves its 160 × 112 × 160 density volume. Another pass integrates visibility along the light direction and builds diffuse upper and lower visibility cones in a 96 × 72 × 96 cache. Mip levels of illuminated mass estimate light arriving from neighbouring lobes. The camera pass resolves fine erosion, local shadows and Beer–Lambert transmission. Multiple scattering uses successively broader phase terms and reduced optical depths. A separate integration samples shadows in the air. The lens pass uses the transmittance image for fine shafts, with a soft bloom and grain.

These are real-time approximations. The light cache is rebuilt as shear and swirl turn the cloud, so its lit side stays towards the sun. Fine motion is resolved in the camera pass. A dense core can still become opaque. Wide layers repeat after one span, seamlessly and with distant haze. The same seed reproduces the same form, with small pixel differences possible across GPU drivers.

The optional Node script `node engine/noise.mjs` regenerates `cells.dat` locally.
