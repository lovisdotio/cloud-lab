// WGSL port of trace.glsl.
struct View{
  resolution:vec2f,
  angles:vec2f,
  subpixel:vec2f,
  eye:vec3f,
  zenith:vec3f,
  horizon:vec3f,
  below:vec3f,
  direct:vec3f,
  sky:vec3f,
  bounce:vec3f,
  flow:vec3f, // horizontal shear, thermal lift, vorticity
  fov:f32,
  seconds:f32,
  scattering:f32,
  rays:f32,
  haze:f32,
  halo:f32,
  exposure:f32,
  sequence:f32,
  blend:f32,
  quality:i32,
  diagnostic_:i32, // diagnostic is reserved in WGSL
  reveal:f32,
  cutPlane:f32,
  roll:f32,
}
@group(0) @binding(1) var<uniform> view:View;
@group(0) @binding(6) var history:texture_2d<f32>;
// gl_FragCoord. Pixels count from the bottom-left corner, as in WebGL.
var<private> fragCoord:vec2f;

// A soft horizon through the entire lower hemisphere. No surface intersection.
fn skyLight(ray:vec3f,mu:f32,air:ptr<function,vec3f>)->vec3f{
  let y=ray.y+.047;
  let fall=sqrt(.0009+y*y);
  let high=mix(view.zenith,view.horizon,exp(-9.1*fall));
  let low=mix(view.below,view.horizon,exp(-6.5*fall));
  var color=mix(low,high,smoothstep(-.09,.06,y));
  let a=max(0.,1.-mu);
  let haloColor=view.direct*view.halo;
  color+=haloColor*(.028*exp(-4.9*a)+.152*exp(-30.*a));
  // Wind-streaked vapour at the tropopause. Project a thin shell onto
  // the view sphere, with smooth coordinates even below the horizon.
  let uv=ray*vec3f(1.16,5.7,1.85)+view.eye*.011-vec3f(view.seconds*.00027,0.,0.);
  let a0=noise3(uv*.51);
  let a1=noise3(uv*1.45+.23*(a0.rga-.5));
  let a2=noise3(uv*4.7+.19*(a1.rbg-.5));
  let vapour=smoothstep(.52,.81,a0.r*.53+a1.r*.29+a2.r*.18);
  color+=vapour*(.028+view.halo*.018)*(view.direct*.33+view.sky)*(.43+.57*exp(-9.*abs(y)));
  *air=color;
  color+=haloColor*(.34*exp(-170.*a)+1.5*exp(-1470.*a)+7.*exp(-14500.*a));
  let moon=1.-smoothstep(.38,.63,view.direct.r);
  let disk=smoothstep(.99997-moon*.000076,.999984-moon*.000076,mu);
  return color+view.direct*42.*disk;
}

// Keep advection bounded. Eddy phases, condensation and edge peel continue
// independently at three scales. The density and light cache move together.
fn advect(p:vec3f)->vec3f{
  let kind=cloud.kind;
  let flow=view.flow;
  let seconds=view.seconds;
  let h=coord(p).y;
  let t=seconds*.018;
  var q=p;
  // Sample backwards along a sheared streamline. Open decks can advect
  // indefinitely, isolated towers taper to zero displacement at the walls.
  let drift=select(sin(t)*.84,t*1.6,blanket());
  q.x-=flow.x*drift*(.1+h*h);
  var spin=flow.z*select(.23,.74,kind==6)*sin(t*.86)*(.4+.7*h);
  if(kind==6){spin+=.074*sin(.007*seconds+p.y*.25);}
  let xz=mat2x2f(cos(spin),-sin(spin),sin(spin),cos(spin))*q.xz;
  q=vec3f(xz.x,q.y,xz.y);
  let w=noise3(q*.126+seconds*vec3f(-.0011,-.00053,.00034));
  let billow=sin(t*1.27+.54*q.x+.75*q.z)-sin(.54*q.x+.75*q.z);
  var layer=1.;
  if(kind==3){layer=.33;}else if(kind==4){layer=-.52;}
  q.y-=layer*flow.y*(.22*sin(t*1.67)*(.5+w.r)+.142*billow)*smoothstep(.05,.52,h);
  q+=textureStrength()*(.174+.21*flow.z*sin(.68*t))*(w.rgb-.5);
  q.x+=.09*sin(.017*seconds+.8*p.y);
  if(blanket()){q.y+=.34*sin(q.x*.43+q.z*.13+seconds*.002);}
  let edge=abs(coord(p)-.5);
  let wall=select(max(max(edge.x,edge.y),edge.z),edge.y,blanket());
  return mix(q,p,smoothstep(.396,.499,wall));
}
fn boundary(position:vec3f,d:f32,fine:bool)->f32{
  var p=position;
  let scroll=view.seconds*vec3f(-.0031,-.0018,.00048);
  if(cloud.kind==2){
    p.y-=.24*sin(.75*p.x+.48*p.z+cloud.offset.z*4.)+.13*p.x-.019*p.x*p.x;
    p*=vec3f(.082,1.73,.62);
  }
  let a=noise3(p*1.48+scroll);
  let b=noise3(p*3.84+.047*(a.brg-.5)+scroll*1.72);
  var ripple=.207*cell(a)+.101*(a.r-.5)+.096*cell(b);
  if(fine){
    let c=noise3(p*9.5+.052*(b.rab-.5)+scroll*2.96);
    ripple+=.052*cell(c)+.029*(c.r-.5);
  }
  return d+cloud.erosion*ripple*textureStrength();
}

