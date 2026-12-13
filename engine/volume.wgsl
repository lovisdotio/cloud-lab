// Shared by the volume builders and the camera pass. WGSL port of volume.glsl.
struct Cloud{
  span:vec3f,
  kind:i32,
  origin:vec3f,
  extinction:f32,
  offset:vec3f,
  erosion:f32,
  sun:vec3f,
}
@group(0) @binding(0) var<uniform> cloud:Cloud;
@group(0) @binding(2) var cells:texture_3d<f32>;
@group(0) @binding(3) var form:texture_3d<f32>;
@group(0) @binding(4) var field:texture_3d<f32>;
@group(0) @binding(5) var lighting:texture_3d<f32>;
@group(0) @binding(7) var tiled:sampler;
@group(0) @binding(8) var clamped:sampler;
@group(0) @binding(9) var volume:sampler;
fn blanket()->bool{return cloud.kind==5||cloud.kind==7;}
fn textureStrength()->f32{
  if(cloud.kind==3){return .132;}
  if(cloud.kind==2){return .55;}
  if(cloud.kind==4){return .305;}
  return 1.;
}
const UP=vec3f(0.,1.,0.);
fn sat(v:f32)->f32{return clamp(v,0.,1.);}
fn noise3(p:vec3f)->vec4f{return textureSampleLevel(cells,tiled,p+cloud.offset,0.);}
fn coord(p:vec3f)->vec3f{return (p-cloud.origin)/cloud.span+.5;}
fn world(uv:vec3f)->vec3f{return (uv-.5)*cloud.span+cloud.origin;}
fn mask(d:f32)->f32{return smoothstep(-.018,.181,d);}
fn cell(a:vec4f)->f32{return dot(a.gba,vec3f(.64,.265,.095))-.485;}
// macro() in GLSL. The name is reserved in WGSL.
fn coarse(p:vec3f)->f32{
  return (textureSampleLevel(form,clamped,coord(p),0.).x-.5)*1.68;
}
fn structure(p:vec3f)->f32{
  let kind=cloud.kind;
  let offset=cloud.offset;
  let erosion=cloud.erosion;
  let base=coarse(p);
  if(base<-.61&&kind!=7&&kind!=6&&kind!=2&&kind!=3){return -.5;}
  let m=noise3(p*.077);
  let a=noise3(.147*p+.064*(m.brg-.5));
  let b=noise3(.359*p+.046*(a.rab-.5));
  let c=noise3(.782*p+.041*(b.rga-.5));
  if(kind==2){
    let curve=.24*sin(.75*p.x+.48*p.z+offset.z*4.)+.27*sin(p.z*.8);
    let pos=p-vec3f(0.,curve+.13*p.x-.019*p.x*p.x,.21*p.x);
    let tails=noise3(pos*vec3f(.052,.61,.239)+.069*(m.rga-.5));
    let fibres=noise3(pos*vec3f(.076,1.41,.61)+.041*(tails.rgb-.5));
    let lines=.48*(tails.r-.5)+.26*cell(tails)+.18*cell(fibres)+.16*(fibres.r-.5);
    return .44*coarse(pos+.31*(m.brg-.5))+erosion*lines-.131;
  }
  if(kind==3){
    var q=p;
    q.y+=.019*p.x*p.x+.01*p.z*p.z+.032*sin(p.x*1.72+offset.y*6.);
    let d=coarse(q+.09*(a.rgb-.5));
    return d+erosion*(.079*(m.r-.5)+.049*cell(b)+.033*cell(c));
  }
  if(kind==4){
    return coarse(p+.235*(m.gbr-.5)+.133*(a.rgb-.5))+
           .25*(m.r-.5)+erosion*(.106*cell(a)+.06*cell(b)+.053*cell(c));
  }
  let q=p+.49*(a.rbg-.5)+.28*(m.gbr-.5);
  var d=coarse(q);
  if(kind==6){
    let axis=p.xz-vec2f(-1.04+p.y*.24,-.23)+.44*(m.gb-.5);
    let radius=length(axis*vec2f(.96,1.14));
    let spin=atan2(axis.y,axis.x)+offset.x*6.28;
    let band=p.y+.17*radius+.39*sin(spin*2.+radius*.61)+.49*(m.r-.5);
    let shelf=.32-abs(fract(.81*band+.13*sin(spin))-.5);
    let wall=1.67+.96*p.y+.79*sin(band*4.9)+.63*sin(spin*3.-p.y)+.53*(a.g-.5)-radius;
    let lathe=min(min(wall,.65*shelf),min(p.y-1.27,6.2-p.y));
    d=max(d-.28,lathe*2.32);
    return d+.38*(a.r-.5)+erosion*(.28*cell(b)+.182*cell(c)+.21*(b.r-.5)-.018);
  }
  if(kind==7){
    let sea=1.26+1.22*(m.r-.5)+.91*cell(a)-p.y;
    d=max(d,min(sea,p.y+.6));
  }
  if(kind==1&&p.y>7.){
    let ice=noise3(p*vec3f(.038,.58,.21)+.044*(a.grb-.5));
    d+=smoothstep(7.,8.3,p.y)*(.53*(ice.r-.5)+.39*cell(ice));
  }
  d+=.58*(m.r-.5)+.52*cell(a)+.23*(a.r-.5);
  d+=erosion*(.43*cell(b)+.275*cell(c)+.24*(b.r-.5)-.045);
  if(kind!=0){return min(d,p.y+.08+.14*(m.g-.5)+.15*cell(b));}
  // Dry air entrained between rising columns leaves irregular, connected
  // low-density pockets. They admit sunlight well inside the formation.
  let axis=vec3f(.48+.27*sin(1.8*p.z+offset.y*5.),
                 1.99+.24*sin(1.47*p.z+.3)+.15*p.x,0.);
  let gap=(p.xy-axis.xy)+.57*(m.br-.5)+.33*(a.rb-.5);
  let ch=length(gap*vec2f(.91,1.24))-.54-.18*sin(p.z*2.1+offset.x*6.);
  let cleft=length(vec2f(p.y-axis.y+.26*(a.g-.5),p.z-.6*p.x+.34*(m.r-.5)))-.48;
  d=min(d,min(ch,cleft)+.56*(a.r-.5)+.31*cell(b)+.17*cell(c));
  // The condensation level flattens only the underside.
  d=min(d,p.y+.095+.18*(m.g-.5)+.11*cell(b));
  return d;
}
