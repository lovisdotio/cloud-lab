uniform vec2 resolution,angles,subpixel;
uniform vec3 eye, zenith,horizon,below,direct,sky,bounce;
uniform float detail; // height in pixels of the finished image
uniform float fov, scattering, rays, haze, halo, exposure, sequence;
uniform int quality, diagnostic;
uniform float margin; // how much wider than the finished image this one is
uniform float reveal, cutPlane, roll;

#ifdef SOLID
layout(location=0) out vec4 o0;layout(location=1) out vec4 o1;layout(location=2) out vec4 o2;layout(location=3) out vec4 o3;
vec4 frag;vec2 depth;
uniform vec3 texel;
uniform float slice;
uniform sampler2D ahead;
#ifndef DENSE
uniform sampler3D dense,farther;
uniform float sharpened;
#endif
const int scouted=0;
#else
layout(location=0) out vec4 frag;
#endif
#if !defined(SCOUT)&&!defined(SOLID)
layout(location=1) out vec2 depth; // mean and far edge of the visible cloud
uniform sampler2D ahead; // distance to the first cloud for blocks of pixels
uniform int scouted;
#endif
const int BLOCK=8;

// A soft horizon through the entire lower hemisphere. No surface intersection.
vec3 skyLight(vec3 ray,float mu,bool streaks,out vec3 air){
  float y=ray.y+.047;
  float fall=sqrt(.0009+y*y);
  vec3 high=mix(zenith,horizon,exp(-9.1*fall));
  vec3 low=mix(below,horizon,exp(-6.5*fall));
  vec3 color=mix(low,high,smoothstep(-.09,.06,y));
  float a=max(.0,1.-mu);
  vec3 haloColor=direct*halo;
  color+=haloColor*(.028*exp(-4.9*a)+.152*exp(-30.*a));
  // Wind-streaked vapour at the tropopause. Project a thin shell onto
  // the view sphere, with smooth coordinates even below the horizon.
  if(streaks){
    vec3 uv=ray*vec3(1.16,5.7,1.85)+eye*.011-vec3(seconds*.00027,0.,0.);
    vec4 a0=noise3(uv*.51);
    vec4 a1=noise3(uv*1.45+.23*(a0.rga-.5));
    vec4 a2=noise3(uv*4.7+.19*(a1.rbg-.5));
    float vapour=smoothstep(.52,.81,a0.r*.53+a1.r*.29+a2.r*.18);
    color+=vapour*(.028+halo*.018)*(direct*.33+sky)*(.43+.57*exp(-9.*abs(y)));
  }
  air=color;
  color+=haloColor*(.34*exp(-170.*a)+1.5*exp(-1470.*a)+7.*exp(-14500.*a));
  float moon=1.-smoothstep(.38,.63,direct.r);
  float disk=smoothstep(.99997-moon*.000076,.999984-moon*.000076,mu);
  return color+direct*42.*disk;
}

float boundary(vec3 p,float d,int octaves){
  vec3 scroll=seconds*vec3(-.0031,-.0018,.00048);
  if(kind==2){
    p.y-=.24*sin(.75*p.x+.48*p.z+offset.z*4.)+.13*p.x-.019*p.x*p.x;
    p*=vec3(.082,1.73,.62);
  }
  vec4 a=noiseLod(p*1.48+scroll,1.48);
  float ripple=.207*cell(a)+.101*(a.r-.5);
  if(octaves>1){
    vec4 b=noiseLod(p*3.84+.047*(a.brg-.5)+scroll*1.72,3.84);
    ripple+=.096*cell(b);
    if(octaves>2){
      vec4 c=noiseLod(p*9.5+.052*(b.rab-.5)+scroll*2.96,9.5);
      ripple+=.052*cell(c)+.029*(c.r-.5);
    }
  }
  return d+erosion*ripple*textureStrength();
}

