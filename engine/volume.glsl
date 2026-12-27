// Shared by the volume builders and the camera pass.
precision highp float;
precision highp sampler3D;
precision highp sampler2D;
uniform sampler3D cells, form, field, lighting;
uniform vec3 span, origin, offset, sun;
uniform float extinction, erosion;
uniform int kind;
uniform float seconds;
uniform vec3 flow; // horizontal shear, thermal lift, vorticity
bool blanket(){return kind==5||kind==7;}
float textureStrength(){
  if(kind==3)return .132;
  if(kind==2)return .55;
  if(kind==4)return .305;
  return 1.;
}
const vec3 UP=vec3(0.,1.,0.);
float sat(float v){return clamp(v,0.,1.);}
vec4 noise3(vec3 p){return textureLod(cells,p+offset,0.);}
// Width of a pixel at the current sample in km. Zero selects full detail.
float footprint=0.;
// The noise tile has 96 texels per unit. Drop octaves narrower than a pixel.
vec4 noiseLod(vec3 p,float frequency){
  return textureLod(cells,p+offset,log2(max(1.,footprint*frequency*96.)));
}
vec3 coord(vec3 p){return (p-origin)/span+.5;}
vec3 world(vec3 uv){return (uv-.5)*span+origin;}
// Shear and rotation depend on height alone, so they can be inverted exactly.
// carry maps world space to the stored volume, release maps back. Light rays
// are straight in world space and must bend with the volume when it turns.
float shearAt(float h,float seconds){
  float t=seconds*.018;
  // Open decks can advect indefinitely, isolated towers return.
  float drift=blanket()?t*1.6:sin(t)*.84;
  return flow.x*drift*(.1+h*h);
}
mat2 spinAt(float h,float y,float seconds){
  float spin=flow.z*(kind==6?.74:.23)*sin(seconds*.018*.86)*(.4+.7*h);
  if(kind==6)spin+=.074*sin(.007*seconds+y*.25);
  float c=cos(spin),s=sin(spin);
  return mat2(c,-s,s,c);
}
vec3 carryAt(vec3 p,float seconds){
  float h=sat(coord(p).y);
  p.x-=shearAt(h,seconds);
  p.xz=spinAt(h,p.y,seconds)*p.xz;
  return p;
}
vec3 releaseAt(vec3 q,float seconds){
  float h=sat(coord(q).y);
  q.xz=q.xz*spinAt(h,q.y,seconds);
  q.x+=shearAt(h,seconds);
  return q;
}
vec3 carry(vec3 p){return carryAt(p,seconds);}
vec3 release(vec3 q){return releaseAt(q,seconds);}
// Keep advection bounded. Eddy phases, condensation and edge peel continue
// independently at three scales. The density and light cache move together.
vec3 advectAt(vec3 p,float seconds){
  float h=coord(p).y;
  float t=seconds*.018;
  // Sample backwards along a sheared streamline. Displacement tapers to
  // zero at the walls below.
  vec3 q=carryAt(p,seconds);
  vec4 w=noise3(q*.126+seconds*vec3(-.0011,-.00053,.00034));
  float billow=sin(t*1.27+.54*q.x+.75*q.z)-sin(.54*q.x+.75*q.z);
  float layer=kind==3?.33:kind==4?-.52:1.;
  q.y-=layer*flow.y*(.22*sin(t*1.67)*(.5+w.r)+.142*billow)*smoothstep(.05,.52,h);
  q+=textureStrength()*(.174+.21*flow.z*sin(.68*t))*(w.rgb-.5);
  q.x+=.09*sin(.017*seconds+.8*p.y);
  if(blanket())q.y+=.34*sin(q.x*.43+q.z*.13+seconds*.002);
  vec3 edge=abs(coord(p)-.5);
  float wall=blanket()?edge.y:max(max(edge.x,edge.y),edge.z);
  return mix(q,p,smoothstep(.396,.499,wall));
}
vec3 advect(vec3 p){return advectAt(p,seconds);}
// Distance in km squeezed into 0 to 1, so that it also fits eight bits.
float depthCode(float d){return d/(d+10.);}
float depthOf(float code){return 10.*code/max(1e-4,1.-code);}
float mask(float d){return smoothstep(-.018,.181,d);}
float cell(vec4 a){return dot(a.gba,vec3(.64,.265,.095))-.485;}
float macro(vec3 p){
  return (textureLod(form,coord(p),0.).x-.5)*1.68;
}
// Decks repeat, so their noise has to come round after one span as well.
vec3 tiled(vec3 p,float frequency){
  vec3 k=vec3(frequency);
  if(blanket())k.xz=round(frequency*span.xz)/span.xz;
  return p*k;
}
float structure(vec3 p){
  float base=macro(p);
  if(base<-.61&&kind!=7&&kind!=6&&kind!=2&&kind!=3)return -.5;
  vec4 m=noise3(tiled(p,.077));
  vec4 a=noise3(tiled(p,.147)+.064*(m.brg-.5));
  vec4 b=noise3(tiled(p,.359)+.046*(a.rab-.5));
  vec4 c=noise3(tiled(p,.782)+.041*(b.rga-.5));
  if(kind==2){
    float curve=.24*sin(.75*p.x+.48*p.z+offset.z*4.)+.27*sin(p.z*.8);
    vec3 pos=p-vec3(0.,curve+.13*p.x-.019*p.x*p.x,.21*p.x);
    vec4 tails=noise3(pos*vec3(.052,.61,.239)+.069*(m.rga-.5));
    vec4 fibres=noise3(pos*vec3(.076,1.41,.61)+.041*(tails.rgb-.5));
    float lines=.48*(tails.r-.5)+.26*cell(tails)+.18*cell(fibres)+.16*(fibres.r-.5);
    return .44*macro(pos+.31*(m.brg-.5))+erosion*lines-.131;
  }
  if(kind==3){
    vec3 q=p;
    q.y+=.019*p.x*p.x+.01*p.z*p.z+.032*sin(p.x*1.72+offset.y*6.);
    float d=macro(q+.09*(a.rgb-.5));
    return d+erosion*(.079*(m.r-.5)+.049*cell(b)+.033*cell(c));
  }
  if(kind==4){
    return macro(p+.235*(m.gbr-.5)+.133*(a.rgb-.5))+
           .25*(m.r-.5)+erosion*(.106*cell(a)+.06*cell(b)+.053*cell(c));
  }
  vec3 q=p+.49*(a.rbg-.5)+.28*(m.gbr-.5);
  float d=macro(q);
  if(kind==6){
    vec2 axis=p.xz-vec2(-1.04+p.y*.24,-.23)+.44*(m.gb-.5);
    float radius=length(axis*vec2(.96,1.14));
    float spin=atan(axis.y,axis.x)+offset.x*6.28;
    float band=p.y+.17*radius+.39*sin(spin*2.+radius*.61)+.49*(m.r-.5);
    float shelf=.32-abs(fract(.81*band+.13*sin(spin))-.5);
    float wall=1.67+.96*p.y+.79*sin(band*4.9)+.63*sin(spin*3.-p.y)+.53*(a.g-.5)-radius;
    float lathe=min(min(wall,.65*shelf),min(p.y-1.27,6.2-p.y));
    d=max(d-.28,lathe*2.32);
    return d+.38*(a.r-.5)+erosion*(.28*cell(b)+.182*cell(c)+.21*(b.r-.5)-.018);
  }
  if(kind==7){
    float sea=1.26+1.22*(m.r-.5)+.91*cell(a)-p.y;
    d=max(d,min(sea,p.y+.6));
  }
  if(kind==1&&p.y>7.){
    vec4 ice=noise3(p*vec3(.038,.58,.21)+.044*(a.grb-.5));
    d+=smoothstep(7.,8.3,p.y)*(.53*(ice.r-.5)+.39*cell(ice));
  }
  d+=.58*(m.r-.5)+.52*cell(a)+.23*(a.r-.5);
  d+=erosion*(.43*cell(b)+.275*cell(c)+.24*(b.r-.5)-.045);
  if(kind!=0)return min(d,p.y+.08+.14*(m.g-.5)+.15*cell(b));
  // Dry air entrained between rising columns leaves irregular, connected
  // low-density pockets. They admit sunlight well inside the formation.
  vec3 axis=vec3(.48+.27*sin(1.8*p.z+offset.y*5.),
                 1.99+.24*sin(1.47*p.z+.3)+.15*p.x,0.);
  vec2 gap=(p.xy-axis.xy)+.57*(m.br-.5)+.33*(a.rb-.5);
  float ch=length(gap*vec2(.91,1.24))-.54-.18*sin(p.z*2.1+offset.x*6.);
  float cleft=length(vec2(p.y-axis.y+.26*(a.g-.5),p.z-.6*p.x+.34*(m.r-.5)))-.48;
  d=min(d,min(ch,cleft)+.56*(a.r-.5)+.31*cell(b)+.17*cell(c));
  // The condensation level flattens only the underside.
  d=min(d,p.y+.095+.18*(m.g-.5)+.11*cell(b));
  return d;
}