fn forwardPhase(mu:f32,g:f32)->f32{
  let d=1.+g*g-2.*g*mu;
  return (1.-g*g)/(d*sqrt(d));
}
fn scatter(p:vec3f,mu:f32,k:f32,phase:f32)->vec3f{
  let kind=cloud.kind;
  let uv=coord(p);
  let dir=cloud.sun/cloud.span;
  // Resolve the first two hundred metres at the actual erosion frequency.
  let nearP=p+.035*cloud.sun;
  var d=textureSampleLevel(field,volume,coord(nearP),0.).r-.5;
  if(view.quality>0&&abs(d)<.28){d=boundary(nearP,d,false);}
  let k1=mask(d);
  let k2=textureSampleLevel(field,volume,uv+.128*dir,0.).g;
  let cache=textureSampleLevel(lighting,volume,uv+.205*dir,0.);
  let tau=(.014*k+.063*k1+.128*k2)*cloud.extinction
          +(1./max(.022,cache.r)-1.)/.24;
  let h=sat((p.y+.22)/(cloud.origin.y*2.2));
  let aperture=textureSampleLevel(lighting,volume,uv,0.);
  let openSky=aperture.g;
  // Successive orders have shorter effective optical paths and broader lobes.
  let beam=phase*exp(-tau);
  let multiple=(.406+.103*mu)*exp(-.32*tau)+(.221+.02*mu)*exp(-.094*tau)+.068*exp(-.034*tau);
  // Irradiance from illuminated neighbours at two radii. The B channel
  // contains the product of occupied fraction and outgoing radiance.
  let local=textureSampleLevel(lighting,volume,uv,2.);
  let wide=textureSampleLevel(lighting,volume,uv+UP*.042,3.6);
  let indirect=local.b*.31+wide.b*.52;
  var fill=view.sky*(.038+.095*h+(.16+.34*h)*openSky)+view.bounce*(.245+.19*(1.-h));
  var baseLight=.24;
  if(kind==4){baseLight=1.06;}else if(kind==6){baseLight=.73;}
  fill+=aperture.a*baseLight*(view.bounce*.76+view.direct*.041+view.sky*.092);
  let reflected=view.direct*(multiple+indirect)+fill;
  // In frontal light, leave headroom for surface relief. Broadly occluded
  // pockets collect less diffuse light than the sun-facing ridges.
  let back=smoothstep(.03,.91,-mu);
  let relief=mix(.42,1.,openSky);
  let shoulder=mix(1.,.49*relief+.06,back);
  let hidden=view.diagnostic_==4&&fragCoord.x<view.resolution.x*view.reveal;
  return (view.direct*beam+view.scattering*reflected*select(1.,0.,hidden))*shoulder;
}

fn intersect(p:vec3f,rd:vec3f)->vec2f{
  let r=mix(vec3f(-1.),vec3f(1.),step(vec3f(0.),rd))/max(abs(rd),vec3f(1e-6));
  var box=cloud.span;
  if(blanket()){box=vec3f(140.,box.y,140.);}
  let a=(cloud.origin-.5*box-p)*r;
  let b=(cloud.origin+.5*box-p)*r;
  let lo=min(a,b);
  let hi=max(a,b);
  return vec2f(max(0.,max(lo.x,max(lo.y,lo.z))),min(hi.x,min(hi.y,hi.z)));
}

