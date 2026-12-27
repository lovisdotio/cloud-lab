// A free camera around a cloud that keeps its shape. Finished pictures, called
// keyframes, are traced a slice at a time ahead of the camera. Every frame then
// moves the two nearest keyframes to where the camera really is.
import {direction, rad} from './library.mjs';

const wrap=x=>x-2*Math.PI*Math.round(x/(2*Math.PI));
export const flat=c=>[...c.position,c.yaw,c.pitch,c.fov,c.roll??0];
export const lift=a=>({position:a.slice(0,3),yaw:a[3],pitch:a[4],fov:a[5],roll:a[6]});

// Distance in km to the closest lobe. Inside the cloud everything is soft, so
// the nearest kilometre does not count.
export function nearest(lobes,p){
  let d=1e3;
  for(let i=0;i<lobes.length;i+=7){
    const x=(p[0]-lobes[i])/lobes[i+3],y=(p[1]-lobes[i+1])/lobes[i+4],z=(p[2]-lobes[i+2])/lobes[i+5];
    const k=Math.hypot(x,y,z);
    if(k<=1)return 1;
    d=Math.min(d,k*(k-1)/Math.hypot(x/lobes[i+3],y/lobes[i+4],z/lobes[i+5]));
  }
  return Math.max(1,d);
}
// How far the view moves between two cameras, in radians on screen. A shift
// shows other sides of the cloud. A turn only needs room beside the picture.
export function moved(a,b,near){
  // Moving straight ahead scales the picture and hardly uncovers anything.
  const d=[0,1,2].map(i=>a[i]-b[i]),f=direction(a[3],a[4]);
  const ahead=d[0]*f[0]+d[1]*f[1]+d[2]*f[2];
  const side=Math.sqrt(Math.max(0,d[0]*d[0]+d[1]*d[1]+d[2]*d[2]-ahead*ahead));
  return {
    shift:Math.hypot(side,.35*ahead)/near+Math.abs(Math.log(Math.tan(a[5]*rad*.5)/Math.tan(b[5]*rad*.5))),
    turn:Math.max(Math.abs(wrap(a[3]-b[3]))*Math.cos(a[4]),Math.abs(a[4]-b[4]),.5*Math.abs(wrap(a[6]-b[6])))
  };
}
// Keyframes lie at most SPAN apart. One can be reused up to REACH and ROOM away.
const SPAN=.025,REACH=.02,ROOM=.035,PASSES=16;

