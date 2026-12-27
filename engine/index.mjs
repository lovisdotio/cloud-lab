import {clouds, lighting, scene, direction, frame, rad} from './library.mjs';
import {makeSamples,makeProbe} from './samples.mjs';
import {buildForm,grid} from './forms.mjs';
import {glideShader,createPilot,nearest,flat,lift} from './glide.mjs';
export {clouds, lighting, scene, frame, direction, orbit, defaults} from './library.mjs';
const header='#version 300 es\n';
const vertex=header+`
void main(){
  gl_Position=vec4(gl_VertexID==1 ? 3. : -1.,gl_VertexID==2 ? 3. : -1.,0.,1.);
}`;
const finish=`
precision highp float;
uniform highp sampler2D imageTex,countTex;
uniform vec2 resolution;
uniform float filtering,limit;
uniform vec2 emitter;
uniform vec3 shaft;
#ifdef KEY
uniform highp sampler2D depthTex;
uniform float over;
uniform vec2 tracedSize;
#endif
out vec4 frag;
vec3 denoise(vec2 uv,vec3 center){
  // Range-weighted neighbours reduce the dither during single-sample motion.
  vec3 sum=center;
  float total=1.;
  for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++){
    if(x==0&&y==0)continue;
    vec3 next=textureLod(imageTex,uv+vec2(x,y)/resolution,0.).rgb;
    vec3 delta=next-center;
    float w=1./(1.+dot(delta,delta)*17.);
    sum+=w*next;
    total+=w;
  }
  return sum/total;
}
// Supplement the 3D haze integral with higher-frequency shafts at openings.
// Use actual camera transmittance, never the brightness of a sunlit surface.
vec3 lightShafts(vec2 uv,float noise){
  vec2 ray=emitter-uv;
  float r=length(ray*vec2(resolution.x/resolution.y,1.));
#ifdef KEY
  r*=over;
#endif
  if(shaft.r<=.0||r>.96)return vec3(0.);
  float stop=min(.99,.41/max(r,.001));
  float flux=0.;
  float lod=clamp(log2(resolution.y*.0018),.0,3.);
  for(int i=0;i<22;i++){
    float t=(float(i)+noise)/22.;
    vec2 p=uv+ray*(t*stop);
    float aperture=textureLod(imageTex,p,lod).a;
    float base=textureLod(imageTex,p,lod+4.).a;
    flux+=max(0.,aperture-.83*base)*(.4+t);
  }
  return shaft*(flux/22.)*exp(-4.6*r)*(1.-smoothstep(.68,.96,r));
}
void main(){
  vec2 uv=gl_FragCoord.xy/resolution;
  vec3 image=min(textureLod(imageTex,uv,0.).rgb,1.);
  vec3 soft=textureLod(imageTex,uv,1.35).rgb;
  vec3 bloom=textureLod(imageTex,uv,3.).rgb*.64+textureLod(imageTex,uv,5.).rgb*.36;
  float grain=fract(52.982*fract(dot(gl_FragCoord.yx,vec2(.06711056,.00583715))))-.5;
  vec3 glow=max(bloom-.57,0.)*.21;
  // Sharpening amplifies dither. Filter young pixels and sharpen settled ones.
  float age=texelFetch(countTex,ivec2(gl_FragCoord.xy),0).r*COUNT-1.;
  float soften=filtering*(1.-clamp(min(age,limit)/4.,0.,1.));
  if(soften>0.)image=mix(image,denoise(uv,image),soften);
  vec3 beams=lightShafts(uv,grain+.5);
  vec3 done=image+.33*(1.-soften)*(image-soft)+(glow+beams)*(1.-image);
#ifdef KEY
  ivec2 size=textureSize(depthTex,0),at=ivec2(uv*vec2(resolution));
  ivec2 cell=ivec2(uv*tracedSize);
  float near=1.;
  for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++)
    near=min(near,texelFetch(depthTex,clamp(cell+ivec2(x,y),ivec2(0),ivec2(tracedSize)-1),0).r);
  frag=vec4(done,near);
#else
  frag=vec4(done+grain*.009,1.);
#endif
}`;
async function source(name){
  const response=await fetch(new URL(name,import.meta.url));
  if(!response.ok)throw Error('Cloud Lab could not load '+name);
  return name.endsWith('.dat')?new Uint8Array(await response.arrayBuffer()):response.text();
}
const shapeSize=[160,112,160],lightSize=[96,72,96];
// How far shear and rotation have moved the volume, counted in quarter cells of
// the light cache at its widest point. Follows shearAt and spinAt in
// volume.glsl. Live frames bake light again only when a count changes.
function turned(kind,span,seconds,[shear,,swirl]){
  const t=seconds*.018,cell=span[0]/lightSize[0]/4,angle=cell/Math.hypot(span[0]/2,span[2]/2);
  const drift=kind===5||kind===7?t*1.6:Math.sin(t)*.84;
  const spin=1.1*swirl*(kind===6?.74:.23)*Math.sin(t*.86);
  const sway=kind===6?.074*.007*seconds:0;
  return [shear*drift*1.1/cell,spin/angle,sway/angle].map(Math.round).join()+'|'+[shear,swirl];
}