fn integrate(rd:vec3f,mu:f32,jitter:f32,background:vec3f,air:vec3f,transmittance:ptr<function,f32>)->vec3f{
  let eye=view.eye;
  var bounds=intersect(eye,rd);
  var limit=max(length(cloud.origin-eye)+.54*length(cloud.span),1.);
  if(blanket()){
    limit=42.;
    bounds.y=min(bounds.y,limit);
  }
  let phase=.22+.335*forwardPhase(mu,.64)+.043*forwardPhase(mu,.89)+.13*forwardPhase(mu,-.28);
  var T=1.;
  var sum=vec3f(0.);
  var t=bounds.x;
  var stepSize=.062;
  if(view.quality==2){stepSize=.023;}else if(view.quality==1){stepSize=.045;}
  var first=0.;
  // At the finest step the longest diagonal takes ~930 intervals.
  // Preserve coverage even for a ray starting inside the volume.
  for(var i=0;i<1024;i++){
    if(t>=bounds.y||T<.004){break;}
    var ds=stepSize*(.55+.45*smoothstep(0.,.72,t)+.04*t);
    if(blanket()){ds+=max(0.,t-6.)*.019;}
    let p=advect(eye+(t+jitter*ds)*rd);
    var d=textureSampleLevel(field,volume,coord(p),0.).r-.5;
    let skirt=.15*textureStrength()*min(1.48,cloud.erosion*.74);
    if(d< -skirt-.016){
      // After erosion and advection d is not a safe distance. Skipping
      // ahead can cross a thin wisp and shift every subsequent sample.
      t+=ds;
      continue;
    }
    if(d<.39){d=boundary(p,d,view.quality>0);}
    let k=mask(d);
    if(k>.0002){
      var light=scatter(p,mu,k,phase);
      // Resolve depth inside saturated fog with a short near-field fade.
      // It keeps eddies visible while flying a few metres from a dense lobe.
      var local=k;
      if(t<1.4){
        let eddy=noise3(p*.93-view.seconds*.001);
        let wet=smoothstep(.12,.84,.62*eddy.r+.38*eddy.b);
        let nearFade=smoothstep(.16,1.4,t);
        local*=mix(.024+.14*wet,1.,nearFade);
        light*=mix(.54+wet*.87,1.,nearFade);
      }
      let w=T*(1.-exp(-local*cloud.extinction*ds));
      first+=w*t;
      sum+=w*light;
      T-=w;
    }
    t+=ds;
  }
  T*=smoothstep(.004,.008,T);
  *transmittance=T;
  let travel=first+T*limit;
  var fog=1.-exp(-.0062*view.haze*travel);
  if(blanket()){fog=1.-(1.-fog)*(1.-smoothstep(7.,38.,travel));}
  var rad=mix(sum,air*(1.-T),fog)+T*background;
  // Sample actual sun visibility along the camera ray in unoccupied air.
  let len=min(23.,travel);
  if(len>0.&&view.rays>0.){
    var occluded=0.;
    var n=13;
    if(view.quality==2){n=28;}else if(view.quality==1){n=16;}
    for(var i=0;i<28;i++){
      if(i>=n){break;}
      let q=eye+len*((f32(i)+jitter)/f32(n))*rd;
      let interval=intersect(q,cloud.sun);
      if(interval.x>=interval.y){continue;}
      let uv=coord(advect(q+cloud.sun*interval.x));
      let visibility=textureSampleLevel(lighting,volume,uv,0.).r;
      occluded+=(1.-visibility*visibility)*exp(-.093*interval.x);
    }
    let path=occluded*len/f32(n);
    let strength=view.rays*view.haze*path;
    let forward=pow(max(0.,mu),8.);
    rad*=exp(-min(1.37,strength*(.079+forward*.103)*(.66+.34*T)));
    rad+=view.direct*view.rays*view.haze*(.0003+.0056*forward)
           *max(0.,len-path)*exp(-.086*path);
  }
  return rad;
}

