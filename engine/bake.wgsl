// WGSL port of bake.glsl. The two entry points replace BUILD_FIELD: each
// binds only the volumes it reads, never the one it writes.
struct Bake{texel:vec3f}
@group(0) @binding(1) var<uniform> bake:Bake;
struct Layers{
  @location(0) a:vec4f,
  @location(1) b:vec4f,
  @location(2) c:vec4f,
  @location(3) d:vec4f,
}

fn buildField(uv:vec3f)->vec4f{
  var f=structure(world(uv));
  let edge=abs(uv-.5);
  let wall=select(max(max(edge.x,edge.z),edge.y),edge.y,blanket());
  f=mix(f,-.5,smoothstep(.456,.498,wall));
  return vec4f(sat(f+.5),mask(f),0.,1.);
}

fn densityAt(uv:vec3f,lod:f32)->f32{
  return textureSampleLevel(field,volume,uv,lod).g;
}
fn illuminate(start:vec3f)->vec4f{
  // Exponentially expanding light cone, evaluated even in clear air. Its
  // shadow footprint is later integrated along the line of sight for shafts.
  var uv=start;
  let v=start;
  let dir=cloud.sun/cloud.span;
  var tau=0.;
  var s=.063;
  for(var i=0;i<15;i++){
    tau+=s*densityAt(uv+dir*(.49*s),max(0.,f32(i)*.28-.8));
    if(tau*cloud.extinction>85.){break;}
    uv+=dir*s;
    s*=1.304;
  }
  tau*=cloud.extinction;
  // Elevation-dependent ambient occlusion from a widening sky cone.
  let up=UP/cloud.span;
  let cover=.31*densityAt(v+up*.11,1.)+.30*densityAt(v+up*.32,2.)
           +.23*densityAt(v+up*.74,3.)+.16*densityAt(v+up*1.54,4.);
  let openSky=exp(-3.8*cover);
  let mass=densityAt(v,1.);
  let reflected=mass*(exp(-.21*tau)*.67+.33*exp(-.047*tau));
  // Side and lower hemisphere visibility keeps the underside modelled
  // when the upper cone is completely blocked by a thick cloud deck.
  let side=normalize(vec3f(cloud.sun.x,.001,cloud.sun.z))/cloud.span;
  let lower=.26*densityAt(v-up*.12,1.)+.28*densityAt(v-up*.29,2.)
      +.24*densityAt(v+side*.38-up*.16,2.)+.22*densityAt(v+side*.89-up*.3,3.);
  return vec4f(1./(1.+.24*tau),openSky,reflected,exp(-4.15*lower));
}

@fragment fn structureLayers(@builtin(position) position:vec4f,@location(0) @interpolate(flat) slice:u32)->Layers{
  let v=vec3f(position.xy,f32(slice)+.5)*bake.texel;
  let z=vec3f(0.,0.,bake.texel.z);
  return Layers(buildField(v),buildField(v+z),buildField(v+2.*z),buildField(v+3.*z));
}
@fragment fn sunlightLayers(@builtin(position) position:vec4f,@location(0) @interpolate(flat) slice:u32)->Layers{
  let v=vec3f(position.xy,f32(slice)+.5)*bake.texel;
  let z=vec3f(0.,0.,bake.texel.z);
  return Layers(illuminate(v),illuminate(v+z),illuminate(v+2.*z),illuminate(v+3.*z));
}