float forwardPhase(float mu,float g){
  float d=1.+g*g-2.*g*mu;
  return (1.-g*g)/(d*sqrt(d));
}
// Where the light samples sit towards the sun and the length each stands for,
// in km. Together with the first 10 m they reach 800 m, then the cache follows.
const vec2 SHADOW[5]=vec2[5](vec2(.032,.045),vec2(.092,.075),vec2(.195,.13),vec2(.365,.21),vec2(.635,.33));
float shadowDepth(vec3 p,float k,float T){
  vec3 uv=coord(p);
  // The sun as seen from inside the turned and sheared volume.
  vec3 toSun=(carry(release(p)+.205*sun)-p)/.205;
  vec3 dir=toSun/span;
  float depth,reach;
  if(quality>0&&T>.35){
    // The cache has neither the resolution nor the erosion for the shadows that
    // lobes cast on each other. Resolve those where the eye can see them.
    depth=.01*k;
    reach=.8;
    for(int i=0;i<5;++i){
      vec3 q=p+SHADOW[i].x*toSun;
      float d=textureLod(field,coord(q),0.).r-.5;
      // The distant samples each stand for more than the finer octave can show.
      if(abs(d)<.28)d=boundary(q,d,i<2||quality==2||kind==2?2:1);
      depth+=SHADOW[i].y*mask(d);
    }
  }else{
    // Behind most of the cloud, one eroded sample and the field are enough.
    vec3 q=p+.035*toSun;
    float d=textureLod(field,coord(q),0.).r-.5;
    if(quality>0&&abs(d)<.28)d=boundary(q,d,2);
    depth=.014*k+.063*mask(d)+.128*textureLod(field,uv+.128*dir,0.).g;
    reach=.205;
  }
  vec4 cache=textureLod(lighting,uv+reach*dir,0.);
  return depth*extinction+(1./max(.022,cache.r)-1.)/.24;
}
vec3 scatter(vec3 p,float mu,float k,float phase,float T){
  vec3 uv=coord(p);
  float tau=shadowDepth(p,k,T);
  float h=sat((p.y+.22)/(origin.y*2.2));
  vec4 aperture=textureLod(lighting,uv,0.);
  float openSky=aperture.g;
  // Successive orders have shorter effective optical paths and broader lobes.
  float beam=phase*exp(-tau);
  float multiple=(.406+.103*mu)*exp(-.32*tau)+(.221+.02*mu)*exp(-.094*tau)+.068*exp(-.034*tau);
  // Irradiance from illuminated neighbours at two radii. The B channel
  // contains the product of occupied fraction and outgoing radiance.
  vec4 local=textureLod(lighting,uv,2.);
  vec4 wide=textureLod(lighting,uv+UP*.042,3.6);
  float indirect=local.b*.31+wide.b*.52;
  vec3 fill=sky*(.038+.095*h+(.16+.34*h)*openSky)+bounce*(.245+.19*(1.-h));
  float baseLight=kind==4?1.06:kind==6?.73:.24;
  fill+=aperture.a*baseLight*(bounce*.76+direct*.041+sky*.092);
  vec3 reflected=direct*(multiple+indirect)+fill;
  // In frontal light, leave headroom for surface relief. Broadly occluded
  // pockets collect less diffuse light than the sun-facing ridges.
  float back=smoothstep(.03,.91,-mu);
  float relief=mix(.42,1.,openSky);
  float shoulder=mix(1.,.49*relief+.06,back);
  return (direct*beam+scattering*reflected*(diagnostic==4&&gl_FragCoord.x<resolution.x*reveal?0.:1.))*shoulder;
}