fn labBackground()->vec3f{
  let xy=fragCoord/view.resolution;
  let p=(xy-.5)*vec2f(view.resolution.x/view.resolution.y,1.);
  let dots=1.-smoothstep(.4,1.24,length(fragCoord%28.-14.));
  let g=exp(-3.7*dot(p,p));
  return vec3f(.015,.026,.051)+vec3f(.031,.075,.104)*g+vec3f(.11,.15,.18)*dots*.70;
}

// SDF isopleths, clipped voxel sections and irradiance with light paths.
fn inspectVolume(rd:vec3f,jitter:f32)->vec3f{
  let eye=view.eye;
  let origin=cloud.origin;
  let span=cloud.span;
  let sun=cloud.sun;
  let cutPlane=view.cutPlane;
  var hit=intersect(eye,rd);
  var t=hit.x;
  var T=1.;
  var result=vec3f(0.);
  let cyan=vec3f(.16,.7,.99);
  let ivory=vec3f(.85,.99,1.);
  let gold=vec3f(1.,.42,.095);
  let plane=origin.z+(cutPlane-.5)*span.z;
  let crossing=select(-1.,(plane-eye.z)/rd.z,abs(rd.z)>.0001);
  let hitP=eye+rd*crossing;
  let cut=view.diagnostic_==2&&cutPlane>0.;
  if(cut&&rd.z>0.){t=max(t,crossing);}
  if(cut&&rd.z<0.){hit.y=min(hit.y,crossing);}
  let beamDir=normalize(cross(sun,vec3f(0.,0.,1.))+vec3f(1e-7));
  let q=dot(beamDir,eye-origin);
  let b=dot(beamDir,rd);
  for(var i=0;i<282;i++){
    if(t>=hit.y||T<.006||t>39.){break;}
    let v=eye+rd*t;
    if(view.diagnostic_==1){
      let d=coarse(v);
      if(d>-.002){
        let e=vec2f(.039,0.);
        let n=normalize(vec3f(coarse(v-e.xyy)-coarse(v+e.xyy),
                    coarse(v-e.yxy)-coarse(v+e.yxy),coarse(v-e.yyx)-coarse(v+e.yyx))+1e-6);
        let rim=pow(1.-abs(dot(rd,n)),2.);
        let width=max(.002,t/view.resolution.y)*1.16;
        let h=v.y+.03*v.z;
        let curve=abs(fract(h*12.+.5)-.5)/12.;
        let isoline=1.-smoothstep(width*.11,width*.88,curve);
        let major=1.-smoothstep(width*.18,width,abs(fract(3.*h+.5)-.5)/3.);
        let intensity=pow(max(0.,.5+.5*dot(n,normalize(vec3f(.33,.72,-.7)))),2.);
        let edge=exp(-abs(v.y-origin.y-(cutPlane-.5)*span.y)*10.);
        let tint=mix(cyan,ivory,intensity);
        let lit=tint*(.038+intensity*.21+rim*.44)
          +mix(tint,gold,edge)*(isoline*(.5+.37*intensity)+.46*major)+gold*edge*(.65+.3*rim);
        result=lit;T=0.;break;
      }
      t+=max(.003,-d*.65);
      continue;
    }
    let ds=.037+.002*t;
    let p=advect(v+jitter*ds*rd);
    let uv=coord(p);
    var d=textureSampleLevel(field,volume,uv,0.).r-.5;
    if(view.diagnostic_==2&&d< -.24){t+=max(ds,-d*.45);continue;}
    if(abs(d)<.35){d=boundary(p,d,true);}
    let k=mask(d);
    let cache=textureSampleLevel(lighting,volume,uv,0.);
    let depth=(1./max(.015,cache.r)-1.)/.24;
    let vis=exp(-.21*depth);
    var c:vec3f;
    var tau:f32;
    if(view.diagnostic_==2){
      let rim=smoothstep(0.,.32,d);
      c=mix(cyan*.45,ivory,rim)*(.67+.81*vis);
      c+=gold*.42*cache.b;
      tau=k*ds*1.35;
    }else{
      // A sheet of parallel test rays in the plane spanned by the sun
      // and its projected normal. Beam energy is the cached transmission.
      let orth=cross(beamDir,sun);
      let sheet=exp(-abs(dot(orth,v-origin))*6.);
      let axis=(q+b*t)*5.25;
      let lines=pow(.5+.5*cos(axis*6.283185),9.);
      let lengthwise=dot(sun,v-origin);
      let glint=pow(.5+.5*cos(lengthwise*4.4+view.seconds*2.2+floor(axis+.5)*17.),7.);
      let leak=exp(-depth);
      let beam=lines*sheet*(.52+1.26*glint)*leak;
      let density=k*8.5;
      let vapour=(.044+.07*sheet)*vis*(1.-k);
      tau=ds*(density+vapour);
      c=mix(vec3f(.05,.061,.14),cyan*.59,vis);
      c+=(ivory*.59+gold*.85)*leak*k;
      result+=T*ds*(gold+.28*ivory)*beam*3.14;
    }
    let a=T*(1.-exp(-tau));
    result+=a*c;T-=a;
    t+=ds;
  }
  var color=result+labBackground()*T;
  if(cut&&crossing>=0.){
    let uv=coord(hitP);
    let halfWidth=abs(uv.xy-.5);
    if(max(halfWidth.x,halfWidth.y)<.482){
      // The section is evaluated at the intersection, independent of step jitter.
      let pos=advect(hitP);
      var d=textureSampleLevel(field,volume,coord(pos),0.).r-.5;
      if(abs(d)<.38){d=boundary(pos,d,true);}
      let rho=mask(d);
      let levels=.5+.5*cos(99.*d);
      let iso=pow(levels,5.);
      let gr=abs(fract(hitP.xy*4.+.5)-.5);
      let grid=(1.-smoothstep(.015,.042,min(gr.x,gr.y)));
      let mark=step(.480,max(halfWidth.x,halfWidth.y));
      let scan=gold*(.11*grid+.015+mark*.52);
      let probe=mix(vec3f(.51,.062,.024),gold+.43*ivory,smoothstep(.02,.48,d));
      let weight=select(T,1.,rd.z>0.);
      color+=weight*scan;
      color=mix(color,probe+iso*.32*ivory+grid*.11,min(.98,weight*(.17+.82*rho)*smoothstep(-.028,.034,d)));
      color+=weight*exp(-abs(d)*72.)*vec3f(1.,.65,.27);
    }
  }
  return color;
}