// Decides which keyframes to show and what to trace next. No WebGL in here.
export function createPilot(){
  let g=null;
  function start(now,time,pace,cut){
    g={last:now,time,step:0,n:1,done:0,still:0,...pace,
      pair:[0,0],at:[now,now],next:null};
    return {whole:true,cut};
  }
  // A mouse moves in fits and frames come at uneven times. Predict from the
  // recent average speed, per second and not per frame.
  function measure(now,time,near){
    const dt=time-g.time>1e-6?Math.min(.25,time-g.time):g.beat,beat=g.beat+.1*(dt-g.beat);
    const speed=now.map((x,i)=>{
      const d=(i===3||i===6?wrap(x-g.last[i]):x-g.last[i])/dt;
      return g.still>8?d:g.speed[i]+.35*(d-g.speed[i]);
    });
    const miss=moved(now,now.map((x,i)=>g.last[i]+g.speed[i]*dt),near);
    return {speed,beat,off:{shift:Math.max(miss.shift,.9*g.off.shift),turn:Math.max(miss.turn,.9*g.off.turn)}};
  }
  // One displayed frame. Returns null when the picture on screen is finished.
  // busy: the picture still improves, so a resting camera has to wait.
  function step(now,time,near,{every=16,busy=false}={}){
    const same=!!g&&now.every((x,i)=>x===g.last[i]);
    if(same&&g.done>1&&!busy){g.idle=true;g.time=time;return null;}
    if(g?.idle){
      Object.assign(g,{idle:false,done:0,step:g.n-1,pair:[g.pair[1],g.pair[1]],at:[g.at[1],g.at[1]]});
      g.next={n:1,rest:false,out:g.pair[1],view:g.at[1]};
    }
    let first={whole:false,cut:false};
    if(!g)first=start(now,time,{speed:now.map(()=>0),beat:1/60,off:{shift:0,turn:0}},true);
    else{
      // Judge by the pair this frame will show, which can include a keyframe
      // that was finished just now. Past its reach, trace this frame whole.
      const shown=g.next&&g.step+1>=g.n?[g.at[1],g.next.view]:g.at;
      const seen=shown.map(v=>moved(now,v,near));
      const pace=measure(now,time,near);
      if(seen.every(m=>m.shift>REACH||m.turn>ROOM))
        // After a jump to another view the past has nothing to add.
        first=start(now,time,pace,seen.every(m=>m.shift>.5||m.turn>.5));
      else{
        Object.assign(g,pace);
        g.still=same?g.still+1:0;
        g.step++;
        if(g.next?.rest&&!same){
          // The finished still takes a while. Drop it when the camera leaves.
          g.pair=[g.pair[1],g.pair[1]];g.at=[g.at[1],g.at[1]];g.step=0;g.n=1;g.done=0;
        }else if(g.step>=g.n){
          g.step=0;g.n=g.next.n;
          g.pair=[g.pair[1],g.next.out];g.at=[g.at[1],g.next.view];
          g.done=g.next.rest?g.done+1:0;
        }
      }
    }
    if(g.step===0){
      // Due when the pair now on screen has been shown. A faster view change
      // needs keyframes closer together.
      const rate=g.speed.map(x=>x*g.beat),pace=moved(now.map((x,i)=>x+rate[i]),now,near);
      const most=near<2?Math.min(8,every):every;
      const n=Math.max(1,Math.min(most,2*g.n,Math.floor(Math.min(SPAN/(pace.shift+1e-9),ROOM/(pace.turn+1e-9)))));
      // Aim as far ahead as recent predictions held. A steady path allows the
      // full distance, an unsteady hand only a little.
      const ahead=Math.min(g.n+n,.7*REACH/(g.off.shift+1e-9),.7*ROOM/(g.off.turn+1e-9),.3/(pace.shift+1e-9));
      // A camera that has rested for a while earns a finished still. A mouse
      // often skips a frame, which is no rest.
      const rest=!busy&&g.still>=15&&g.n>=Math.min(8,every);
      g.next={n:rest?16:n,rest,view:rest?now:now.map((x,i)=>x+ahead*rate[i]),out:1-g.pair[1]};
    }
    g.last=now;g.time=time;
    const show={pair:g.pair,at:g.at,mixing:g.step/g.n};
    // One trace a frame is enough: after a whole one the keyframe can wait.
    if(first.whole){g.step=-1;return {...first,...show,work:null};}
    const k=(g.next.rest?PASSES:1)/g.n;
    return {...first,...show,work:{view:g.next.view,out:g.next.out,rest:g.next.rest,
      passes:g.next.rest?PASSES:1,from:g.step*k,to:(g.step+1)*k}};
  }
  return {step,reset(){g=null;}};
}