#ifdef FROZEN
uniform sampler3D solid,glow,suns,skies,slopes;
uniform float simulated,thick,relief;
// Sunlight against the sky, and how far a few collisions spread it. Both are
// set by eye, so that a stored cloud is about as bright as a moving one.
const float SUN=.4,SPREAD=.6;
uniform float voxels; // samples per km of the solid
vec4 solidAt(vec3 p){return textureLod(solid,coord(p),log2(max(1.,footprint*voxels)));}
vec3 toward; // the view ray
float phaseOnce,phaseFew;
float open_;
vec3 shares; // of the sky's three colours in the light at this point
vec3 simulatedLight(vec3 p,float mu,float tau){
  vec3 uv=coord(p);
  vec4 a=textureLod(suns,uv,0.),b=textureLod(skies,uv,0.);
  // Light that met no droplet, light that met a few and hardly turned, and
  // light that wandered. Only the last is smooth enough for the coarse volume.
  float once=phaseOnce*exp(-tau);
  float few=phaseFew*(exp(-(1.-PEAK)*tau)-exp(-tau));
  float many=max(0.,a.x+dot(a.yzw,toward));
  // Droplets absorb nothing, so shade under an even sky is almost flat. Relief
  // darkens what faces little open sky. It is a choice of look, zero is physics.
  open_=1.;
  if(relief>0.){vec2 o=textureLod(glow,uv,0.).rg;open_=mix(1.,.47+.85*max(o.x,.75*o.y),relief);}
  shares=b.rgb*max(0.,1.+dot(textureLod(slopes,uv,0.).xyz,toward)/max(1e-4,b.x+b.y+b.z));
  return SUN*direct*(once+scattering*(few+many));
}
vec3 shade(vec3 p,float mu,float tau,float phase){
  if(simulated>.5)return simulatedLight(p,mu,tau);
  vec4 soft=textureLod(glow,coord(p),0.);
  float h=sat((p.y+.22)/(origin.y*2.2)),openSky=soft.r,indirect=soft.b;
  // Successive orders have shorter effective optical paths and broader lobes.
  float beam=phase*exp(-tau);
  float multiple=(.406+.103*mu)*exp(-.32*tau)+(.221+.02*mu)*exp(-.094*tau)+.068*exp(-.034*tau);
  vec3 fill=sky*(.038+.095*h+(.16+.34*h)*openSky)+bounce*(.245+.19*(1.-h));
  float baseLight=kind==4?1.06:kind==6?.73:.24;
  fill+=soft.g*baseLight*(bounce*.76+direct*.041+sky*.092);
  vec3 reflected=direct*(multiple+indirect)+fill;
  // In frontal light, leave headroom for surface relief. Broadly occluded
  // pockets collect less diffuse light than the sun-facing ridges.
  float back=smoothstep(.03,.91,-mu);
  float relief=mix(.42,1.,openSky);
  float shoulder=mix(1.,.49*relief+.06,back);
  return (direct*beam+scattering*reflected*(diagnostic==4&&gl_FragCoord.x<resolution.x*reveal?0.:1.))*shoulder;
}
#endif
vec2 intersect(vec3 p,vec3 rd){
  vec3 r=mix(vec3(-1.),vec3(1.),step(0.,rd))/max(abs(rd),vec3(1e-6));
  vec3 box=span;
  if(blanket())box.xz=vec2(140.);
  vec3 a=(origin-.5*box-p)*r, b=(origin+.5*box-p)*r;
  vec3 lo=min(a,b),hi=max(a,b);
  return vec2(max(0.,max(lo.x,max(lo.y,lo.z))),min(hi.x,min(hi.y,hi.z)));
}

// Decks fade into the haze before the far side of their box.
const float DECK=42.;
vec2 cloudBounds(vec3 rd){
  vec2 bounds=intersect(eye,rd);
  if(blanket())bounds.y=min(bounds.y,DECK);
  return bounds;
}
float stepAt(float t){
  float ds=(quality==2?.023:quality==1?.06:.062)*(.55+.45*smoothstep(.0,.72,t)+.04*t);
  if(blanket())ds+=max(.0,t-6.)*.019;
  return ds;
}
// Below this the finest erosion cannot reach the surface.
float clearance(){return -.15*textureStrength()*min(1.48,erosion*.74)-.016;}

