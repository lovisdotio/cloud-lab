uniform vec3 texel;
uniform float slice;
layout(location=0) out vec4 a;
layout(location=1) out vec4 b;
layout(location=2) out vec4 c;
layout(location=3) out vec4 d;

#ifdef BUILD_FIELD
vec4 sampleVolume(vec3 uv){
  float f=structure(world(uv));
  vec3 edge=abs(uv-.5);
  float wall=blanket()?edge.y:max(max(edge.x,edge.z),edge.y);
  f=mix(f,-.5,smoothstep(.456,.498,wall));
  return vec4(sat(f+.5),mask(f),0.,1.);
}
#else
float densityAt(vec3 uv,float lod){
  return textureLod(field,uv,lod).g;
}
float skyward(vec3 p,float height,float lod){
  return densityAt(coord(carry(p+UP*height)),lod);
}
vec4 sampleVolume(vec3 uv){
  // Exponentially expanding light cone, evaluated even in clear air. Its
  // shadow footprint is later integrated along the line of sight for shafts.
  // March in world space and look up the turned, sheared volume.
  vec3 p=release(world(uv));
  float tau=0., s=.063, travelled=0.;
  for(int i=0;i<15;++i){
    tau+=s*densityAt(coord(carry(p+sun*(travelled+.49*s))),max(0.,float(i)*.28-.8));
    if(tau*extinction>85.)break;
    travelled+=s;
    s*=1.304;
  }
  tau*=extinction;
  // Elevation-dependent ambient occlusion from a widening sky cone.
  float cover=.31*skyward(p,.11,1.)+.30*skyward(p,.32,2.)
             +.23*skyward(p,.74,3.)+.16*skyward(p,1.54,4.);
  float openSky=exp(-3.8*cover);
  float mass=densityAt(uv,1.);
  float reflected=mass*(exp(-.21*tau)*.67+.33*exp(-.047*tau));
  // Side and lower hemisphere visibility keeps the underside modelled
  // when the upper cone is completely blocked by a thick cloud deck.
  vec3 side=normalize(vec3(sun.x,.001,sun.z));
  float lower=.26*skyward(p,-.12,1.)+.28*skyward(p,-.29,2.)
      +.24*skyward(p+side*.38,-.16,2.)+.22*skyward(p+side*.89,-.3,3.);
  return vec4(1./(1.+.24*tau),openSky,reflected,exp(-4.15*lower));
}
#endif
void main(){
  vec3 v=vec3(gl_FragCoord.xy,slice+.5)*texel;
  a=sampleVolume(v);
  v.z+=texel.z;b=sampleVolume(v);
  v.z+=texel.z;c=sampleVolume(v);
  v.z+=texel.z;d=sampleVolume(v);
}