// The renderer owns its WebGL2 context. No DOM, input events or animation loop.
export async function createCloudRenderer(canvas){
  const gl=canvas.getContext('webgl2',{alpha:false,depth:false,antialias:false,
    preserveDrawingBuffer:true,powerPreference:'high-performance'});
  if(!gl)throw Error('Cloud Lab needs WebGL 2. Enable graphics acceleration and reload.');
  const [shared,bake,trace,resolve,cells,lightCode]=await Promise.all(['volume.glsl','bake.glsl','trace.glsl','resolve.glsl','cells.dat','light.glsl'].map(source));
  // Eight bits round away the small corrections of a long accumulation.
  const deep=gl.getExtension('EXT_color_buffer_float')||gl.getExtension('EXT_color_buffer_half_float');
  const history16=deep?[gl.RGBA16F,gl.HALF_FLOAT]:[gl.RGBA8,gl.UNSIGNED_BYTE];
  // Sample counts need more than eight bits in a long still.
  const pair16=deep?[gl.RG16F,gl.HALF_FLOAT]:[gl.RG8,gl.UNSIGNED_BYTE];
  const counted='#define COUNT '+(deep?'1.\n#define DEEP':'255.')+'\n';
  const resources=[];
  function make(type){
    const id=gl['create'+type]();
    resources.push(()=>gl['delete'+type](id));
    return id;
  }
  function program(fragment,name,vert=vertex){
    const prog=make('Program');
    for(const [type,src] of [[gl.VERTEX_SHADER,vert],[gl.FRAGMENT_SHADER,fragment]]){
      const sh=gl.createShader(type);
      gl.shaderSource(sh,src);
      gl.compileShader(sh);
      if(!gl.getShaderParameter(sh,gl.COMPILE_STATUS))throw Error(name+' shader '+gl.getShaderInfoLog(sh));
      gl.attachShader(prog,sh);
      gl.deleteShader(sh);
    }
    gl.linkProgram(prog);
    if(!gl.getProgramParameter(prog,gl.LINK_STATUS))throw Error(name+' '+gl.getProgramInfoLog(prog));
    const uniforms={};
    for(let i=0;i<gl.getProgramParameter(prog,gl.ACTIVE_UNIFORMS);++i){
      const {name,type}=gl.getActiveUniform(prog,i);
      const location=gl.getUniformLocation(prog,name);
      uniforms[name]=[location,type];
    }
    return (values)=>{
      gl.useProgram(prog);
      for(const [key,[loc,type]] of Object.entries(uniforms)){
        const value=values[key];
        if(value===undefined)throw Error('Missing uniform '+key);
        if(type===gl.FLOAT)gl.uniform1f(loc,value);
        else if(type===gl.FLOAT_VEC3)gl.uniform3fv(loc,value);
        else if(type===gl.FLOAT_VEC2)gl.uniform2fv(loc,value);
        else gl.uniform1i(loc,value);
      }
    };
  }
  const prepare=program(header+'#define BUILD_FIELD\n'+shared+bake,'Structure');
  const illuminate=program(header+shared+bake,'Sunlight');
  const integrate=program(header+shared+trace,'Cloud');
  // Clouds that keep their shape. Compiled and filled when first asked for.
  let kit,solid,soft,dense,farther,pool,relight,rounds=0,turn=0;
  let solidKey='',noStore=false,noLight=false;
  const frozenTools=()=>kit??={
    integrate:program(header+'#define FROZEN\n'+shared+lightCode+trace,'Stored cloud'),
    solid:program(header+'#define SOLID\n'+shared+trace,'Shape'),
    soft:program(header+'#define SOLID\n#define SOFT\n'+shared+trace,'Soft light'),
    dense:program(header+'#define SOLID\n#define DENSE\n'+shared+trace,'Density'),
    far:program(header+'#define FAR\n'+shared+lightCode,'Sun depth'),
    gather:program(header+'#define GATHER\n#define STEPS 300\n#define HITS 24\n'+shared+lightCode,'Light paths'),
    finishKey:program(header+counted+'#define KEY\n'+finish,'Keyframe'),
    show:program(header+shared+glideShader,'Glide')
  };
  const scout=program(header+'#define SCOUT\n'+shared+trace,'Scout');
  const accumulateFrame=program(header+counted+shared+resolve,'History');
  const finishFrame=program(header+counted+finish,'Lens');

  const V=gl.TEXTURE_3D,T=gl.TEXTURE_2D,F=gl.FRAMEBUFFER;
  function bind(unit,target,texture){
    gl.activeTexture(gl.TEXTURE0+unit);
    gl.bindTexture(target,texture);
  }
  function texture(unit,target,mips,repeat=false){
    const id=make('Texture');
    bind(unit,target,id);
    gl.texParameteri(target,gl.TEXTURE_MIN_FILTER,mips?gl.LINEAR_MIPMAP_LINEAR:gl.LINEAR);
    gl.texParameteri(target,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
    if(!repeat)for(const dim of [gl.TEXTURE_WRAP_S,gl.TEXTURE_WRAP_T,gl.TEXTURE_WRAP_R])
      gl.texParameteri(target,dim,gl.CLAMP_TO_EDGE);
    return id;
  }
  texture(0,V,true,true);
  gl.texImage3D(V,0,gl.RGBA8,96,96,96,0,gl.RGBA,gl.UNSIGNED_BYTE,cells);
  gl.generateMipmap(V);
  texture(1,V,false);
  gl.texStorage3D(V,1,gl.R8,...grid);
  function volume(unit,size,format){
    const tex=texture(unit,V,true);
    gl.texStorage3D(V,1+Math.floor(Math.log2(Math.max(...size))),format,...size);
    return {tex,size};
  }
  const field=volume(2,shapeSize,gl.RG8), light=volume(3,lightSize,gl.RGBA8);
  const layers=make('Framebuffer');
  const attachments=[0,1,2,3].map(i=>gl.COLOR_ATTACHMENT0+i);
  // Two histories, then the frame being traced. Each pairs colour with one
  // more value, the sample count of a history or the depth of a frame.
  const targets=[true,true,false].map(mips=>{
    const fb=make('Framebuffer'),tex=texture(4,T,mips),extra=texture(4,T,false);
    gl.bindFramebuffer(F,fb);
    gl.framebufferTexture2D(F,gl.COLOR_ATTACHMENT0,T,tex,0);
    gl.framebufferTexture2D(F,gl.COLOR_ATTACHMENT1,T,extra,0);
    gl.drawBuffers(attachments.slice(0,2));
    return {fb,tex,extra,mips};
  });
  const traced=targets[2];
  // Distances need a float target. Without one every ray walks its own way.
  const block=8,scouts=deep?{fb:make('Framebuffer'),tex:texture(8,T,false),size:''}:null;
  gl.bindFramebuffer(F,null);
  gl.disable(gl.DITHER);
  const triangle=()=>gl.drawArrays(gl.TRIANGLES,0,3);
  function bakeVolume({tex,size},unit,use,params){
    bind(unit,V,tex);
    gl.bindFramebuffer(F,layers);
    gl.drawBuffers(attachments);
    gl.viewport(0,0,size[0],size[1]);
    const values={...params,texel:size.map(x=>1/x)};
    for(let z=0;z<size[2];z+=4){
      for(let a=0;a<4;a++)gl.framebufferTextureLayer(F,attachments[a],tex,0,z+a);
      if(z===0&&gl.checkFramebufferStatus(F)!==gl.FRAMEBUFFER_COMPLETE)
        throw Error('Cannot render volume slices on this WebGL device.');
      values.slice=z;
      use(values);
      triangle();
    }
    gl.bindFramebuffer(F,null);
    gl.activeTexture(gl.TEXTURE0+unit);
    gl.generateMipmap(V);
  }

  // Large volumes come and go with the cloud. A failed one throws.
  function storage(unit,size,format){
    while(gl.getError());
    const v=volume(unit,size,format);
    v.release=resources.at(-1);
    if(gl.getError()){discard(v);throw Error('Not enough graphics memory to store this cloud.');}
    return v;
  }
  function discard(...volumes){
    for(const v of volumes)if(v){v.release();resources.splice(resources.indexOf(v.release),1);}
  }
  function blankVolume({tex,size}){
    gl.bindFramebuffer(F,layers);
    gl.drawBuffers(attachments);
    gl.clearColor(0,0,0,0);
    for(let z=0;z<size[2];z+=4){
      for(let a=0;a<4;a++)gl.framebufferTextureLayer(F,attachments[a],tex,0,z+a);
      gl.clear(gl.COLOR_BUFFER_BIT);
    }
    gl.bindFramebuffer(F,null);
  }
  // Random paths from every cell of the light, and how many a frame may add.
  const ROUNDS=256,FIRST=48,EACH=4;
  // The finished light needs neither the densities nor the older half of the pool.
  function releaseDraft(){
    discard(dense,farther,...pool[1-turn]);
    pool=[pool[turn]];turn=0;dense=farther=null;
  }
  // One more path from every cell. Early rounds settle quickly, later ones average.
  function simulate(common){
    const from=pool[turn],to=pool[1-turn],size=from[0].size;
    bind(11,V,solid.tex);
    bind(12,V,from[2].tex);
    bind(13,V,dense.tex);
    bind(14,V,from[0].tex);
    bind(15,V,from[1].tex);
    gl.bindFramebuffer(F,layers);
    gl.framebufferTexture2D(F,attachments[3],T,null,0);
    gl.drawBuffers(attachments.slice(0,3));
    gl.viewport(0,0,size[0],size[1]);
    const values={...common,texel:size.map(x=>1/x),dense:13,solid:11,suns:14,skies:15,slopes:12,round_:rounds,
      blend:rounds<16?Math.max(.2,1/(rounds+1)):1/(rounds-11)};
    for(let z=0;z<size[2];z++){
      for(let a=0;a<3;a++)gl.framebufferTextureLayer(F,attachments[a],to[a].tex,0,z);
      values.slice=z;
      kit.gather(values);
      triangle();
    }
    gl.bindFramebuffer(F,null);
    turn=1-turn;
    rounds++;
    if(rounds>=ROUNDS)releaseDraft();
  }
  const refining=()=>!!pool&&rounds<ROUNDS;
  // Bake the eroded shape, its shadows and the start of its light.
  function store(span,common,sunny,shot,simulated){
    frozenTools();
    const limit=gl.getParameter(gl.MAX_3D_TEXTURE_SIZE);
    const cells=(edge,count)=>{
      const cell=Math.max(edge,Math.cbrt(span[0]*span[1]*span[2]/count));
      return span.map(x=>Math.min(limit&~3,Math.ceil(x/cell/4)*4));
    };
    // Four bytes a sample: stay near half a gigabyte whatever the cloud covers.
    const size=cells(.02,128e6);
    if(solid?.size.join()!==size.join()){
      discard(solid);solid=null;
      solid=storage(11,size,gl.RG16F);
      soft??=storage(12,[128,96,128],gl.RGBA16F);
    }
    const values={...(simulated?sunny:common),...shot,sharpened:simulated?1:0,dense:13,farther:14};
    discard(dense,farther,...pool?.flat()??[]);
    dense=farther=pool=null;
    if(simulated)try{
      const lit=cells(.08,2e6),fresh=[];
      dense=storage(13,size,gl.R8);
      farther=storage(14,lit,gl.R16F);
      pool=[fresh.slice(),fresh.slice()];
      for(const half of pool)for(let i=0;i<3;i++)half.push(storage(15,lit,gl.RGBA16F));
      bakeVolume(dense,13,kit.dense,values);
      bakeVolume(farther,14,kit.far,values);
      pool.flat().forEach(blankVolume);
      rounds=turn=0;
      relight=sunny;
    }catch(error){
      // Too little memory. The cloud keeps the estimated light.
      gl.bindFramebuffer(F,null);
      discard(dense,farther,...pool?.flat()??[]);
      dense=farther=pool=null;
      noLight=true;
      return store(span,common,sunny,shot,false);
    }
    bakeVolume(solid,11,kit.solid,values);
    bakeVolume(soft,12,kit.soft,{...values,...common});
  }
  let lobes,measureState,points;
  let formKey='',fieldKey='',lightKey='',previous='',offset,sequence=0,size='',last;
  function render(options={},camera,time=0,{quality=1,accumulate=true,history=.88,scale,job}={}){
    const s=scene(options);
    // A stored cloud keeps its shape, so the wind has nothing to move.
    if(s.stored)s.wind=0;
    const {cloud,seed,erosion,density,elevation,bearing,wind,scattering,rays,haze,exposure}=s;
    const {span,center,extinction,kind}=clouds[cloud];
    const lamp=lighting[s.lighting];
    const w=job?job.w:canvas.width,h=job?job.h:canvas.height;
    const {position,yaw,pitch,fov,roll=0}=camera??frame(cloud,w/h);
    const formID=[cloud,seed].join();
    if(formID!==formKey){
      const form=buildForm(cloud,seed);
      offset=form.offset;
      lobes=form.lobes;
      gl.activeTexture(gl.TEXTURE1);
      gl.texSubImage3D(V,0,0,0,0,...grid,gl.RED,gl.UNSIGNED_BYTE,form.data);
      formKey=formID;
    }
    const sun=direction(bearing*rad,elevation*rad);
    const seconds=time*wind,flow=[s.shear,s.lift,s.swirl];
    const common={seconds,flow,span,kind,origin:[0,center,0],offset,sun,extinction:extinction*density,
      erosion,cells:0,form:1,field:2,lighting:3,history:4};
    const fieldID=[formID,erosion].join();
    if(fieldID!==fieldKey){
      for(const unit of [1,2,3]){
        gl.activeTexture(gl.TEXTURE0+unit);
        const wrap=(kind===5||kind===7)?gl.REPEAT:gl.CLAMP_TO_EDGE;
        gl.texParameteri(V,gl.TEXTURE_WRAP_S,wrap);
        gl.texParameteri(V,gl.TEXTURE_WRAP_R,wrap);
      }
      bakeVolume(field,2,prepare,common);
      fieldKey=fieldID;
    }
    const lightID=[fieldKey,elevation,bearing,density].join();
    // Turning or shearing the volume moves it under the sun. Keep this out of
    // lightID, which also decides when the temporal history restarts.
    // A still gets light for its exact moment.
    const turns=kind===6||s.shear||s.swirl;
    const turning=!turns?'':quality<2&&s.wind?turned(kind,span,seconds,flow):[seconds,flow].join();
    const bakeID=lightID+'|'+turning;
    if(lightKey!==bakeID){
      bakeVolume(light,3,illuminate,common);
      lightKey=bakeID;
    }
    const deck=kind===5||kind===7;
    let frozen=s.stored&&!noStore&&!s.pass&&!deck;
    const thick=clouds[cloud].droplets??1,sunny={...common,extinction:common.extinction*thick};
    let simulated=frozen&&s.simulate&&deep&&!noLight&&!!clouds[cloud].droplets;
    const solidID=[bakeID,simulated].join('|');
    if(frozen&&solidKey!==solidID){
      try{
        store(span,common,sunny,{...lamp,resolution:[1,1],angles:[0,0],subpixel:[0,0],eye:[0,0,0],detail:h,fov:1,
          scattering,rays,haze,exposure,sequence:0,quality:2,diagnostic:0,reveal:0,cutPlane:0,roll:0,ahead:8,margin:1},simulated);
        simulated&&=!noLight;
        solidKey=[bakeID,simulated].join('|');
      }catch(error){
        // Without the memory for it, the cloud is computed as it always was.
        gl.bindFramebuffer(F,null);
        discard(solid,soft);
        solid=soft=null;
        noStore=true;
        frozen=simulated=false;
      }
    }
    if(simulated){
      // A still waits for all of the light. Live frames start with a rough
      // version and refine it a little every frame, for about a second.
      const goal=job?FIRST:quality===2?ROUNDS:Math.max(FIRST,rounds+EACH);
      if(!job||job.from===0)while(rounds<Math.min(goal,ROUNDS))simulate(sunny);
      bind(13,V,pool[turn][0].tex);
      bind(14,V,pool[turn][1].tex);
      bind(15,V,pool[turn][2].tex);
    }
    if(frozen){
      bind(11,V,solid.tex);
      bind(12,V,soft.tex);
    }
    const res=[w,h].join();
    if(res!==size){
      for(const {tex,extra,mips} of targets){
        bind(4,T,extra);
        gl.texImage2D(T,0,pair16[0],w,h,0,gl.RG,pair16[1],null);
        bind(4,T,tex);
        gl.texImage2D(T,0,history16[0],w,h,0,gl.RGBA,history16[1],null);
        if(mips)gl.generateMipmap(T);
      }
      size=res;
    }
    // The camera is followed from frame to frame. A change of appearance is not,
    // and the inspection views have no cloud depth to follow.
    const view={eye:position,angles:[yaw,pitch],fov:fov*rad,roll};
    const viewID=[position,yaw,pitch,fov,roll].join();
    const id=[lightID,s.lighting,s.pass?viewID:'',scattering,rays,haze,exposure,s.shear,s.lift,s.swirl,s.pass,s.reveal,s.slice,s.assembly,res,quality,frozen,simulated,s.relief].join();
    if(id!==previous||!accumulate||s.pass>=5)sequence=0;
    previous=id;
    // Trace fewer pixels and let the history rebuild the rest. That takes a
    // float history, and the inspection views have nothing to rebuild from.
    // Unless told otherwise, start a new history from a complete frame.
    const wanted=scale??(quality<2&&sequence?.67:1);
    const part=deep&&!s.pass?Math.min(1,Math.max(.25,wanted)):1;
    const small=[w,h].map(x=>Math.max(1,Math.round(x*part)));
    const write=targets[sequence%2],read=targets[1-sequence%2];
    const phase=(sequence*.61803398875)%1;
    const subpixel=[(sequence*.754877666+.5)%1-.5,(sequence*.56984029+.5)%1-.5];
    const shot={...lamp,...common,detail:h,...view,sequence:phase,quality,diagnostic:s.pass,reveal:s.reveal,cutPlane:s.slice,
      scattering,rays,haze:haze*lamp.mist,exposure};
    // Rays skim along a deck in long steps, where a block can miss thin cloud
    // and has little clear air to save.
    const scouted=scouts&&!s.pass&&!deck?1:0;
    if(scouted&&(!job||job.from===0)){
      const tiles=small.map(x=>Math.ceil(x/block));
      bind(8,T,scouts.tex);
      if(scouts.size!==tiles.join()){
        gl.texImage2D(T,0,gl.R16F,...tiles,0,gl.RED,gl.HALF_FLOAT,null);
        gl.texParameteri(T,gl.TEXTURE_MIN_FILTER,gl.NEAREST);
        gl.texParameteri(T,gl.TEXTURE_MAG_FILTER,gl.NEAREST);
        gl.bindFramebuffer(F,scouts.fb);
        gl.framebufferTexture2D(F,gl.COLOR_ATTACHMENT0,T,scouts.tex,0);
        scouts.size=tiles.join();
      }
      bind(8,T,null);
      gl.bindFramebuffer(F,scouts.fb);
      gl.viewport(0,0,...tiles);
      scout({...shot,resolution:small.map(x=>x/block),subpixel:[0,0]});
      triangle();
      bind(8,T,scouts.tex);
    }
    gl.viewport(0,0,...small);
    gl.bindFramebuffer(F,traced.fb);
    if(job){
      const y0=Math.round(small[1]*job.from),y1=Math.round(small[1]*job.to);
      gl.enable(gl.SCISSOR_TEST);gl.scissor(0,y0,small[0],y1-y0);
    }
    if(scouted)bind(8,T,scouts.tex);
    const values={...shot,margin:job?job.over:1,resolution:small,subpixel,ahead:8,scouted};
    if(frozen)kit.integrate({...values,solid:11,glow:12,suns:13,skies:14,slopes:15,
      simulated:simulated?1:0,thick,relief:s.relief,voxels:solid.size[0]/span[0]});
    else integrate(values);
    triangle();
    if(job){gl.disable(gl.SCISSOR_TEST);if(job.to<1){gl.bindFramebuffer(F,null);return canvas;}}
    gl.viewport(0,0,w,h);
    bind(4,T,read.tex);
    bind(5,T,traced.tex);
    bind(6,T,traced.extra);
    bind(7,T,read.extra);
    gl.bindFramebuffer(F,write.fb);
    const before=sequence?last:{...view,seconds};
    const limit=Math.min(history,.9999);
    accumulateFrame({...common,...view,current:5,depthTex:6,countTex:7,resolution:[w,h],traced:small,
      lastEye:before.eye,lastAngles:before.angles,lastFov:before.fov,lastRoll:before.roll,
      lastSeconds:before.seconds,subpixel,sequence:phase,limit,restart:sequence?0:1,
      frozen:before.viewID===viewID&&before.seconds===seconds?1:0});
    last={...view,viewID,seconds};
    triangle();
    measureState={...common,cutPlane:s.slice,diagnostic:s.pass};
    if(s.pass>=5){
      points??=makeSamples(gl,make,program,header,shared);
      // The rings and voxels add to the colour alone.
      gl.drawBuffers(attachments.slice(0,1));
      points(lobes,{...measureState,eye:position,angles:[yaw,pitch],fov:fov*rad,
        roll,resolution:[w,h],assembly:s.assembly,reveal:s.reveal});
      gl.drawBuffers(attachments.slice(0,2));
    }
    gl.bindFramebuffer(F,null);
    bind(7,T,write.extra);
    bind(4,T,write.tex);
    gl.generateMipmap(T);
    const plane=2*Math.tan(fov*rad*.5);
    const horizontal=sun[0]*Math.sin(yaw)+sun[2]*Math.cos(yaw);
    const depth=horizontal*Math.cos(pitch)+sun[1]*Math.sin(pitch);
    const x=sun[0]*Math.cos(yaw)-sun[2]*Math.sin(yaw);
    const y=sun[1]*Math.cos(pitch)-horizontal*Math.sin(pitch);
    const q=Math.max(.01,depth)*plane;
    const emitter=[.5+(x*Math.cos(roll)+y*Math.sin(roll))*h/(q*w),.5+(y*Math.cos(roll)-x*Math.sin(roll))/q];
    const edge=Math.min(emitter[0],emitter[1],1-emitter[0],1-emitter[1]);
    const energy=!(s.pass&&s.reveal>=1)&&depth>0?Math.min(1,Math.max(0,edge*8))*rays*haze*lamp.halo:0;
    const shaft=lamp.direct.map(c=>Math.sqrt(c)*energy*1.54);
    // The construction views never accumulate and stay sharp.
    const filtering=s.pass>=5?0:.74;
    if(job?.out){
      gl.bindFramebuffer(F,job.out.fb);
      bind(6,T,traced.extra);
      kit.finishKey({imageTex:4,countTex:7,depthTex:6,tracedSize:small,over:job.over,
        limit:limit/(1-limit),resolution:[w,h],emitter,shaft,filtering});
      triangle();
      gl.bindFramebuffer(F,null);
      gl.viewport(0,0,canvas.width,canvas.height);
      sequence++;
      return canvas;
    }
    if(job){sequence++;return canvas;}
    finishFrame({imageTex:4,countTex:7,limit:limit/(1-limit),resolution:[w,h],emitter,shaft,filtering});
    triangle();
    sequence++;
    return canvas;
  }
  // Anything else drawn on the canvas ends the glide, or a resting one would
  // take it for its own finished picture.
  const pilot=createPilot();
  let keys,mood='';
  function draw(options,camera,time,settings){
    pilot.reset();
    return render(options,camera,time,settings);
  }
  // A free camera around a cloud that keeps its shape.
  function glide(options={},camera,time=0,{every=16}={}){
    const s=scene({...options,stored:true}),{kind}=clouds[s.cloud];
    // Decks have no stored shape and inspection views nothing to follow.
    if(!deep||s.pass||kind===5||kind===7)return draw(s,camera,time);
    frozenTools();
    const W=canvas.width,H=canvas.height,over=1.1,w=Math.round(W*over),h=Math.round(H*over);
    camera??=frame(s.cloud,W/H);
    keys??=[0,1].map(i=>({fb:make('Framebuffer'),tex:texture(9+i,T,false),size:''}));
    keys.forEach((key,i)=>{
      if(key.size===[w,h].join())return;
      bind(9+i,T,key.tex);
      gl.texImage2D(T,0,gl.RGBA16F,w,h,0,gl.RGBA,gl.HALF_FLOAT,null);
      gl.bindFramebuffer(F,key.fb);
      gl.framebufferTexture2D(F,gl.COLOR_ATTACHMENT0,T,key.tex,0);
      gl.bindFramebuffer(F,null);
      key.size=[w,h].join();
      pilot.reset();
    });
    const id=JSON.stringify([s,W,H,every]);
    if(id!==mood){pilot.reset();mood=id;}
    // A little wider than the canvas, so that turning finds something beside it.
    const wider=fov=>2*Math.atan(Math.tan(fov*rad*.5)*over);
    const trace=(view,out,{quality,accumulate,history,from,to})=>{
      const camera=lift(view);
      render(s,{...camera,fov:wider(camera.fov)/rad},0,{quality,accumulate,history,job:{w,h,over,from,to,out}});
    };
    const now=flat(camera),near=lobes&&formKey===[s.cloud,s.seed].join()?nearest(lobes,now):1e3;
    const plan=pilot.step(now,time,near,{every,busy:refining()});
    if(!plan)return canvas;
    if(plan.whole)trace(now,keys[plan.pair[0]],{quality:1,accumulate:!plan.cut,from:0,to:1});
    // Show first: the last slice overwrites the older keyframe.
    const {pair:[a,b],at:[va,vb],work}=plan;
    const place=(v,n)=>({['eye'+n]:v.slice(0,3),['angles'+n]:[v[3],v[4]],['fov'+n]:n?wider(v[5]):v[5]*rad,['roll'+n]:v[6]});
    gl.bindFramebuffer(F,null);
    gl.viewport(0,0,W,H);
    bind(9,T,keys[0].tex);
    bind(10,T,keys[1].tex);
    kit.show({keyA:9+a,keyB:9+b,resolution:[W,H],aspect:[w/h,1],nearby:near>2?.5*near:.25,mixing:plan.mixing,
      ...place(now,''),...place(va,'A'),...place(vb,'B')});
    triangle();
    for(let i=0;i<EACH&&refining();i++)simulate(relight);
    // A finished still takes several passes, everything else takes one.
    if(work)for(let p=Math.floor(work.from+1e-6);p<work.to-1e-6;p++){
      const to=Math.min(1,work.to-p);
      trace(work.view,p===work.passes-1?keys[work.out]:null,{quality:work.rest?2:1,history:work.rest?1:undefined,
        accumulate:!work.rest||p>0,from:Math.max(0,work.from-p),to:to>1-1e-6?1:to});
    }
    return canvas;
  }
  function still(options,camera,time=0,samples=8){
    for(let i=0;i<samples;i++)draw(options,camera,time,{quality:2,accumulate:i!==0,history:1});
    return canvas;
  }
  let read;
  function profile(){
    if(!measureState)return null;
    read??=makeProbe(gl,make,program,header,shared);
    return {lobes,...read(measureState)};
  }
  return {draw,glide,still,profile,dispose(){for(const release of resources.splice(0))release();}};
}