#ifdef SCOUT
// Most steps of a ray fall in the air before the first cloud. Walk that part
// once for a block of pixels, in a field blurred to the width of the block.
float approach(vec3 rd){
  vec2 bounds=cloudBounds(rd);
  float clear=clearance(),t=bounds.x;
  float texels=14.*2.*tan(fov*.5)/resolution.y;
  for(int i=0;i<1024;++i){
    if(t>=bounds.y)break;
    float ds=stepAt(t),lod=clamp(log2(max(1.,t*texels)),0.,4.);
    float d=textureLod(field,coord(advect(eye+t*rd)),lod).r-.5;
    // A blurred field reads low at thin cloud, so leave room for that.
    if(d>clear-1.5*ds-.1*(1.+lod))return max(0.,t-1.5*ds);
    t+=ds;
  }
  return 1e4;
}
#else
vec3 integrate(vec3 rd,float mu,float jitter,out float transmittance,out vec2 code){
  vec2 bounds=cloudBounds(rd);
  float limit=blanket()?DECK:max(length(origin-eye)+.54*length(span),1.);
  float phase=.22+.335*forwardPhase(mu,.64)+.043*forwardPhase(mu,.89)+.13*forwardPhase(mu,-.28);
#ifdef FROZEN
  vec3 mix3=vec3(0.);float amount=0.,shown=0.;
  toward=rd;phaseOnce=droplet(mu);phaseFew=hg(mu,SPREAD);
#endif
  float T=1.;
  vec3 sum=vec3(0.);
  float t=bounds.x;
  float first=0.,second=0.;
  float pixel=2.*tan(fov*.5)/detail;
#ifdef FROZEN
  float clear=-.03; // erosion is already in the solid
#else
  float clear=clearance();
#endif
  float d=-.5;
  float start=0.;
  if(scouted==1){
    // Cloud beside this block can still reach into it.
    ivec2 block=ivec2(gl_FragCoord.xy)/BLOCK,top=textureSize(ahead,0)-1;
    start=1e4;
    for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++)
      start=min(start,texelFetch(ahead,clamp(block+ivec2(x,y),ivec2(0),top),0).r);
    if(start>=bounds.y)t=bounds.y;
  }
  // Live frames stop once two percent of the light is left. Stills go on.
  float rest=quality==2?.004:.02;
  // At the finest step the longest diagonal takes ~930 intervals.
  // Preserve coverage even for a ray starting inside the volume.
  for(int i=0;i<1024;++i){
    if(t>=bounds.y||T<rest)break;
    float ds=stepAt(t);
    // Take the same steps through clear air, only without looking.
    if(t<start){t+=ds;continue;}
    // What lies behind dense cloud shows less, so it needs fewer samples.
    if(quality<2)ds*=1.+.8*(1.-T)*(1.-T);
    footprint=t*pixel;
    // One step can absorb most of the light. Halve those that may hold an
    // edge, as far as the field can change within about one step.
    float margin=1.5*ds;
    bool split=quality>0&&extinction*ds>.3;
    int parts=1;
    vec3 p;
#ifdef FROZEN
    vec4 s;
#endif
    if(split&&d>clear-margin&&d<.2+margin)parts=2;
    else{
#ifdef FROZEN
      p=eye+(t+jitter*ds)*rd;
      s=solidAt(p);d=s.r;
#else
      p=advect(eye+(t+jitter*ds)*rd);
      d=textureLod(field,coord(p),0.).r-.5;
#endif
      if(d<clear-margin){
        // After erosion and advection d is not a safe distance. Skipping
        // ahead can cross a thin wisp and shift every subsequent sample.
        t+=ds;
        continue;
      }
      if(split&&d<.2+margin)parts=2;
    }
    float dt=ds/float(parts);
    for(int j=0;j<parts;++j){
      float at=t+(float(j)+jitter)*dt;
      if(parts>1){
#ifdef FROZEN
        p=eye+at*rd;
        s=solidAt(p);d=s.r;
#else
        p=advect(eye+at*rd);
        d=textureLod(field,coord(p),0.).r-.5;
#endif
      }
#ifdef FROZEN
      float eroded=d;
#else
      if(d<clear)continue;
      float eroded=d<.39?boundary(p,d,quality>0?3:2):d;
#endif
      float k=mask(eroded);
      if(k<=.0002)continue;
#ifdef FROZEN
      vec3 light=shade(p,mu,s.g,phase);
#else
      vec3 light=scatter(p,mu,k,phase,T);
#endif
      // Resolve depth inside saturated fog with a short near-field fade.
      // It keeps eddies visible while flying a few metres from a dense lobe.
      float local=k,near=1.;
      if(at<1.4){
#ifdef FROZEN
        p=advect(p);
#endif
        vec4 eddy=noise3(p*.93-seconds*.001);
        float wet=smoothstep(.12,.84,.62*eddy.r+.38*eddy.b);
        float nearFade=smoothstep(.16,1.4,at);
        local*=mix(.024+.14*wet,1.,nearFade);
        near=mix(.54+wet*.87,1.,nearFade);
        light*=near;
      }
      float w=T*(1.-exp(-local*extinction*dt));
#ifdef FROZEN
      if(simulated>.5){mix3+=w*near*shares;amount+=w*near;shown+=w*near*open_;}
#endif
      first+=w*at;
      second+=w*at*at;
      sum+=w*light;
      T-=w;
    }
    t+=ds;
  }
