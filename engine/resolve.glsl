// Temporal accumulation. Follow each pixel back to where its cloud was in the
// previous frame, through both the camera and the motion of the volume.
uniform sampler2D current, depthTex, history, countTex;
uniform vec2 resolution, traced, subpixel, angles, lastAngles;
uniform vec3 eye, lastEye;
uniform float fov, lastFov, roll, lastRoll, lastSeconds, sequence, limit;
uniform int restart, frozen;
layout(location=0) out vec4 frag;
layout(location=1) out float count;

void basis(vec2 a,out vec3 right,out vec3 up,out vec3 ahead){
  vec3 front=vec3(sin(a.x),0.,cos(a.x));
  right=vec3(front.z,0.,-front.x);
  up=UP*cos(a.y)-front*sin(a.y);
  ahead=front*cos(a.y)+UP*sin(a.y);
}
// Position in the previous frame in pixels. Negative when it was not visible.
vec2 previous(float code){
  vec3 right,up,ahead;
  basis(angles,right,up,ahead);
  vec2 uv=(2.*gl_FragCoord.xy-resolution)/resolution.y;
  uv=mat2(cos(roll),sin(roll),-sin(roll),cos(roll))*uv;
  vec3 delta=normalize(ahead+tan(fov*.5)*(uv.x*right+uv.y*up));
  if(code<.999){
    vec3 p=eye+delta*depthOf(code);
    // A cloud that stands still moves with the camera alone.
    if(seconds==lastSeconds)delta=p-lastEye;
    else{
      // Undo shear and rotation exactly, then correct once for the eddies.
      vec3 q=advectAt(p,seconds);
      vec3 still=carryAt(p,seconds);
      still-=advectAt(releaseAt(still,lastSeconds),lastSeconds)-q;
      delta=releaseAt(still,lastSeconds)-lastEye;
    }
  }
  basis(lastAngles,right,up,ahead);
  float z=dot(delta,ahead);
  if(z<=1e-4)return vec2(-1.);
  uv=vec2(dot(delta,right),dot(delta,up))/(z*tan(lastFov*.5));
  uv=uv*mat2(cos(lastRoll),sin(lastRoll),-sin(lastRoll),cos(lastRoll));
  return .5*(uv*resolution.y+resolution);
}
// Catmull-Rom in nine bilinear taps. Repeated bilinear lookups would blur.
vec4 sharpHistory(vec2 position){
  vec2 centre=floor(position-.5)+.5,f=position-centre;
  vec2 w0=f*(-.5+f*(1.-.5*f)),w1=1.+f*f*(-2.5+1.5*f);
  vec2 w2=f*(.5+f*(2.-1.5*f)),w3=f*f*(-.5+.5*f),w12=w1+w2;
  vec2 a=(centre-1.)/resolution,b=(centre+w2/w12)/resolution,c=(centre+2.)/resolution;
  return (textureLod(history,vec2(a.x,a.y),0.)*w0.x+textureLod(history,vec2(b.x,a.y),0.)*w12.x+textureLod(history,vec2(c.x,a.y),0.)*w3.x)*w0.y
        +(textureLod(history,vec2(a.x,b.y),0.)*w0.x+textureLod(history,vec2(b.x,b.y),0.)*w12.x+textureLod(history,vec2(c.x,b.y),0.)*w3.x)*w12.y
        +(textureLod(history,vec2(a.x,c.y),0.)*w0.x+textureLod(history,vec2(b.x,c.y),0.)*w12.x+textureLod(history,vec2(c.x,c.y),0.)*w3.x)*w3.y;
}
void main(){
  // The traced image can be smaller than this one. Rays land in a different
  // place each frame, so that history fills in the pixels between them.
  bool full=traced==resolution;
  vec2 ratio=resolution/traced;
  ivec2 at=ivec2(gl_FragCoord.xy),cell=ivec2(gl_FragCoord.xy/ratio),top=ivec2(traced)-1;
  vec4 now=texelFetch(current,cell,0),old=now;
  float n=0.,gain=1.;
  bool settled=restart==0&&frozen==1;
  if(settled){
    // Nothing moved. Average without limits, as a still needs.
    old=texelFetch(history,at,0);
    n=texelFetch(countTex,at,0).r*COUNT;
  }
  if(!full||restart==0&&!settled){
    vec4 mean=vec4(0.),square=vec4(0.),near=vec4(0.);
    float weight=0.;
    vec2 code=vec2(1.);
    for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++){
      ivec2 p=clamp(cell+ivec2(x,y),ivec2(0),top);
      vec4 c=texelFetch(current,p,0);
      mean+=c;square+=c*c;
      // Rays do not pass through pixel centres. Weigh them by distance.
      vec2 r=(vec2(cell+ivec2(x,y))+.5+subpixel)*ratio-gl_FragCoord.xy;
      float w=exp(-2.29*dot(r,r));
      near+=w*c;weight+=w;
      // An edge pixel moves with the nearest cloud beside it.
      vec2 d=texelFetch(depthTex,p,0).rg;
      if(d.x<code.x)code=d;
    }
    mean/=9.;
    now=near/weight;
    // A pixel that no ray came close to has learnt less from this frame.
    if(!full)gain=clamp(weight,.02,1.);
    if(restart==0&&!settled){
      vec4 spread=sqrt(max(square/9.-mean*mean,0.))*.7+.004;
      vec2 position=previous(code.x);
      if(all(greaterThanEqual(position,vec2(.5)))&&all(lessThanEqual(position,resolution-.5))){
        old=sharpHistory(position);
        n=min(textureLod(countTex,position/resolution,0.).r*COUNT,8.);
        // Fog has no single depth. The further its near and far parts drift
        // apart on screen, the less of the past can be reused.
        if(code.x<.999)n/=1.+4.*distance(position,previous(code.y));
        // Pull history into the range of its neighbours. What had to move far
        // belonged to something else, so trust it less.
        vec4 offset=(old-mean)/spread;
        float outside=max(max(abs(offset.r),abs(offset.g)),max(abs(offset.b),abs(offset.a)));
        if(outside>1.){
          old=mean+(old-mean)/outside;
          n*=mix(1.,.4,sat((outside-1.)*.5));
        }
      }
    }
  }
  float kept=min(n,limit/(1.-limit)),blend=kept/(kept+gain);
  frag=mix(now,old,blend);
#ifndef DEEP
  // Rounding to eight bits needs dither. In a float history it would pile up.
  float jitter=fract(52.982*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715)))+sequence);
  frag.rgb+=(jitter-.5)/255.;
#endif
  count=(n+gain)/COUNT;
}