// Compress the upper stops gently. Encode the history before quantization.
fn film(rgb:vec3f)->vec3f{
  let x=rgb*exp2(view.exposure);
  let v=x*(1.32*x+.159)/(x*(1.32*x+.95)+.224);
  return pow(max(v,vec3f(0.)),vec3f(.48));
}
@fragment fn main(@builtin(position) position:vec4f)->@location(0) vec4f{
  let resolution=view.resolution;
  fragCoord=vec2f(position.x,resolution.y-position.y);
  var uv=(2.*(fragCoord+view.subpixel)-resolution)/resolution.y;
  uv=mat2x2f(cos(view.roll),sin(view.roll),-sin(view.roll),cos(view.roll))*uv;
  let front=vec3f(sin(view.angles.x),0.,cos(view.angles.x));
  let right=vec3f(front.z,0.,-front.x);
  let up=UP*cos(view.angles.y)-front*sin(view.angles.y);
  let rd=normalize(front*cos(view.angles.y)+UP*sin(view.angles.y)+tan(view.fov*.5)*(uv.x*right+uv.y*up));
  let jitter=fract(52.982*fract(dot(fragCoord,vec2f(.06711056,.00583715)))+view.sequence);
  let mu=clamp(dot(rd,cloud.sun),-1.,1.);
  var air:vec3f;
  let bg=skyLight(rd,mu,&air);
  var transmittance=0.;
  var color:vec3f;
  let edgeX=fragCoord.x-resolution.x*view.reveal;
  if(view.diagnostic_>=5&&edgeX<0.){
    color=labBackground();
  }else if(view.diagnostic_>0&&view.diagnostic_<4&&edgeX<0.){
    color=inspectVolume(rd,jitter);
  }else{
    let rad=integrate(rd,mu,jitter,bg,air,&transmittance);
    let edge=fragCoord/resolution-.5;
    color=film(rad*(1.-.47*dot(edge,edge)));
  }
  if(view.diagnostic_>0&&view.reveal>0.&&view.reveal<1.&&abs(edgeX)<1.){color=vec3f(1.);}
  // The target is stored top-down, so the previous frame is read at the same texel.
  let old=textureSampleLevel(history,clamped,position.xy/resolution,0.);
  return mix(vec4f(color,transmittance),old,view.blend)+vec4f(vec3f((jitter-.5)/255.),0.);
}
