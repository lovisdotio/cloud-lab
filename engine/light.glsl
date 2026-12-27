// The light inside a cloud that stands still, simulated once and stored.
// Droplets scatter mostly forward. Half of that peak changes nothing but the
// direction by a little, so paths treat it as if the light had gone straight on
// (delta-Eddington) and need about a quarter of the collisions.
const float GF=.88,GB=-.4,WF=.94;
const float MEAN=WF*GF+(1.-WF)*GB,PEAK=WF*GF*GF+(1.-WF)*GB*GB;
const float G1=(MEAN-PEAK)/(1.-PEAK);
float hg(float mu,float g){float d=1.+g*g-2.*g*mu;return (1.-g*g)/(d*sqrt(d));}
float droplet(float mu){return WF*hg(mu,GF)+(1.-WF)*hg(mu,GB);}
// How much of zenith, horizon and below a ray that leaves the cloud sees.
vec3 skyWeights(vec3 ray){
  float y=ray.y+.047,fall=sqrt(.0009+y*y),up=smoothstep(-.09,.06,y);
  float a=exp(-9.1*fall),b=exp(-6.5*fall);
  return vec3(up*(1.-a),mix(b,a,up),(1.-up)*(1.-b));
}
#if defined(DENSE)||defined(FAR)||defined(GATHER)
uniform sampler3D dense,farther,solid,suns,skies,slopes;
uniform float round_;
uvec4 state;
void pcg(){
  state=state*1664525u+1013904223u;
  state.x+=state.y*state.w;state.y+=state.z*state.x;state.z+=state.x*state.y;state.w+=state.y*state.z;
  state^=state>>16u;
  state.x+=state.y*state.w;state.y+=state.z*state.x;state.z+=state.x*state.y;state.w+=state.y*state.z;
}
vec4 random(){pcg();return vec4(state)*2.3283064e-10;}
vec3 around(vec3 w,float mu,float turn){
  vec3 u=normalize(cross(abs(w.y)<.9?UP:vec3(1.,0.,0.),w)),v=cross(w,u);
  float s=sqrt(max(0.,1.-mu*mu));turn*=6.2831853;
  return normalize(mu*w+s*(cos(turn)*u+sin(turn)*v));
}
float pick(float g,float r){
  if(abs(g)<.01)return 1.-2.*r;
  float q=(1.-g*g)/(1.+g-2.*g*r);
  return clamp((1.+g*g-q*q)/(2.*g),-1.,1.);
}
bool within(vec3 uv){return all(lessThan(abs(uv-.5),vec3(.5)));}
#endif
#ifdef GATHER
uniform vec3 texel;
uniform float slice,blend;
layout(location=0) out vec4 sunny; // mean, then slope with direction
layout(location=1) out vec4 skyLit; // shares of zenith, horizon and below
layout(location=2) out vec4 slope; // of the sky's light with direction
void gather(){
  vec3 at=vec3(gl_FragCoord.xy,slice+.5);
  sunny=skyLit=slope=vec4(0.);
  if(textureLod(dense,at*texel,3.7).r<.0005)return;
  state=uvec4(uvec3(at),uint(round_));pcg();
  // Start where the cloud is, not in the clear part of a cell at its edge.
  vec3 uv;
  for(int i=0;i<6;i++){
    vec4 r=random();
    uv=(at+r.xyz-.5)*texel;
    if(textureLod(dense,uv,0.).r>r.w)break;
  }
  vec3 p=world(uv);
  // First directions fill the sphere evenly from round to round.
  state=uvec4(uvec3(at),7u);pcg();
  vec4 r=fract(vec4(state)*2.3283064e-10+mod(round_,1024.)*vec4(.754877666,.569840291,0.,0.));
  state.w+=uint(round_)*7919u;pcg();
  vec3 w=around(UP,1.-2.*r.x,r.y),first=w;
  float most=extinction*(1.-PEAK),sunlight=0.,turned=MEAN,part=1.;
  vec3 seen=vec3(0.);
  int hits=0;
  for(int i=0;i<STEPS;i++){
    r=random();
    p-=log(1.-r.x)/most*w;
    uv=coord(p);
    if(!within(uv)){
      seen=skyWeights(w);
      // The camera ray adds what the forward peak shows of the sky behind.
      if(hits==0){part=1.-PEAK;turned=G1;}
      break;
    }
    if(textureLod(dense,uv,0.).r<r.y)continue;
    sunlight+=hg(dot(w,sun),G1)*exp(-(1.-PEAK)*textureLod(solid,uv,0.).g);
    if(++hits==HITS||i>STEPS-20){
      // The rest of the path was walked in earlier rounds.
      vec4 a=textureLod(suns,uv,0.);
      sunlight+=max(0.,a.x+dot(a.yzw,w)*G1/MEAN);
      vec3 b=textureLod(skies,uv,0.).rgb;
      // What the camera adds for itself belongs in here too.
      seen=b*(1.+textureLod(skies,uv,0.).a/max(1e-4,b.x+b.y+b.z))*max(0.,1.+dot(textureLod(slopes,uv,0.).xyz,w)*G1/MEAN/max(1e-4,b.x+b.y+b.z));
      break;
    }
    w=around(w,pick(G1,r.z),r.w);
  }
  sunny=vec4(sunlight,3.*MEAN*sunlight*first);
  skyLit=vec4(part*seen,1.-part);
  slope=vec4(3.*turned*part*(seen.x+seen.y+seen.z)*first,0.);
}
void main(){
  gather();
  ivec3 at=ivec3(gl_FragCoord.xy,slice);
  sunny=mix(texelFetch(suns,at,0),sunny,blend);
  skyLit=mix(texelFetch(skies,at,0),skyLit,blend);
  slope=mix(texelFetch(slopes,at,0),slope,blend);
}
#endif
#ifdef FAR
uniform vec3 texel;
uniform float slice;
layout(location=0) out vec4 o0;layout(location=1) out vec4 o1;
layout(location=2) out vec4 o2;layout(location=3) out vec4 o3;
// Optical depth towards the sun, through the finished shape.
vec4 look(float z){
  vec3 p=world(vec3(gl_FragCoord.xy,slice+z+.5)*texel);
  float sum=0.,t=0.;
  for(int i=0;i<700;i++){
    float ds=.04+.012*t;
    vec3 uv=coord(p+(t+.5*ds)*sun);
    if(!within(uv))break;
    sum+=ds*textureLod(dense,uv,log2(ds/.02)).r;
    t+=ds;
  }
  return vec4(sum*extinction);
}
void main(){o0=look(0.);o1=look(1.);o2=look(2.);o3=look(3.);}
#endif