// Shows the cloud between two finished keyframes. Each pixel looks up where its
// cloud was when a keyframe was traced, so only the lookup runs every frame.
export const glideShader=`
uniform sampler2D keyA,keyB;
uniform vec2 resolution,angles,anglesA,anglesB,aspect;
uniform vec3 eye,eyeA,eyeB;
uniform float nearby,fov,fovA,fovB,roll,rollA,rollB,mixing;
const float WALK=12.;
out vec4 frag;
mat3 basis(vec2 a){
  vec3 front=vec3(sin(a.x),0.,cos(a.x));
  return mat3(vec3(front.z,0.,-front.x),UP*cos(a.y)-front*sin(a.y),front*cos(a.y)+UP*sin(a.y));
}
mat2 turn(float r){return mat2(cos(r),sin(r),-sin(r),cos(r));}
vec2 locate(vec3 delta,mat3 view,float plane,float r){
  vec3 v=delta*view;
  if(v.z<=1e-4)return vec2(-9.);
  return .5+.5*(v.xy/(v.z*plane)*turn(r))/aspect;
}
float depthAt(sampler2D key,vec2 uv){
  ivec2 size=textureSize(key,0);
  return texelFetch(key,clamp(ivec2(uv*vec2(size)),ivec2(0),size-1),0).a;
}
vec3 sharp(sampler2D key,vec2 uv){
  vec2 size=vec2(textureSize(key,0)),position=uv*size;
  vec2 centre=floor(position-.5)+.5,f=position-centre;
  vec2 w0=f*(-.5+f*(1.-.5*f)),w1=1.+f*f*(-2.5+1.5*f);
  vec2 w2=f*(.5+f*(2.-1.5*f)),w3=f*f*(-.5+.5*f),w12=w1+w2;
  vec2 a=(centre-1.)/size,b=(centre+w2/w12)/size,c=(centre+2.)/size;
  // Five taps. The corners hold next to nothing.
  vec4 s=vec4(textureLod(key,b,0.).rgb,1.)*w12.x*w12.y
    +vec4(textureLod(key,vec2(b.x,a.y),0.).rgb,1.)*w12.x*w0.y
    +vec4(textureLod(key,vec2(b.x,c.y),0.).rgb,1.)*w12.x*w3.y
    +vec4(textureLod(key,vec2(a.x,b.y),0.).rgb,1.)*w0.x*w12.y
    +vec4(textureLod(key,vec2(c.x,b.y),0.).rgb,1.)*w3.x*w12.y;
  return max(s.rgb/s.a,0.);
}
vec4 follow(sampler2D key,vec3 ray,vec3 from,vec2 a,float f,float r,out float miss){
  mat3 view=basis(a);
  float plane=tan(f*.5);
  vec2 uv=locate(ray,view,plane,r),best=uv;
  float code=depthAt(key,uv),t=1e3;
  // Find where this ray meets the surface that the keyframe saw. At an edge the
  // search can jump between near and far, so keep the closest match.
  miss=code>.9?0.:9.;
  if(code<=.9)t=max(.02,depthOf(code)-dot(eye-from,ray));
  // Near cloud can have moved in front of what was here. Everything this ray may
  // meet lies on one line in the keyframe. Walk it from the nearest point and
  // stop where the ray first passes through a surface.
  float hidden=0.;
  {
    vec2 size=vec2(textureSize(key,0)),close=locate(eye+ray*nearby-from,view,plane,r);
    float reach=length((close-uv)*size);
    if(close.x<-8.)reach=1e3;
    if(reach>1.5){
      float count=clamp(ceil(reach*.4),3.,WALK),last=nearby,before=1.;
      for(float i=0.;i<count;i++){
        float s=nearby/(1.-(i+.5)/count);
        vec3 p=eye+ray*s-from;
        vec2 q=locate(p,view,plane,r);
        if(any(lessThan(q,vec2(0.)))||any(greaterThan(q,vec2(1.)))){last=s;before=1.;continue;}
        float c=depthAt(key,q),gap=(c>.9?90.:depthOf(c))-length(p);
        if(gap<0.&&before>=0.){
          // A sudden drop is the back of something nearer, not its surface.
          if(before-gap<4.*(s-last)+.05*s){t=mix(last,s,clamp(before/(before-gap),0.,1.));miss=9.;hidden=0.;break;}
          hidden=.15;
        }
        before=gap;last=s;
      }
    }
  }
  for(int i=0;i<3&&miss>.0005;i++){
    vec3 p=eye+ray*t-from;
    uv=locate(p,view,plane,r);
    code=depthAt(key,uv);
    float far=code>.9?90.:depthOf(code),gap=far-length(p),off=abs(gap)/max(.2,length(p));
    if(off<miss){miss=off;best=uv;}
    t=max(.02,t+(i>1?.6:1.)*min(gap,2.));
  }
  miss+=hidden;
  uv=best;
  vec2 out_=max(-uv,uv-1.);
  miss=min(1.,miss*6.)+100.*max(0.,max(out_.x,out_.y));
  return vec4(sharp(key,clamp(uv,0.,1.)),code);
}
void main(){
  vec2 uv=turn(roll)*((2.*gl_FragCoord.xy-resolution)/resolution.y);
  vec3 ray=normalize(basis(angles)*vec3(tan(fov*.5)*uv,1.));
  float missA,missB;
  vec4 a=follow(keyA,ray,eyeA,anglesA,fovA,rollA,missA);
  vec4 b=follow(keyB,ray,eyeB,anglesB,fovB,rollB,missB);
  float wa=(1.-mixing)/(1.+8.*missA)+1e-5,wb=mixing/(1.+8.*missB)+1e-5;
  float grain=fract(52.982*fract(dot(gl_FragCoord.yx,vec2(.06711056,.00583715))))-.5;
  frag=vec4((a.rgb*wa+b.rgb*wb)/(wa+wb)+grain*.009,1.);
}`;