#ifdef FROZEN
  if(simulated>.5&&T<1.){
    // The sky behind, seen through droplets that turned its light a little.
    float a=thick*(1.-PEAK),through=abs(a-1.)<.02?-T*log(max(T,1e-9)):(pow(max(T,1e-9),a)-T)/(1.-a);
    // A cloud absorbs nothing, so under an even sky it would look like the sky.
    // That fixes the total, and the stored shares only decide the colour.
    mix3+=PEAK*through*skyWeights(rd);
    mix3*=shown/max(1e-6,mix3.x+mix3.y+mix3.z);
    sum+=scattering*(mix3.x*zenith+mix3.y*horizon+mix3.z*below);
  }
#endif
  float seen=1.-T;
  T*=smoothstep(rest,2.*rest,T);
  if(quality<2&&seen>0.){
    // Let the visible cloud stand for what was left out behind it.
    float whole=(1.-T)/seen;
    sum*=whole;first*=whole;second*=whole;
  }
  transmittance=T;
  code=vec2(1.);
  if(T<.98){
    float mean=first/(1.-T);
    float deviation=sqrt(max(0.,second/(1.-T)-mean*mean));
    code=vec2(depthCode(mean),depthCode(mean+deviation));
  }
  float travel=first+T*limit;
  float fog=1.-exp(-.0062*haze*travel);
  if(blanket())fog=1.-(1.-fog)*(1.-smoothstep(7.,38.,travel));
  // Leave out the faint streaks where next to nothing of the sky shows.
  vec3 air,background=skyLight(rd,mu,T+(1.-T)*fog>.01,air);
  vec3 rad=mix(sum,air*(1.-T),fog)+T*background;
  // Sample actual sun visibility along the camera ray in unoccupied air.
  float len=min(23.,travel);
  if(len>.0&&rays>0.){
    float occluded=0.;
    int n=quality==2?28:quality==1?16:13;
    for(int i=0;i<28;++i){
      if(i>=n)break;
      vec3 q=eye+len*((float(i)+jitter)/float(n))*rd;
      vec2 interval=intersect(q,sun);
      if(interval.x>=interval.y)continue;
#ifdef FROZEN
      float visibility=textureLod(glow,coord(q+sun*interval.x),0.).a;
#else
      vec3 uv=coord(advect(q+sun*interval.x));
      float visibility=textureLod(lighting,uv,.0).r;
#endif
      occluded+=(1.-visibility*visibility)*exp(-.093*interval.x);
    }
    float path=occluded*len/float(n);
    float strength=rays*haze*path;
    float forward=pow(max(0.,mu),8.);
    rad*=exp(-min(1.37,strength*(.079+forward*.103)*(.66+.34*T)));
    rad+=direct*rays*haze*(.0003+.0056*forward)
           *max(0.,len-path)*exp(-.086*path);
  }
  return rad;
}

vec3 labBackground(){
  vec2 xy=gl_FragCoord.xy/resolution, p=(xy-.5)*vec2(resolution.x/resolution.y,1.);
  float dots=1.-smoothstep(.4,1.24,length(mod(gl_FragCoord.xy,28.)-14.));
  float g=exp(-3.7*dot(p,p));
  return vec3(.015,.026,.051)+vec3(.031,.075,.104)*g+vec3(.11,.15,.18)*dots*.70;
}

// SDF isopleths, clipped voxel sections and irradiance with light paths.
vec3 inspectVolume(vec3 rd,float jitter){
  vec2 hit=intersect(eye,rd);
  float t=hit.x,T=1.;
  vec3 result=vec3(0.);
  vec3 cyan=vec3(.16,.7,.99),ivory=vec3(.85,.99,1.),gold=vec3(1.,.42,.095);
  vec3 start=eye;
  float plane=origin.z+(cutPlane-.5)*span.z;
  float crossing=abs(rd.z)>.0001?(plane-eye.z)/rd.z:-1.;
  vec3 hitP=eye+rd*crossing;
  bool cut=diagnostic==2&&cutPlane>0.;
  if(cut&&rd.z>0.)t=max(t,crossing);
  if(cut&&rd.z<0.)hit.y=min(hit.y,crossing);
  vec3 beamDir=normalize(cross(sun,vec3(0.,0.,1.))+vec3(1e-7));
  float q=dot(beamDir,eye-origin);
  float b=dot(beamDir,rd);
  for(int i=0;i<282;i++){
    if(t>=hit.y||T<.006||t>39.)break;
    vec3 v=eye+rd*t;
    if(diagnostic==1){
      float d=macro(v);
      if(d>-.002){
        vec2 e=vec2(.039,0.);
        vec3 n=normalize(vec3(macro(v-e.xyy)-macro(v+e.xyy),
                    macro(v-e.yxy)-macro(v+e.yxy),macro(v-e.yyx)-macro(v+e.yyx))+1e-6);
        float rim=pow(1.-abs(dot(rd,n)),2.);
        float width=max(.002,t/resolution.y)*1.16;
        float h=v.y+.03*v.z;
        float curve=abs(fract(h*12.+.5)-.5)/12.;
        float isoline=1.-smoothstep(width*.11,width*.88,curve);
        float major=1.-smoothstep(width*.18,width,abs(fract(3.*h+.5)-.5)/3.);
        float intensity=pow(max(.0,.5+.5*dot(n,normalize(vec3(.33,.72,-.7)))),2.);
        float edge=exp(-abs(v.y-origin.y-(cutPlane-.5)*span.y)*10.);
        vec3 tint=mix(cyan,ivory,intensity);
        vec3 lit=tint*(.038+intensity*.21+rim*.44)
          +mix(tint,gold,edge)*(isoline*(.5+.37*intensity)+.46*major)+gold*edge*(.65+.3*rim);
        result=lit;T=0.;break;
      }
      t+=max(.003,-d*.65);
      continue;
    }
    float ds=.037+.002*t;
    vec3 p=advect(v+jitter*ds*rd);
    vec3 uv=coord(p);
    float d=textureLod(field,uv,0.).r-.5;
    if(diagnostic==2&&d<-.24){t+=max(ds,-d*.45);continue;}
    if(abs(d)<.35)d=boundary(p,d,3);
    float k=mask(d);
    vec4 cache=textureLod(lighting,uv,0.);
    float depth=(1./max(.015,cache.r)-1.)/.24;
    float vis=exp(-.21*depth);
    vec3 c;
    float tau;
    if(diagnostic==2){
      float rim=smoothstep(.0,.32,d);
      c=mix(cyan*.45,ivory,rim)*(.67+.81*vis);
      c+=gold*.42*cache.b;
      tau=k*ds*1.35;
    }else{
      // A sheet of parallel test rays in the plane spanned by the sun
      // and its projected normal. Beam energy is the cached transmission.
      vec3 orth=cross(beamDir,sun);
      float sheet=exp(-abs(dot(orth,v-origin))*6.);
      float axis=(q+b*t)*5.25;
      float lines=pow(.5+.5*cos(axis*6.283185),9.);
      float lengthwise=dot(sun,v-origin);
      float glint=pow(.5+.5*cos(lengthwise*4.4+seconds*2.2+floor(axis+.5)*17.),7.);
      float leak=exp(-depth);
      float beam=lines*sheet*(.52+1.26*glint)*leak;
      float density=k*8.5;
      float vapour=(.044+.07*sheet)*vis*(1.-k);
      tau=ds*(density+vapour);
      c=mix(vec3(.05,.061,.14),cyan*.59,vis);
      c+=(ivory*.59+gold*.85)*leak*k;
      result+=T*ds*(gold+.28*ivory)*beam*3.14;
    }
    float a=T*(1.-exp(-tau));
    result+=a*c;T-=a;
    t+=ds;
  }
  vec3 color=result+labBackground()*T;
  if(cut&&crossing>=0.){
    vec3 uv=coord(hitP);
    vec2 halfWidth=abs(uv.xy-.5);
    if(max(halfWidth.x,halfWidth.y)<.482){
      // The section is evaluated at the intersection, independent of step jitter.
      vec3 pos=advect(hitP);
      float d=textureLod(field,coord(pos),0.).r-.5;
      if(abs(d)<.38)d=boundary(pos,d,3);
      float rho=mask(d);
      float levels=.5+.5*cos(99.*d);
      float iso=pow(levels,5.);
      vec2 gr=abs(fract(hitP.xy*4.+.5)-.5);
      float grid=(1.-smoothstep(.015,.042,min(gr.x,gr.y)));
      float mark=step(.480,max(halfWidth.x,halfWidth.y));
      vec3 scan=gold*(.11*grid+.015+mark*.52);
      vec3 probe=mix(vec3(.51,.062,.024),gold+.43*ivory,smoothstep(.02,.48,d));
      float weight=rd.z>0.?1.:T;
      color+=weight*scan;
      color=mix(color,probe+iso*.32*ivory+grid*.11,min(.98,weight*(.17+.82*rho)*smoothstep(-.028,.034,d)));
      color+=weight*exp(-abs(d)*72.)*vec3(1.,.65,.27);
    }
  }
  return color;
}

#endif
// Compress the upper stops gently. History is kept in this encoding.
vec3 film(vec3 x){
  x*=exp2(exposure);
  vec3 v=x*(1.32*x+.159)/(x*(1.32*x+.95)+.224);
  return pow(max(v,vec3(0.)),vec3(.48));
}
#ifdef SOLID
vec4 store(float z){
  vec3 p=advect(world(vec3(gl_FragCoord.xy,slice+z+.5)*texel));
#ifdef DENSE
  float d=textureLod(field,coord(p),0.).r-.5;
  if(d<clearance()-.06)return vec4(0.);
  return vec4(mask(d<.39?boundary(p,d,3):d));
#elif defined(SOFT)
  vec3 uv=coord(p);
  vec4 a=textureLod(lighting,uv,0.);
  float indirect=textureLod(lighting,uv,2.).b*.31+textureLod(lighting,uv+UP*.042,3.6).b*.52;
  return vec4(a.g,a.a,indirect,a.r);
#else
  float d=textureLod(field,coord(p),0.).r-.5;
  if(d<clearance()-.06)return vec4(max(d,-.5),40.,0.,0.);
  if(d<.39)d=boundary(p,d,3);
  if(sharpened<.5)return vec4(clamp(d,-.5,.5),min(shadowDepth(p,mask(d),1.),200.),0.,0.);
  // Walk the finished shape towards the sun, then take over the stored rest.
  vec3 at=world(vec3(gl_FragCoord.xy,slice+z+.5)*texel);
  float sum=0.,t=0.;
  for(int i=0;i<26;i++){
    float ds=.02*exp2(floor(float(i)/9.));
    sum+=ds*textureLod(dense,coord(at+(t+.5*ds)*sun),floor(float(i)/9.)).r;
    t+=ds;
  }
  return vec4(clamp(d,-.5,.5),min(sum*extinction+textureLod(farther,coord(at+t*sun),0.).r,200.),0.,0.);
#endif
}
void main(){o0=store(0.);o1=store(1.);o2=store(2.);o3=store(3.);}
#else
void main(){
  vec2 uv=(2.*(gl_FragCoord.xy+subpixel)-resolution)/resolution.y;
  uv=mat2(cos(roll),sin(roll),-sin(roll),cos(roll))*uv;
  vec3 front=vec3(sin(angles.x),0.,cos(angles.x));
  vec3 right=vec3(front.z,0.,-front.x);
  vec3 up=UP*cos(angles.y)-front*sin(angles.y);
  vec3 rd=normalize(front*cos(angles.y)+UP*sin(angles.y)+tan(fov*.5)*(uv.x*right+uv.y*up));
#ifdef SCOUT
  frag=vec4(approach(rd));
#else
  float jitter=fract(52.982*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715)))+sequence);
  float mu=clamp(dot(rd,sun),-1.,1.);
  float transmittance=0.;
  depth=vec2(1.);
  vec3 color;
  float edgeX=gl_FragCoord.x-resolution.x*reveal;
  if(diagnostic>=5&&edgeX<0.){
    color=labBackground();
  }else if(diagnostic>0&&diagnostic<4&&edgeX<0.){
    color=inspectVolume(rd,jitter);
  }else{
    vec3 rad=integrate(rd,mu,jitter,transmittance,depth);
    vec2 edge=(gl_FragCoord.xy/resolution-.5)*margin;
    color=film(rad*(1.-.47*dot(edge,edge)));
  }
  if(diagnostic>0&&reveal>0.&&reveal<1.&&abs(edgeX)<1.)color=vec3(1.);
  // A float history does not clamp by itself.
  color=clamp(color,0.,1.);
  frag=vec4(color,transmittance);
#endif
}

#endif
